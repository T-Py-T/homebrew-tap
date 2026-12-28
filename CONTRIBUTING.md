# Contributing

Pull requests are welcome for formulae, Casks, templates, `lib/` helpers,
scripts, tests and docs. [README.md](README.md) explains how the tap is laid
out. The [Homebrew tap guide](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap)
covers tap conventions in depth. Report security issues privately through
[SECURITY.md](SECURITY.md), never in a public issue.

## Local hooks and validation

Install the hooks once per clone, then run them and the local CI script
before you push:

```sh
pre-commit install
pre-commit run --all-files
./scripts/ci-local.sh
```

- The hooks in [`.pre-commit-config.yaml`](.pre-commit-config.yaml) run
  `./scripts/ci-local.sh --fast` and `gitleaks`. They finish in under 90
  seconds on a typical macOS machine.
- The public checks never need `HOMEBREW_GITHUB_API_TOKEN`.
- Without Homebrew, [`scripts/ci-local.sh`](scripts/ci-local.sh) falls back
  to `ruby -c` and the unit tests in `test/`. With Homebrew it adds the tap's
  RuboCop style checks and `brew readall`.
- [Validate a change](README.md#validate-a-change) lists the prerequisites
  and the full `brew test-bot` command.

## Pull-request checklist

- [ ] `pre-commit run --all-files` and `./scripts/ci-local.sh` pass locally.
- [ ] `brew style` and `brew audit --strict` pass for every touched formula
      or Cask.
- [ ] Release archive URLs and `shasum -a 256` checksums change together
      (both `arm64` and `amd64` on macOS Casks), and third-party GitHub
      Actions stay pinned to full 40-character commit SHAs.
- [ ] No `com.apple.quarantine` removal or Gatekeeper bypass hooks are
      added. Stripping quarantine in `preflight` or `postflight` is
      forbidden.
- [ ] Changes to `Casks/mac-ogcs.rb` or `lib/` are installed locally with a
      short-lived `HOMEBREW_GITHUB_API_TOKEN`: read it with `read -rs`, then
      `unset` it, as in
      [Install mac-ogcs](README.md#install-mac-ogcs-private-release). Never
      commit tokens, example tokens or authenticated URLs.

## CI limits and billing fallback

CI runs only on pull requests and manual dispatches, in two jobs: `test-bot`
on Ubuntu and `macos-atomic-smoke` on macOS. Neither installs `mac-ogcs`.
Pull requests that change only docs skip CI, so run the local checks for
those too.
When GitHub Actions shows **CI blocked by billing**, or skips a job with no
runner, run these locally for parity with the `test-bot` job and paste the
results in the pull request:

```sh
./scripts/ci-local.sh
brew test-bot --only-tap-syntax --tap=T-Py-T/tap
```

[What CI covers](README.md#what-ci-covers) gives the details.

## Licensing

Repository-owned files (`Formula/`, `Casks/`, `lib/`, `Templates/`,
`scripts/`, `test/` and the docs) are licensed under the [MIT License](LICENSE).
The upstream software these packages install keeps its own license.
