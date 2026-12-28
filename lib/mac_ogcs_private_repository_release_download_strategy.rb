# frozen_string_literal: true

require "download_strategy"

# Downloads versioned mac-ogcs assets from its private GitHub repository.
class MacOgcsPrivateRepositoryReleaseDownloadStrategy < CurlDownloadStrategy
  # Anchored at both ends with an escaped host so a look-alike host, a redirect
  # prefix or a query or fragment suffix cannot select another repository or asset.
  RELEASE_URL_PATTERN = %r{\Ahttps://github\.com/([^/]+)/([^/]+)/releases/download/([^/]+)/([^\s/?#]+)\z}

  def initialize(url, name, version, **meta)
    match = RELEASE_URL_PATTERN.match(url)
    raise CurlDownloadStrategyError, "Invalid private GitHub release URL" unless match

    owner, repo, tag, filename = match.captures
    token = ENV.fetch("HOMEBREW_GITHUB_API_TOKEN", "").strip
    raise CurlDownloadStrategyError, "HOMEBREW_GITHUB_API_TOKEN is required" if token.empty?

    GitHub.repository(owner, repo)
    asset = GitHub.get_release(owner, repo, tag)["assets"].find { |candidate| candidate["name"] == filename }
    raise CurlDownloadStrategyError, "Release asset not found" unless asset

    meta[:headers] ||= []
    meta[:headers] << "Accept: application/octet-stream"
    meta[:headers] << "Authorization: Bearer #{token}"
    super("https://api.github.com/repos/#{owner}/#{repo}/releases/assets/#{asset.fetch("id")}", name, version, **meta)
  end
end
