# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "tmpdir"

begin
  require "formula"
rescue LoadError
  # Without Homebrew's load path, stand in for the parts of Homebrew the
  # formula's class body and helpers call.
  #
  # Ruby 4 loads Pathname by default but older Rubies such as macOS's system
  # Ruby do not; RuboCop targets Ruby 4 and flags a bare `require` of it.
  Kernel.require "pathname"

  class Formula
    include FileUtils

    [:desc, :homepage, :url, :sha256, :license, :depends_on, :test].each do |dsl|
      define_singleton_method(dsl) { |*| nil }
    end

    def initialize(_name, _path, _spec); end

    def system(cmd, *args)
      Kernel.system(cmd, *args.map(&:to_s)) || raise("#{cmd} failed")
    end
  end

  module OS
    def self.mac?
      RUBY_PLATFORM.include?("darwin")
    end
  end

  module Utils
    def self.safe_popen_read(*args)
      output = IO.popen(args.map(&:to_s), &:read)
      raise "#{args.first} failed" unless Process.last_status.success?

      output
    end
  end
end

require_relative "../Formula/atomic"

# Intent: `brew audit` rejects non-native binaries in atomic's prefix, and the
# README says atomic's embedded PostgreSQL binaries load from inside the install
# rather than from /Library/PostgreSQL/18/lib/.
class AtomicFormulaTest < Minitest::Test
  # The platforms `@bastani/atomic-tui` 0.9.13 ships prebuilt addons for.
  TUI_PREBUILD_PLATFORMS = %w[darwin-arm64 darwin-x64 linux-arm64 linux-x64 win32-arm64 win32-x64].freeze
  POSTGRES_LIB = "/Library/PostgreSQL/18/lib/libpq.5.dylib"

  def setup
    @tmpdir = Pathname(Dir.mktmpdir("atomic-formula-test"))
    @node_modules = @tmpdir/"libexec/lib/node_modules/@bastani/atomic/node_modules"
    @formula = Atomic.new("atomic", Pathname(__dir__).parent/"Formula/atomic.rb", :stable)
    # Homebrew's `Formula#system` writes a log per command; keep those out of the
    # user's Homebrew log folder.
    logs = @tmpdir/"logs"
    @formula.define_singleton_method(:logs) { logs }
  end

  def teardown
    FileUtils.rm_r @tmpdir
  end

  def test_darwin_arm64_keeps_only_its_own_tui_prebuild
    write_tui_prebuilds

    @formula.remove_non_native_prebuilds(@node_modules, "darwin-arm64")

    assert_equal ["darwin-arm64"], remaining_tui_prebuilds
  end

  def test_linux_x64_keeps_only_its_own_tui_prebuild
    write_tui_prebuilds

    @formula.remove_non_native_prebuilds(@node_modules, "linux-x64")

    assert_equal ["linux-x64"], remaining_tui_prebuilds
  end

  def test_embedded_postgres_links_load_from_the_install_and_native_moves_to_var
    skip "Mach-O linking needs macOS" unless RUBY_PLATFORM.include?("darwin")

    # Lay out an `@embedded-postgres` package: libpq and pg_ctl, built with the
    # absolute install name upstream's build bakes in.
    native = @node_modules/"@embedded-postgres/darwin-arm64/native"
    (native/"lib").mkpath
    (native/"bin").mkpath
    (@tmpdir/"libpq.c").write("int PQlibVersion(void) { return 180000; }\n")
    (@tmpdir/"pg_ctl.c").write("int PQlibVersion(void);\nint main(void) { return PQlibVersion() != 180000; }\n")
    clang "-dynamiclib", "-install_name", POSTGRES_LIB, @tmpdir/"libpq.c", "-o", native/"lib/libpq.5.dylib"
    clang @tmpdir/"pg_ctl.c", native/"lib/libpq.5.dylib", "-o", native/"bin/pg_ctl"
    assert_includes otool("-L", native/"bin/pg_ctl"), POSTGRES_LIB
    var_atomic = @tmpdir/"var/atomic/0.9.13"

    # Homebrew's `Formula#system` announces each command on standard output.
    capture_subprocess_io { @formula.fix_embedded_postgres_links(@node_modules, var_atomic) }

    moved = var_atomic/"darwin-arm64/native"
    assert_predicate native, :symlink?
    assert_equal moved, native.readlink
    assert_equal "@loader_path/libpq.5.dylib", otool("-D", moved/"lib/libpq.5.dylib").lines.last.strip
    linked = otool("-L", moved/"bin/pg_ctl")
    assert_includes linked, "@loader_path/libpq.5.dylib"
    refute_includes linked, POSTGRES_LIB
  end

  private

  def write_tui_prebuilds
    TUI_PREBUILD_PLATFORMS.each do |platform|
      os = platform.split("-").first
      prebuild = @node_modules/"@bastani/atomic-tui/native"/os/"prebuilds"/platform
      prebuild.mkpath
      (prebuild/"#{os}-platform.node").write("prebuilt #{platform} addon")
    end
  end

  def remaining_tui_prebuilds
    @node_modules.glob("@bastani/atomic-tui/native/*/prebuilds/*").map { |prebuild| prebuild.basename.to_s }.sort
  end

  def clang(*args)
    assert system("/usr/bin/clang", *args.map(&:to_s)), "clang #{args.join(" ")} failed"
  end

  def otool(*args)
    IO.popen(["/usr/bin/otool", *args.map(&:to_s)], &:read)
  end
end
