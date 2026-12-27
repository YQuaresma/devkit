# devkit

Installer and maintenance tools for a developer machine (macOS and Debian): the package manifests,
and the installers that apply them. The system updater and cleanup scripts, and every other config (shell, git, editor, the symlinks
into `$HOME`) lives in the [`dotfiles`](https://github.com/YQuaresma/dotfiles) repo, which this repo
bootstraps next to itself.

> [!WARNING]
> **These are one person's tools, not an installer you should run blind.**
> `install/run-manifest.sh --install` (what `initialise.sh` offers to run) is not additive-only. On the machine it runs on it will:
> install the CLI tier from `install/macos.cli.manifest` / `install/debian.cli.manifest` (Homebrew formulae on macOS; apt, npm and GitHub release
> downloads on Debian, with `sudo apt`); change your **default login shell** to Zsh; and
> fetch-and-execute third-party installer scripts over the network: Homebrew's runs
> whatever upstream serves, while the `omp.sh` and uv scripts are downloaded to a temp file,
> shown with their sha256 and run only after you confirm (the confirm fails closed without a
> tty; `CLI_ASSUME_YES=1` overrides it).
>
> It uses `sudo` throughout. Read `install/run-manifest.sh`, its `install/channels/` and the scripts they call
> before running any of it, or cherry-pick the parts you want.

Working in this repo with an AI coding agent? Its rules live in [`AGENTS.md`](AGENTS.md):
where things are added, the safety invariants, and the test conventions.
`CLAUDE.md` only imports it (`@AGENTS.md`), so every Claude Code version loads it.

## Layout

| Path | Holds |
|---|---|
| `install/` | `initialise.sh` (bootstrap), `run-manifest.sh` (installer), `library.sh`, the four manifests, `channels/` (one script per install mechanism) |
| `bin/` | `functions.sh`, the helpers every script sources (the dotfiles repo's scripts source it from `~/.devkit/bin`) |
| `npm/` | `cli.js`, the npx installer (see [Install with npx](#install-with-npx)) |
| `scripts/` | `release.sh`, the maintainer's release tool |
| `tests/` | the test harness and one test file per script |

The dotfiles repo's shell
config and completions call `~/.devkit/install/run-manifest.sh`, and its `sys-update.sh` upgrades this repo and runs it. `initialise.sh` installs only this repo; the
dotfiles repo is cloned and linked (`~/.dotfiles`) separately.

## Install with npx

For a machine that already has Node 18 or later and `git`. It only puts the repo in place; it installs no tools.

```bash
npx 'github:YQuaresma/devkit#semver:*'                  # install
npx 'github:YQuaresma/devkit#semver:*' upgrade          # fast-forward to the latest release and relink
npx 'github:YQuaresma/devkit#semver:*' upgrade v1.2.0   # fast-forward to that release
npx 'github:YQuaresma/devkit#semver:*' check            # exit 0 up to date, 1 newer release, 2 check failed
npx 'github:YQuaresma/devkit#semver:*' uninstall        # remove the links; checkout and backups stay
```

`#semver:*` makes npm run the CLI from the newest release tag, not from `main`; keep the quotes, or zsh expands the `*`.

`install`:

- Clones the repo into `DEVKIT_REPO_DIR`; a folder that is already a git checkout is reused, any other existing folder stops the install.
- Puts a fresh clone on the newest release tag (`vMAJOR.MINOR.PATCH`; prereleases and other tag names are not releases), or the tip of `main` while there is none. The tag must be signed by the release key (fingerprint `EE31823D2AEF2A36B2C8921BF8917E2CD78733A5`, public key in `npm/release-key.asc`, shipped in the package): `git verify-tag` runs against a throwaway keyring holding only that key, the signature's primary-key fingerprint must equal the pinned one, and otherwise the install stops and removes the fresh clone. `gpg` is required; nothing needs to be in your own keyring.
- Makes `~/.devkit` a real folder and links only the checkout's `bin/` and `install/` into it. Other files in that folder stay; an earlier whole-folder link to the checkout is replaced; a link elsewhere stops the install.
- Prints the next step, `bash ~/.devkit/install/run-manifest.sh --install`, and does not run it: that script has its own [gates](#update-gates).

`upgrade` verifies the target tag the same way and refuses an unsigned or foreign-signed one (there is no override); it also refuses to run over local changes, never goes backwards and never merges. It relinks even when already at that release, so it also repairs missing links. The dotfiles repo's `sys-update.sh` runs the checkout's own `npm/cli.js upgrade <tag>` (never `npx`), after a review and a confirm.

Variables, all optional, set in front of the command and given again to every later command: `DEVKIT_REPO_DIR` (the checkout, default `~/Developer/Repos/devkit`), `DEVKIT_REPO` (the URL `install` clones, default `https://github.com/YQuaresma/devkit.git`) and `DEVKIT_BRANCH` (the branch `install` clones, default `main`).

Releases are git tags matching `^v[0-9]+\.[0-9]+\.[0-9]+$` (one rule in `npm/cli.js`, `scripts/release.sh` and `release.yml`): `scripts/release.sh patch|minor|major|vX.Y.Z [--dry-run] [--yes]` creates a **signed** tag (`git tag -s`, so it needs your signing key and refuses when signing fails) on `main` and pushes it, and `.github/workflows/release.yml` creates the GitHub release and attaches `install/initialise.sh` as it is at the tag. `package.json` carries no real version; the tag is the version.

## Quick Start (Fresh Machine)

Two steps, both idempotent and safe to re-run. Then clone the dotfiles repo (`gh repo clone YQuaresma/dotfiles ~/Developer/Repos/dotfiles`, `ln -s ~/Developer/Repos/dotfiles ~/.dotfiles`, `bash ~/.dotfiles/symlinks/home/bin/sys-symlinks.sh`) and, optionally, its SSH setup (push
over SSH) and PGP setup (signed commits).

### 1. Bootstrap & Clone

```bash
bash <(curl --proto '=https' --tlsv1.2 -fsSL https://github.com/YQuaresma/devkit/releases/latest/download/initialise.sh)
```

The URL is the `initialise.sh` attached to the latest release, not the moving `main` branch.

`install/initialise.sh` installs `git`, `gnupg`, `zsh`, `curl` and the `gh` CLI, signs in to GitHub
over HTTPS (no SSH key needed yet), and installs Node (needed for `npx`). It then runs the
[npx installer](#install-with-npx) to put this repo in `~/Developer/Repos/devkit` with its `bin/` and `install/`
linked into `~/.devkit`, then deletes itself (only when it is a standalone download: never from inside a git work tree or `~/.devkit`). The npx installer fetches the newest release tag, so it needs at
least one (`scripts/release.sh`). It does not clone the dotfiles repo. At the end it offers to run step 2
(default no; skipped without a terminal).

- **Unattended sign-in**: put a token in a `0600` file and run with `GH_TOKEN_FILE=<file>` (recipe at
  the top of `install/initialise.sh`). Never `GH_TOKEN=<token> bash …`, which leaks it to shell
  history and `ps`.
- **Another clone location**: run the npx installer yourself with `DEVKIT_REPO_DIR=<path>` first. The script
  skips the devkit install when `~/.devkit/install/run-manifest.sh` exists.

### 2. Full Install

```bash
cd ~/.devkit
bash install/run-manifest.sh --install
```

Every remaining step is a row of the OS manifest: the Debian build packages, the CLI tier, the
runtimes, and Zsh as the default login shell (see [Re-running / Updating](#re-running--updating)
for the order). It ends with a reminder to run the dotfiles' `sys-symlinks.sh` when its `--check`
finds a link missing or pointing elsewhere. The OS-wide package upgrade is not part of it; that is
`sys-update.sh` (dotfiles repo). Docker and the GUI apps are optional, see
[Optional: Docker, GUI Apps](#optional-docker-gui-apps).

## Re-running / Updating

`run-manifest.sh --install` only installs what is missing; `sys-update.sh` (dotfiles repo) upgrades. Run it
interactively: vendor installer scripts (`omp`, `uv` on Debian) run only after a confirm and are
skipped without a terminal (`CLI_ASSUME_YES=1` overrides, see [Update gates](#update-gates)). It runs
every row, then lists the failures and exits 1. Rows run in this order, by channel:

| Group | Rows | Notes |
|---|---|---|
| 1 | the OS package manager rows | Homebrew on macOS; on Debian also `build-essential`, `ca-certificates`, `software-properties-common` |
| 2 | downloads, git clones, vendor scripts, `default-shell` | oh-my-zsh, theme, fonts; `default-shell` makes Zsh the login shell (`chsh` on macOS, `usermod` on Debian; next login). `--upgrade` and `--uninstall` leave it alone |
| 3 | asdf and uv rows | Node, Go, Terraform, .NET, pnpm, Python |
| 4 | npm rows | Debian only: CLI tools shipped as npm packages |

### Optional: Docker, GUI Apps

Nothing installs these automatically (`initialise.sh` prints the commands when it finishes). Docker
is a row of the GUI manifests:

```bash
bash ~/.devkit/install/run-manifest.sh --gui --install                                             # every GUI app, Docker included
bash ~/.devkit/install/run-manifest.sh --gui --install --only docker-desktop                       # just Docker Desktop (macOS)
bash ~/.devkit/install/run-manifest.sh --gui --install --only docker-engine --only docker-desktop  # just Docker Engine and Desktop (Debian)
```

`--gui` takes the same modes and flags as the CLI tier: `--install`, `--uninstall`, `--upgrade`
(installed apps only), `--list`, `--check`, a repeatable `--only <name>`, and `--dry-run`. On Debian,
`--install --refresh-keys` re-verifies every vendor apt key, for when a vendor rotates its signing key.
How each row installs, upgrades and uninstalls is in
[`install/channels/README.md`](install/channels/README.md). Things worth knowing:

- **Docker on Debian** is two independent rows. `docker-engine` adds you to the `docker` group (next
  login); `docker-desktop` is Docker's `.deb`, pinned by url and sha256 in the manifest (a
  mismatch is refused, never confirmed; `run-manifest.sh --gui --bump` moves the pin to the newest
  build for you to review). On macOS the `docker-desktop` cask bundles its own engine.
- **JetBrains plugins** (`atom-material-icons-webstorm`, `-rider`) install through each IDE's own
  `installPlugins`. A row is skipped, not failed, until its IDE from JetBrains Toolbox has been
  started once, and while the IDE is running. The IDE updates its plugins itself.
- **Architectures**: JetBrains Toolbox and Postman install their arm64 builds on arm64; GitKraken
  is amd64-only. Google Chrome comes from Google's apt repo, which carries amd64 builds only: on
  arm64 the row is skipped.

| Name | macOS | Debian |
|---|---|---|
| 1Password | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| Atom Material Icons (Rider) | Rider plugin [`macos.gui.manifest`] | Rider plugin [`debian.gui.manifest`] |
| Atom Material Icons (WebStorm) | WebStorm plugin [`macos.gui.manifest`] | WebStorm plugin [`debian.gui.manifest`] |
| Claude | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| Claude Duet | Homebrew cask [`macos.gui.manifest`] | — |
| Docker Desktop | Homebrew cask [`macos.gui.manifest`] | downloaded `.deb`, with Docker's apt repo [`debian.gui.manifest`] |
| Docker Engine | — | apt repo [`debian.gui.manifest`] |
| Etcher | Homebrew cask [`macos.gui.manifest`] | — |
| Firefox | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| Flameshot | — | apt package, no repo [`debian.gui.manifest`] |
| Ghostty | Homebrew cask [`macos.gui.manifest`] | apt package, no repo [`debian.gui.manifest`] |
| GitKraken | Homebrew cask [`macos.gui.manifest`] | downloaded `.deb`, pinned url and sha256 [`debian.gui.manifest`] |
| Google Chrome | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| Helium Browser | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| Herdr App | Homebrew cask [`macos.gui.manifest`] | curl installer, no apt/dpkg; the app updates itself [`debian.gui.manifest`] |
| JetBrains Toolbox | Homebrew cask [`macos.gui.manifest`] | tarball pinned by version and sha256, no apt/dpkg [`debian.gui.manifest`] |
| MeetingBar | Homebrew cask [`macos.gui.manifest`] | — |
| Notion | Homebrew cask [`macos.gui.manifest`] | — |
| Orca | Homebrew cask from the `stablyai/orca` tap (the bare `orca` cask is an unrelated one) [`macos.gui.manifest`] | — |
| Postman | Homebrew cask [`macos.gui.manifest`] | official tarball, no apt/dpkg [`debian.gui.manifest`] |
| Rectangle | Homebrew cask [`macos.gui.manifest`] | — |
| Sourcetree | Homebrew cask [`macos.gui.manifest`] | — |
| Solaar | — | apt package, no repo [`debian.gui.manifest`] |
| VS Code | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| WhatsApp | Homebrew cask [`macos.gui.manifest`] | — |
| Zed | Homebrew cask [`macos.gui.manifest`] | curl installer, no apt/dpkg [`debian.gui.manifest`] |

## Scripts (`install/`, `bin/`)

| Script | Purpose |
|--------|---------|
| `initialise.sh` | Bootstrap on a bare machine: git, gnupg, Node + `gh`, GitHub auth over HTTPS, this repo through the npx installer (`~/.devkit`); deletes itself; offers to run `run-manifest.sh --install` at the end (default no, skipped without a tty). Standalone — runs before `functions.sh` exists |
| `run-manifest.sh` | `--install` / `--uninstall` / `--upgrade` / `--list` / `--check` / `--bump` the CLI tier from the OS manifest (Homebrew on macOS; apt, npm and per-tool installers on Debian), or with `--gui` the GUI apps from `macos.gui.manifest` (Homebrew casks) / `debian.gui.manifest` (vendor apt repos with pinned keys, a downloaded `.deb`, tarballs, the Zed and Herdr installers); one channel script per mechanism in `install/channels/`; always runs every row, prints a failure summary and exits 1. Every third-party download is pinned in its manifest row (version, hash or commit) and refused on a mismatch; `--bump` rewrites the pins to the newest upstream and prints the diff, installing nothing. Vendor installer scripts (Zed, Herdr) run only after a confirm and only when they hash to their pin; `CLI_ASSUME_YES=1` answers the confirm, never the hash check |
| `library.sh` | Command-line helpers of `run-manifest.sh` (`--only`, `--dry-run`, mode parsing); sourced, never run |
| `bin/functions.sh` | Shared helpers sourced by every script here and by the dotfiles repo's scripts (logging, `confirm` (declines unless stdin is a terminal), `detect_os`, input validation, `backup_path`, Pi-hole SSH helpers) — not a command |

All of them source `bin/functions.sh` for output, OS detection and validation helpers
(except `initialise.sh`, which cannot — see above). The system updater (`sys-update.sh`) and the cleanup scripts live in the dotfiles repo.

## Uninstall

Every install is reversed by the same command with `--uninstall`:

| Command | Removes |
|---------|---------|
| `run-manifest.sh --uninstall [--only NAME]` | Every CLI manifest row except the bootstrap tools (`git`, `curl`, `zsh`, `gnupg`, `gh`); a vendor-script row without `remove=` prints its own uninstall step instead |
| `run-manifest.sh --gui --uninstall [--only NAME]` | The GUI apps of this OS: Homebrew casks (macOS), or on Debian the package plus its apt repo, keyring and pin (config is never purged), downloaded `.deb`s, tarball installs and the files the Zed and Herdr installers leave under `~/.local` (herdr-core stays: the app manages it); on both, the JetBrains plugins |
| `asdf uninstall <name> <version>` | One runtime version (Node, Go, Terraform, pnpm, .NET SDK) |

### Update gates

`run-manifest.sh` runs `sudo apt` and installs packages from `install/macos.cli.manifest` / `install/debian.cli.manifest`, so
a pulled manifest change is equivalent to remote root execution. The dotfiles repo's `sys-update.sh`, which upgrades this repo, therefore
shows the incoming commits (with signers) and the diff of `install/`, `bin/` and `npm/` and asks first; see its README. Inside this repo:

| Gate | Shows | Skips when | Override |
|---|---|---|---|
| vendor installer scripts (`zed`, `herdr-app`; Debian), pinned by sha256 (a script that hashes differently is refused first) | the download URL and its sha256, before running the script | no tty, or you decline | `CLI_ASSUME_YES=1` |

It **fails closed**: with no terminal to answer on, nothing is applied.

**Third-party downloads are pinned, and `--bump` moves the pins.** What comes from outside the distro and Homebrew
(GitHub release binaries and zips, vendor installer scripts and their payloads, app tarballs, git clones, asdf
plugins, npm packages, third-party Homebrew taps, downloaded `.deb`s) carries its version, hash or commit in the
manifest row; `--install` and `--upgrade` install exactly that and refuse on a mismatch. The packages of apt and of
Homebrew's own taps are not pinned: Debian stable lags macOS (parity is by tool, not by version). To take newer
upstream releases, run `~/.devkit/install/run-manifest.sh --bump` (and `--gui --bump`): it looks up the newest
versions, rewrites the pins in the checkout's manifests and prints the diff, so each upgrade is a manifest change
you review and commit. [`install/channels/README.md`](install/channels/README.md#pins-and---bump) lists every pin.

```bash
# Install / upgrade / inspect the CLI tier
~/.devkit/install/run-manifest.sh --install [--only NAME] [--dry-run]
~/.devkit/install/run-manifest.sh --check      # report each row's state
~/.devkit/install/run-manifest.sh --list
~/.devkit/install/run-manifest.sh --bump [--gui] [--only NAME] [--dry-run]   # move the pins in the manifests, install nothing

# Update everything: CLI tier (incl. asdf tools) + OS packages + Python: the dotfiles repo's sys-update.sh
```

`install/` is not linked into `$HOME`; `run-manifest.sh` runs in place from `~/.devkit/install`.
The dotfiles repo's `run-manifest` shell function (`.zshrc.alias`, `.bashrc.alias`) calls it from anywhere, with
tab completion. To add a tool, add a row to both CLI manifests (`tests/test-static.sh` validates them).

## Tests

```bash
bash tests/run.sh                 # all test files, in parallel
bash tests/run.sh manifest sys-   # only test files whose name contains one of these
bash tests/run.sh --debian        # the whole suite inside a Debian container (needs Docker)
bash tests/test-functions.sh regex   # one file, only tests whose name contains "regex"
```

Every script under `bin/` and `install/` has a `tests/test-<name>.sh`, plus repo-wide static checks (syntax,
shellcheck, shebangs, bash 3.2 compatibility, README tables matching the manifests). Each test runs against a
throwaway `$HOME` with `sudo`, `brew`, `apt-get`, `npm` and similar stubbed, so nothing on the machine is
modified. Needs `git`; the `shellcheck` tests are skipped when it is not installed, and Debian-only cases skip
on macOS (`--debian` runs them for real). How the harness works and the conventions for new tests are in
[`AGENTS.md`](AGENTS.md#tests).
