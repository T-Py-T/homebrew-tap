#!/usr/bin/env bash
# Single entry point for tap validation, shared by the pull-request workflow,
# the pre-commit hook and local runs, so local and cloud checks cannot drift.
#
# Usage: scripts/ci-local.sh [--fast] [--root <dir>]
#   --fast        skip the multi-OS readall check (used by pre-commit)
#   --root <dir>  validate the tap at <dir> instead of this repository
set -euo pipefail

fast=0
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fast)
      fast=1
      shift
      ;;
    --root)
      if [[ $# -lt 2 ]]; then
        echo "error: --root needs a directory" >&2
        exit 2
      fi
      ROOT="$(cd "$2" && pwd)"
      shift 2
      ;;
    *)
      echo "usage: $0 [--fast] [--root <dir>]" >&2
      exit 2
      ;;
  esac
done

shopt -s nullglob

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

failed=0

list_ruby_files() {
  local dir
  for dir in "$@"; do
    if [[ -d "$ROOT/$dir" ]]; then
      find "$ROOT/$dir" -type f -name '*.rb' | sort
    fi
  done
}

echo "==> ruby -c on tap Ruby files in $ROOT"
while IFS= read -r file; do
  if ! ruby -c "$file" >/dev/null; then
    echo "error: Ruby syntax check failed: $file" >&2
    failed=1
  fi
done < <(list_ruby_files Formula Casks lib test)

echo "==> Quarantine-removal check"
# Releases must pass Gatekeeper as shipped; see SECURITY.md. The check is per
# file because a hook can split xattr and its arguments across lines.
while IFS= read -r file; do
  if grep -q 'com\.apple\.quarantine' "$file" && grep -q 'xattr' "$file"; then
    echo "error: quarantine-removal command in $file:" >&2
    grep -nE 'xattr|com\.apple\.quarantine' "$file" >&2
    failed=1
  fi
done < <(
  for template in "$ROOT"/Templates/*.tmpl; do
    echo "$template"
  done
  list_ruby_files Formula Casks lib
)

echo "==> Template rendering"
fake_sha256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
for template in "$ROOT"/Templates/*.tmpl; do
  rendered="$tmp_dir/$(basename "${template%.tmpl}")"
  sed \
    -e 's/ToolName/ExampleTool/g' \
    -e 's/tool-name/example-tool/g' \
    -e 's/DESCRIPTION/Example tool/g' \
    -e 's#HOMEPAGE_URL#https://example.com#g' \
    -e 's#SOURCE_ARCHIVE_URL#https://example.com/tool-1.0.0.tar.gz#g' \
    -e 's/VERSION/1.0.0/g' \
    -e "s/ARM64_SHA256/$fake_sha256/g" \
    -e "s/AMD64_SHA256/$fake_sha256/g" \
    -e "s/X86_64_SHA256/$fake_sha256/g" \
    -e "s/SOURCE_SHA256/$fake_sha256/g" \
    -e 's/SPDX_LICENSE/MIT/g' \
    "$template" >"$rendered"
  if grep -nE '[A-Z0-9_]+_SHA256|HOMEPAGE_URL' "$rendered" >&2; then
    echo "error: unknown placeholder left after rendering $template" >&2
    failed=1
  fi
  if ! ruby -c "$rendered" >/dev/null; then
    echo "error: rendered template is not valid Ruby: $template" >&2
    failed=1
  fi
done

if [[ $failed -ne 0 ]]; then
  exit 1
fi

echo "==> Unit tests"
for test_file in "$ROOT"/test/*_test.rb; do
  echo "--> $test_file"
  ruby -I"$ROOT/lib:$ROOT/test" "$test_file"
done

if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
  echo "==> brew test-bot --only-tap-syntax"
  brew test-bot --only-tap-syntax --tap=t-py-t/tap
  exit 0
fi

if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew not found on PATH; skipping brew style/readall checks after ruby -c, template, and unit-test checks."
  exit 0
fi

BREW_REPO="$(brew --repository)"
RUBOCOP="$BREW_REPO/Library/Homebrew/utils/rubocop.rb"

style_targets=()
for dir in Formula Casks lib test; do
  if [[ -d "$ROOT/$dir" ]]; then
    style_targets+=("$dir")
  fi
done

if [[ ${#style_targets[@]} -gt 0 ]]; then
  echo "==> Homebrew tap RuboCop on ${style_targets[*]}"
  # Homebrew installs its RuboCop gems on the first `brew style`, so a fresh
  # CI runner or a machine that never ran it may not have them.
  if ! HOMEBREW_NO_AUTO_UPDATE=1 brew ruby -- "$RUBOCOP" --version >/dev/null 2>&1; then
    HOMEBREW_NO_AUTO_UPDATE=1 brew install-bundler-gems --add-groups=style
  fi
  # Mirrors `brew style` for a tap without installing this checkout under
  # Library/Taps. RuboCop roots its project index at the working directory for
  # this config, so it must run from the tap root. Files outside Library/Taps
  # also pick up Homebrew's own Sorbet and documentation rules, which taps are
  # exempt from, hence the extra exceptions.
  (
    cd "$ROOT"
    HOMEBREW_NO_AUTO_UPDATE=1 brew ruby -- "$RUBOCOP" \
      --config "$BREW_REPO/Library/tap_rubocop_style.yml" \
      --except FormulaAuditStrict,Sorbet/StrictSigil,Sorbet/TrueSigil,Sorbet/ForbidTMust,Sorbet/ForbidTUnsafe,Style/Documentation,Style/OpenStructUse,Style/TopLevelMethodDefinition \
      "${style_targets[@]}"
  )
fi

if [[ $fast -eq 1 ]]; then
  echo "==> Skipping readall (--fast)"
  exit 0
fi

echo "==> brew readall for all OSes and architectures"
cat >"$tmp_dir/readall.rb" <<'RUBY'
require "readall"
require "tap"

# Readall loads casks only from registered tap paths, and this checkout is
# validated in place rather than tapped. Load such casks by path once; later
# calls hit Readall's cache and re-evaluate the cask for each simulated system.
module CheckoutCaskLoading
  def load_cask(file)
    super
  rescue Cask::CaskUnavailableError
    (cache[:casks] ||= {})[file] = Cask::CaskLoader.from_path(file)
  end
end
Readall.singleton_class.prepend(CheckoutCaskLoading)

root = ARGV.fetch(0)
tap = Tap.fetch("t-py-t", "tap")
formula_files = Dir.glob(File.join(root, "Formula/*.rb")).map { |p| Pathname(p).expand_path }
cask_files = Dir.glob(File.join(root, "Casks/*.rb")).map { |p| Pathname(p).expand_path }
exit 1 unless Readall.valid_tap?(tap, aliases: false, formula_files: formula_files, cask_files: cask_files)
RUBY
HOMEBREW_NO_AUTO_UPDATE=1 brew ruby -- "$tmp_dir/readall.rb" "$ROOT"

echo "==> All checks passed"
