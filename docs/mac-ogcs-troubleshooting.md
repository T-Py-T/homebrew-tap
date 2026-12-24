# Troubleshoot mac-ogcs installs

Fixes for common failures when you install or upgrade
`T-Py-T/tap/mac-ogcs` from its private GitHub release. For the normal install
steps, see [Install mac-ogcs (private release)](../README.md#install-mac-ogcs-private-release).

The Cask in [`Casks/mac-ogcs.rb`](../Casks/mac-ogcs.rb) is public. The release
archives it downloads are in the private repository
<https://github.com/T-Py-T/mac-ogcs>. A custom download strategy,
[`lib/mac_ogcs_private_repository_release_download_strategy.rb`](../lib/mac_ogcs_private_repository_release_download_strategy.rb),
fetches each archive through the GitHub API with your token.

- [Missing or unset token](#missing-or-unset-token)
- [HTTP 401, 403, 404, or `Release asset not found`](#http-401-403-404-or-release-asset-not-found)
- [Apple silicon and Intel archives](#apple-silicon-and-intel-archives)
- [Verify an archive checksum](#verify-an-archive-checksum)
- [Gatekeeper, quarantine, and signing](#gatekeeper-quarantine-and-signing)

## Missing or unset token

**Symptom:**

```text
Error: Download failed: HOMEBREW_GITHUB_API_TOKEN is required
```

**Cause:** The download strategy reads `HOMEBREW_GITHUB_API_TOKEN` when
Homebrew prepares the download. It needs the token to look up the release and
its asset in the private repository. The token is never stored in the Cask or
the tap. Homebrew prepares the download for `brew install`, `brew upgrade`,
`brew fetch`, and `brew --cache`, so each of these commands fails without the
token.

**Fix:**

1. Use a token with the least access that works: a fine-grained GitHub
   personal access token limited to the `T-Py-T/mac-ogcs` repository, with
   the **Contents** repository permission set to **Read-only**. No other
   permission is needed. Keep it in a password manager or system credential
   store.
2. Export the token for the current shell only. A silent prompt keeps it out
   of your shell history and off the screen:

   ```sh
   read -rs HOMEBREW_GITHUB_API_TOKEN && export HOMEBREW_GITHUB_API_TOKEN
   ```

   The `export` is required. Homebrew passes only exported `HOMEBREW_*`
   variables to its own process, so a plain shell variable is not seen. Do not
   run `sudo brew`, which also drops the variable.
3. Install or upgrade, then clear the token immediately:

   ```sh
   brew install --cask T-Py-T/tap/mac-ogcs
   unset HOMEBREW_GITHUB_API_TOKEN
   ```

   For an upgrade, run `brew upgrade --cask T-Py-T/tap/mac-ogcs` in place of
   `brew install`.

Do not put the token in a shell profile, a Brewfile, a script, or a command
line argument.

## HTTP 401, 403, 404, or `Release asset not found`

The strategy makes three GitHub API calls: it reads the repository, reads the
release for tag `v<version>`, and finds the asset whose file name matches the
Cask URL. Errors from these calls usually have one of the causes below.

| Message | Likely cause |
| --- | --- |
| HTTP 401 or `Bad credentials` | The token is expired, revoked, or mistyped. |
| HTTP 403 | The token was accepted, but it does not have **Contents: Read** on `T-Py-T/mac-ogcs`, or an organization or rate limit blocked it. |
| HTTP 404 or `Not Found` | The token cannot see the private repository, or the release tag does not exist. GitHub returns 404, not 403, for a private repository you cannot access. |
| `Release asset not found` | The release exists, but it has no asset with the file name in the Cask URL. |

Check these causes in order:

1. **Permission.** Open the token's settings on GitHub. Confirm that
   `T-Py-T/mac-ogcs` is in its repository list and that **Contents** is
   **Read-only** or higher. A token limited to public repositories, or to
   other repositories, cannot download the archive.
2. **Expiry and revocation.** Fine-grained tokens expire. Regenerate or
   replace the token if it has expired or was revoked, then export the new
   one.
3. **Account and owner.** Create the token while signed in to the GitHub
   account that has access to `T-Py-T/mac-ogcs`, and choose the account that
   owns the repository as the token's resource owner. If `T-Py-T/mac-ogcs`
   does not appear in the token's repository list, that account cannot grant
   the token access. Ask the repository owner for access.
4. **Release tag or asset name.** The Cask downloads
   `mac-ogcs_<version>_darwin_arm64.zip` or
   `mac-ogcs_<version>_darwin_amd64.zip` from the release tagged
   `v<version>`. A missing tag gives a 404. A release that is missing the
   archive, or that names it differently, gives `Release asset not found`.
   Run `brew update` first, in case your local copy of the tap is older than
   the release. If the error persists, the Cask and the release do not match.
   Report it in this repository's issues, without your token.

To check what your token can see without starting a download, you can use the
[GitHub CLI](https://cli.github.com/). The token goes through an environment
variable, not a command line argument. Replace `<version>` with the version
that `brew info --cask T-Py-T/tap/mac-ogcs` shows:

```sh
GH_TOKEN="$HOMEBREW_GITHUB_API_TOKEN" gh api repos/T-Py-T/mac-ogcs --jq .full_name
GH_TOKEN="$HOMEBREW_GITHUB_API_TOKEN" gh api repos/T-Py-T/mac-ogcs/releases/tags/v<version> --jq '.assets[].name'
```

The first command prints `T-Py-T/mac-ogcs` when the token can read the
repository. The second lists the archive names in that release.

## Apple silicon and Intel archives

The Cask has two macOS archives and picks one by the architecture Homebrew
runs as:

| Mac | Archive |
| --- | --- |
| Apple silicon | `mac-ogcs_<version>_darwin_arm64.zip` |
| Intel | `mac-ogcs_<version>_darwin_amd64.zip` |

On Apple silicon, do not run Homebrew from a Rosetta (`x86_64`) shell. Homebrew
then treats the Mac as Intel, which can install the Intel build or fail. Check
the shell's architecture:

```sh
uname -m
```

`arm64` is native Apple silicon. `x86_64` on an Apple silicon Mac means the
shell runs under Rosetta. Open a native terminal, or run the command as
`arm64`:

```sh
arch -arm64 brew install --cask T-Py-T/tap/mac-ogcs
```

## Verify an archive checksum

Homebrew checks each download against the SHA-256 value in the Cask and stops
with a `SHA256 mismatch` error if they differ. Do not work around a mismatch.
Run `brew update` and try again. If the mismatch persists, report it through
[SECURITY.md](../SECURITY.md).

To compare a checksum yourself, first show the expected values. The first
`sha256` line is for Apple silicon (`on_arm`), the second for Intel
(`on_intel`):

```sh
brew cat --cask T-Py-T/tap/mac-ogcs | grep -E 'on_arm|on_intel|sha256'
```

Then hash the downloaded archive. `brew --cache` prints the path of the cached
download. Like the download itself, it needs the exported token:

```sh
brew fetch --cask T-Py-T/tap/mac-ogcs
shasum -a 256 "$(brew --cache --cask T-Py-T/tap/mac-ogcs)"
unset HOMEBREW_GITHUB_API_TOKEN
```

If you downloaded an archive from the release page instead, run
`shasum -a 256` on that file. The hash must match the line for its
architecture exactly.

## Gatekeeper, quarantine, and signing

The `mac-ogcs` binary is signed with an Apple Developer ID certificate and the
hardened runtime. Its release ZIP is notarized by Apple. The Cask keeps the
normal `com.apple.quarantine` attribute that macOS adds to downloads. It has
no `preflight` or `postflight` hook that removes quarantine or bypasses
Gatekeeper, so macOS checks the binary as it would any other download.

- The Cask's caveats repeat these expectations. Read them with
  `brew info --cask T-Py-T/tap/mac-ogcs`.
- To check the installed binary's signature:

  ```sh
  codesign --verify --strict --verbose=2 "$(realpath "$(command -v mac-ogcs)")"
  codesign --display --verbose=2 "$(realpath "$(command -v mac-ogcs)")"
  ```

  The second command lists a `Developer ID Application` authority and the
  `runtime` flag.
- If macOS blocks the binary, do not remove the quarantine attribute or turn
  off Gatekeeper. A blocked, unsigned, or unnotarized release is a defect.
  Report it privately as [SECURITY.md](../SECURITY.md) describes.
