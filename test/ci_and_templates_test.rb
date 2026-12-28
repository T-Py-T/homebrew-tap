# frozen_string_literal: true

# Checks the pull-request workflow, the pre-commit config and
# scripts/ci-local.sh against the tap's CI rules: GitHub issue #36 (macOS
# smoke install of atomic), GitHub issue #40 (pre-commit tap-syntax hook that
# works without Homebrew or a token), SECURITY.md (full commit pins and no
# quarantine-removal hooks) and one shared entry point for local and cloud CI.

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class CiAndTemplatesTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__).freeze
  SCRIPT = File.join(ROOT, "scripts/ci-local.sh").freeze
  COMMIT_SHA = /\A[0-9a-f]{40}\z/

  CLEAN_TAP = {
    "Formula/example-tool.rb"   => <<~'RUBY',
      class ExampleTool < Formula
        desc "Command-line tool for syncing calendars"
        homepage "https://example.com"
        url "https://example.com/example-tool-1.0.0.tar.gz"
        sha256 "3df11e0d27b5db88c92ebf722c447f5490a19aa8e9bbd5218e471594cfbdf6b4"
        license "MIT"

        def install
          bin.install "example-tool"
        end

        test do
          assert_match version.to_s, shell_output("#{bin}/example-tool --version")
        end
      end
    RUBY
    "Casks/example-tool.rb"     => <<~'RUBY',
      cask "example-tool" do
        version "1.0.0"
        sha256 "3df11e0d27b5db88c92ebf722c447f5490a19aa8e9bbd5218e471594cfbdf6b4"

        url "https://example.com/example-tool-#{version}.zip"
        name "Example Tool"
        desc "Command-line tool for syncing calendars"
        homepage "https://example.com/"

        depends_on :macos

        binary "example-tool"

        zap trash: "~/.example-tool"
      end
    RUBY
    "Templates/formula.rb.tmpl" => <<~RUBY,
      class ToolName < Formula
        desc "DESCRIPTION"
        homepage "HOMEPAGE_URL"
        url "SOURCE_ARCHIVE_URL"
        version "VERSION"
        sha256 "SOURCE_SHA256"
        license "SPDX_LICENSE"

        def install
          bin.install "tool-name"
        end
      end
    RUBY
  }.freeze

  # The suite avoids Ruby 2.7+ methods such as `YAML.safe_load_file` and
  # `filter_map`: the pre-commit hook runs it with macOS's system Ruby 2.6
  # when Homebrew is not installed.
  def load_yaml(relative_path)
    source = File.read(File.join(ROOT, relative_path))
    YAML.safe_load(source)
  end

  def workflow
    @workflow ||= load_yaml(".github/workflows/tests.yml")
  end

  def jobs
    workflow.fetch("jobs")
  end

  def step_values(job, key)
    job.fetch("steps").select { |step| step.key?(key) }.map { |step| step.fetch(key) }
  end

  def pre_commit_repos
    @pre_commit_repos ||= load_yaml(".pre-commit-config.yaml").fetch("repos")
  end

  def write_tap(dir, overrides = {})
    CLEAN_TAP.merge(overrides).each do |relative_path, source|
      path = File.join(dir, relative_path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, source)
    end
    dir
  end

  def run_script(tap_dir, env = {})
    Open3.capture2e({ "GITHUB_ACTIONS" => nil }.merge(env), SCRIPT, "--root", tap_dir)
  end

  # Keeps the running Ruby reachable while dropping every PATH entry that
  # holds `brew`, so the script takes its no-Homebrew branch.
  def without_homebrew(dir)
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p(bin)
    File.symlink(RbConfig.ruby, File.join(bin, "ruby"))
    path = ENV.fetch("PATH").split(File::PATH_SEPARATOR).reject do |entry|
      File.executable?(File.join(entry, "brew"))
    end
    { "PATH" => [bin, *path].join(File::PATH_SEPARATOR), "HOMEBREW_GITHUB_API_TOKEN" => nil }
  end

  def test_workflow_runs_only_for_pull_requests_and_manual_dispatch
    # YAML 1.1 reads the bare `on` key as true.
    triggers = workflow.fetch(true) { workflow.fetch("on") }

    assert_equal %w[pull_request workflow_dispatch], triggers.keys.sort
    assert_equal %w[opened synchronize reopened ready_for_review], triggers.fetch("pull_request").fetch("types")
  end

  def test_workflow_cancels_superseded_runs
    concurrency = workflow.fetch("concurrency")

    assert_equal "${{ github.workflow }}-${{ github.ref }}", concurrency.fetch("group")
    assert_equal true, concurrency.fetch("cancel-in-progress")
  end

  def test_workflow_pins_every_action_to_a_full_commit
    actions = jobs.values.flat_map { |job| step_values(job, "uses") }

    refute_empty actions
    actions.each do |action|
      assert_match COMMIT_SHA, action.split("@", 2).last, "#{action} is not pinned to a full commit"
    end
  end

  def test_workflow_jobs_use_expected_runners_with_timeouts
    assert_equal "ubuntu-latest", jobs.fetch("test-bot").fetch("runs-on")
    assert_equal "macos-latest", jobs.fetch("macos-atomic-smoke").fetch("runs-on")
    jobs.values_at("test-bot", "macos-atomic-smoke").each do |job|
      assert_operator job.fetch("timeout-minutes"), :>, 0
    end
  end

  def test_test_bot_runs_the_shared_local_ci_script
    runs = step_values(jobs.fetch("test-bot"), "run")

    assert_includes runs, "./scripts/ci-local.sh"
  end

  def test_macos_smoke_installs_and_runs_atomic_without_a_token
    job = jobs.fetch("macos-atomic-smoke")
    runs = step_values(job, "run")

    assert_includes runs, "brew install --formula t-py-t/tap/atomic"
    assert_includes runs, "atomic --help"
    assert_includes runs, "brew test t-py-t/tap/atomic"
    refute_includes job.to_s, "HOMEBREW_GITHUB_API_TOKEN"
    refute_includes job.to_s, "secrets."
  end

  def test_pre_commit_pins_external_hook_repositories_to_full_commits
    external = pre_commit_repos.reject { |repo| repo.fetch("repo") == "local" }

    refute_empty external
    external.each do |repo|
      assert_match COMMIT_SHA, repo.fetch("rev"), "#{repo.fetch("repo")} is not pinned to a full commit"
    end
  end

  def test_pre_commit_runs_gitleaks_and_the_fast_tap_syntax_hook
    hooks = pre_commit_repos.flat_map { |repo| repo.fetch("hooks") }
    tap_syntax = hooks.find { |hook| hook.fetch("id") == "tap-syntax" }

    assert_includes hooks.map { |hook| hook.fetch("id") }, "gitleaks"
    assert_equal "./scripts/ci-local.sh --fast", tap_syntax.fetch("entry")
    assert_equal "system", tap_syntax.fetch("language")
    assert_equal false, tap_syntax.fetch("pass_filenames")
  end

  def test_script_passes_a_clean_tap
    Dir.mktmpdir do |dir|
      output, status = run_script(write_tap(dir))

      assert status.success?, output
    end
  end

  def test_script_passes_a_clean_tap_without_homebrew_or_a_token
    Dir.mktmpdir do |dir|
      tap = write_tap(File.join(dir, "tap"))
      output, status = run_script(tap, without_homebrew(dir))

      assert status.success?, output
      assert_includes output, "Homebrew not found on PATH; skipping brew style/readall checks"
    end
  end

  def test_script_rejects_invalid_ruby_syntax
    Dir.mktmpdir do |dir|
      tap = write_tap(File.join(dir, "tap"), "Formula/broken.rb" => "class Broken < Formula\n  def install\nend\n")
      output, status = run_script(tap, without_homebrew(dir))

      refute status.success?, output
      assert_includes output, "Ruby syntax check failed: #{tap}/Formula/broken.rb"
    end
  end

  def test_script_rejects_quarantine_removal_in_a_cask
    cask = CLEAN_TAP.fetch("Casks/example-tool.rb").sub("\nend\n", <<~'RUBY')

        postflight do
          system_command "/usr/bin/xattr",
                         args: ["-d", "com.apple.quarantine", "#{staged_path}/example-tool"]
        end
      end
    RUBY
    Dir.mktmpdir do |dir|
      tap = write_tap(File.join(dir, "tap"), "Casks/example-tool.rb" => cask)
      output, status = run_script(tap, without_homebrew(dir))

      refute status.success?, output
      assert_includes output, "quarantine-removal command in #{tap}/Casks/example-tool.rb"
    end
  end

  def test_script_rejects_quarantine_removal_in_a_template
    template = CLEAN_TAP.fetch("Templates/formula.rb.tmpl").sub(
      %Q(    bin.install "tool-name"\n),
      %Q(    bin.install "tool-name"\n    system "xattr -d com.apple.quarantine \#{bin}/tool-name"\n),
    )
    Dir.mktmpdir do |dir|
      tap = write_tap(File.join(dir, "tap"), "Templates/formula.rb.tmpl" => template)
      output, status = run_script(tap, without_homebrew(dir))

      refute status.success?, output
      assert_includes output, "quarantine-removal command in #{tap}/Templates/formula.rb.tmpl"
    end
  end
end
