# frozen_string_literal: true

require "minitest/autorun"

begin
  require "download_strategy"
rescue LoadError
  # Without Homebrew's load path, stand in for the Homebrew classes the strategy
  # uses and mark `download_strategy` loaded so the strategy's own `require` passes.
  class CurlDownloadStrategyError < RuntimeError; end

  class CurlDownloadStrategy
    attr_reader :url

    def initialize(url, _name, _version, headers: [], **_meta)
      @url = url
      @headers = headers
    end

    def _curl_args
      @headers.flat_map { |header| ["--header", header] }
    end
  end

  module GitHub
    def self.repository(_user, _repo)
      raise "GitHub API calls must be stubbed in tests"
    end

    def self.get_release(_user, _repo, _tag)
      raise "GitHub API calls must be stubbed in tests"
    end
  end

  $LOADED_FEATURES << "download_strategy.rb"
end

require "mac_ogcs_private_repository_release_download_strategy"

# Intent: README.md's private-release install steps (a token is required) and
# SECURITY.md's scope for the strategy (never expose the token or fetch an
# unintended artifact).
class MacOgcsPrivateRepositoryReleaseDownloadStrategyTest < Minitest::Test
  TOKEN_VARIABLE = "HOMEBREW_GITHUB_API_TOKEN"
  TOKEN = "example-read-only-token"
  RELEASE_URL = "https://github.com/T-Py-T/mac-ogcs/releases/download/v0.2.2/mac-ogcs_0.2.2_darwin_arm64.zip"
  # Shaped like the `assets` list of GitHub's "get a release by tag name" response.
  RELEASE_ASSETS = [
    { "id" => 245718391, "name" => "checksums.txt", "content_type" => "text/plain" },
    { "id" => 245718392, "name" => "mac-ogcs_0.2.2_darwin_amd64.zip", "content_type" => "application/zip" },
    { "id" => 245718393, "name" => "mac-ogcs_0.2.2_darwin_arm64.zip", "content_type" => "application/zip" },
  ].freeze

  def setup
    @saved_token = ENV.fetch(TOKEN_VARIABLE, nil)
    ENV[TOKEN_VARIABLE] = TOKEN
    @github_calls = []
    @release_assets = RELEASE_ASSETS
    @original_github_methods = [:repository, :get_release].to_h { |name| [name, GitHub.method(name)] }

    # Record GitHub API calls in place of sending them, so no test reaches the network.
    calls = @github_calls
    release_assets = -> { @release_assets }
    GitHub.define_singleton_method(:repository) do |user, repo|
      calls << [:repository, user, repo]
      { "full_name" => "#{user}/#{repo}", "private" => true }
    end
    GitHub.define_singleton_method(:get_release) do |user, repo, tag|
      calls << [:get_release, user, repo, tag]
      { "tag_name" => tag, "assets" => release_assets.call }
    end
  end

  def teardown
    @original_github_methods.each { |name, method| GitHub.define_singleton_method(name, method) }
    ENV[TOKEN_VARIABLE] = @saved_token
  end

  def test_release_url_downloads_matching_asset_through_api_with_token_headers
    strategy = new_strategy(RELEASE_URL)

    assert_equal "https://api.github.com/repos/T-Py-T/mac-ogcs/releases/assets/245718393", strategy.url
    assert_equal ["--header", "Accept: application/octet-stream",
                  "--header", "Authorization: Bearer example-read-only-token"],
                 strategy._curl_args
    assert_equal [[:repository, "T-Py-T", "mac-ogcs"], [:get_release, "T-Py-T", "mac-ogcs", "v0.2.2"]],
                 @github_calls
  end

  def test_missing_token_is_rejected
    ENV.delete(TOKEN_VARIABLE)

    assert_download_refused RELEASE_URL, "HOMEBREW_GITHUB_API_TOKEN is required"
  end

  def test_empty_token_is_rejected
    ENV[TOKEN_VARIABLE] = ""

    assert_download_refused RELEASE_URL, "HOMEBREW_GITHUB_API_TOKEN is required"
  end

  def test_whitespace_token_is_rejected
    ENV[TOKEN_VARIABLE] = "   "

    assert_download_refused RELEASE_URL, "HOMEBREW_GITHUB_API_TOKEN is required"
  end

  def test_release_url_behind_a_redirect_prefix_is_rejected
    assert_download_refused "https://example.com/redirect?to=#{RELEASE_URL}", "Invalid private GitHub release URL"
  end

  def test_host_that_only_resembles_github_is_rejected
    assert_download_refused RELEASE_URL.sub("https://github.com/", "https://githubXcom/"),
                            "Invalid private GitHub release URL"
  end

  def test_query_suffix_is_rejected
    assert_download_refused "#{RELEASE_URL}?raw=true", "Invalid private GitHub release URL"
  end

  def test_fragment_suffix_is_rejected
    assert_download_refused "#{RELEASE_URL}#checksums", "Invalid private GitHub release URL"
  end

  def test_release_without_the_requested_asset_is_rejected
    @release_assets = RELEASE_ASSETS.reject { |asset| asset["name"] == "mac-ogcs_0.2.2_darwin_arm64.zip" }

    assert_download_refused RELEASE_URL, "Release asset not found"
  end

  # The removed `download_url` put the token in the URL's userinfo, where logs
  # and error messages can show it.
  def test_strategy_has_no_token_bearing_download_url
    refute_respond_to new_strategy(RELEASE_URL), :download_url
  end

  private

  def new_strategy(url)
    MacOgcsPrivateRepositoryReleaseDownloadStrategy.new(url, "mac-ogcs", "0.2.2")
  end

  def assert_download_refused(url, message)
    error = assert_raises(CurlDownloadStrategyError) { new_strategy(url) }
    assert_includes error.message, message
  end
end
