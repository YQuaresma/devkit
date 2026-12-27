# devkit

Installer and maintenance tools for a developer machine (macOS and Debian): the package manifests,
the installers that apply them, and the updater. Every other config (shell, git, editor, the symlinks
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
| `bin/` | `sys-update.sh`, `sys-cleanup.sh`, `sys-remove-dsstore.sh` and `functions.sh`, the helpers every script sources (the dotfiles repo's scripts source it from `~/.devkit/bin`) |
| `npm/` | `cli.js`, the npx installer (see [Install with npx](#install-with-npx)) |
| `scripts/` | `release.sh`, the maintainer's release tool |
| `tests/` | the test harness and one test file per script |

The dotfiles repo links `~/.devkit/bin/sys-update.sh` into `~/bin` (`sys-symlinks.sh`), and its shell
config and completions call `~/.devkit/install/run-manifest.sh`. `initialise.sh` installs only this repo; the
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
- Puts a fresh clone on the newest release tag (`vMAJOR.MINOR.PATCH`), or the tip of `main` while there is none.
- Makes `~/.devkit` a real folder and links only the checkout's `bin/` and `install/` into it. Other files in that folder stay; an earlier whole-folder link to the checkout is replaced; a link elsewhere stops the install.
- Links `sys-update.sh`, `sys-cleanup.sh` and `sys-remove-dsstore.sh` from `~/.devkit/bin` into `~/bin` (the dotfiles' `sys-symlinks.sh` makes the same links), moves a file in the way to `~/bin.backup/<timestamp>/`, and tells you when `~/bin` is not on your `PATH`.
- Prints the next step, `bash ~/.devkit/install/run-manifest.sh --install`, and does not run it: that script has its own [gates](#update-gates).

`upgrade` refuses to run over local changes, never goes backwards and never merges. It relinks even when already at that release, so it also repairs missing links. `sys-update.sh` runs this `upgrade` too, after a confirm.

Variables, all optional, set in front of the command and given again to every later command: `DEVKIT_REPO_DIR` (the checkout, default `~/Developer/Repos/devkit`), `DEVKIT_BIN_DIR` (default `~/bin`), `DEVKIT_REPO` (the URL `install` clones, default `https://github.com/YQuaresma/devkit.git`) and `DEVKIT_BRANCH` (the branch `install` clones, default `main`).

Releases are git tags: `scripts/release.sh patch|minor|major|vX.Y.Z [--dry-run] [--yes]` tags `main` and pushes the tag, and `.github/workflows/release.yml` creates the GitHub release. `package.json` carries no real version; the tag is the version.

## Quick Start (Fresh Machine)

Two steps, both idempotent and safe to re-run. Then clone the dotfiles repo (`gh repo clone YQuaresma/dotfiles ~/Developer/Repos/dotfiles`, `ln -s ~/Developer/Repos/dotfiles ~/.dotfiles`, `bash ~/.dotfiles/symlinks/home/bin/sys-symlinks.sh`) and, optionally, its SSH setup (push
over SSH) and PGP setup (signed commits).

### 1. Bootstrap & Clone

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/YQuaresma/devkit/main/install/initialise.sh)
```

`install/initialise.sh` installs `git`, `gnupg`, `zsh`, `curl` and the `gh` CLI, signs in to GitHub
over HTTPS (no SSH key needed yet), and installs Node (needed for `npx`). It then runs the
[npx installer](#install-with-npx) to put this repo in `~/Developer/Repos/devkit` with its `bin/` and `install/`
linked into `~/.devkit`, then deletes itself. The npx installer fetches the newest release tag, so it needs at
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
`sys-update.sh`. Docker and the GUI apps are optional, see
[Optional: Docker, GUI Apps](#optional-docker-gui-apps).

## Re-running / Updating

`run-manifest.sh --install` only installs what is missing; `sys-update.sh` upgrades. Run it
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
  login); `docker-desktop` is Docker's `.deb`, checksum-verified only when `DOCKER_DESKTOP_SHA256`
  is set (e.g. in `~/.zshrc.private`). When a newer build no longer matches, `sys-update.sh` shows
  both versions and the new sha256 and installs only after you confirm. On macOS the
  `docker-desktop` cask bundles its own engine.
- **JetBrains plugins** (`atom-material-icons-webstorm`, `-rider`) install through each IDE's own
  `installPlugins`. A row is skipped, not failed, until its IDE from JetBrains Toolbox has been
  started once, and while the IDE is running. The IDE updates its plugins itself.
- **Architectures**: JetBrains Toolbox and Postman install their arm64 builds on arm64; GitKraken
  and Google Chrome are amd64-only.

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
| GitKraken | Homebrew cask [`macos.gui.manifest`] | downloaded `.deb` [`debian.gui.manifest`] |
| Google Chrome | Homebrew cask [`macos.gui.manifest`] | downloaded `.deb` [`debian.gui.manifest`] |
| Helium Browser | Homebrew cask [`macos.gui.manifest`] | apt repo [`debian.gui.manifest`] |
| Herdr App | Homebrew cask [`macos.gui.manifest`] | curl installer, no apt/dpkg; the app updates itself [`debian.gui.manifest`] |
| JetBrains Toolbox | Homebrew cask [`macos.gui.manifest`] | checksummed tarball, no apt/dpkg [`debian.gui.manifest`] |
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
| `run-manifest.sh` | `--install` / `--uninstall` / `--upgrade` / `--list` / `--check` the CLI tier from the OS manifest (Homebrew on macOS; apt, npm and per-tool installers on Debian), or with `--gui` the GUI apps from `macos.gui.manifest` (Homebrew casks) / `debian.gui.manifest` (vendor apt repos with pinned keys, a downloaded `.deb`, tarballs, the Zed and Herdr installers); one channel script per mechanism in `install/channels/`; always runs every row, prints a failure summary and exits 1. Vendor installer scripts (omp, uv, Zed, Herdr) run only after a confirm; `CLI_ASSUME_YES=1` overrides it |
| `library.sh` | Command-line helpers of `run-manifest.sh` (`--only`, `--dry-run`, mode parsing); sourced, never run |
| `bin/sys-update.sh` | System update — apt/firmware (Debian) or Homebrew (macOS), plus the CLI tier (`run-manifest.sh --upgrade`, incl. Python and asdf) and the installed GUI apps (upgrade only, never installs), then makes Zed the default app for JSON, XML, YAML, log, Markdown and plain-text files (`NSWorkspace` on macOS, `xdg-mime` on Debian; every run sets only the types not already on Zed and shows a "Zed File Associations" section listing them; skipped while Zed is not installed). The firmware step is skipped when fwupd is not installed. `apt full-upgrade` runs non-interactively (keeps existing config files). Only the self-updates of `~/.devkit` and `~/.dotfiles` are gated (see below); `asdf plugin update --all` and the CLI tier's upgrades also run newly fetched code without asking. |
| `sys-remove-dsstore.sh [-r] [-d] [directory]` | Remove `.DS_Store` files — current directory only; `-r` recurses, `-d` previews without deleting |
| `sys-cleanup.sh [--apply] [--yes] [--days N] [--only stage,...]` | Remove stale temp files, logs, caches, package-manager leftovers, old runtimes and IDE versions, and orphaned app data. Previews by default; `--apply` removes, asking for each (`--yes` skips the prompts); folders go to the Trash. The `aitmp` stage clears `~/Developer/AI/_tmp` of entries untouched for `--days` days; a git worktree there is removed with `git worktree remove`, which keeps one with uncommitted changes |
| `bin/functions.sh` | Shared helpers sourced by every script here and by the dotfiles repo's scripts (logging, `confirm`, `detect_os`, input validation, `backup_path`, Pi-hole SSH helpers) — not a command |

All of them source `bin/functions.sh` for output, OS detection and validation helpers
(except `initialise.sh`, which cannot — see above). `sys-update.sh`, `sys-cleanup.sh` and `sys-remove-dsstore.sh` are linked into `~/bin` by the npx installer and by the dotfiles'
`sys-symlinks.sh`, so they run by name from anywhere. Each resolves its own symlink to find `functions.sh`.

## Uninstall

Every install is reversed by the same command with `--uninstall`:

| Command | Removes |
|---------|---------|
| `run-manifest.sh --uninstall [--only NAME]` | Every CLI manifest row except the bootstrap tools (`git`, `curl`, `zsh`, `gnupg`, `gh`); the vendor-script rows (omp, uv) print their own uninstall step instead |
| `run-manifest.sh --gui --uninstall [--only NAME]` | The GUI apps of this OS: Homebrew casks (macOS), or on Debian the package plus its apt repo, keyring and pin (config is never purged), downloaded `.deb`s, tarball installs and the files the Zed and Herdr installers leave under `~/.local` (herdr-core stays: the app manages it); on both, the JetBrains plugins |
| `asdf uninstall <name> <version>` | One runtime version (Node, Go, Terraform, pnpm, .NET SDK) |

### Update gates

`sys-update.sh` upgrades `~/.devkit` (the npx installer's `upgrade`, to the latest release) and updates `~/.dotfiles` (git) and then runs the scripts it just pulled, and
`run-manifest.sh` runs `sudo apt` and installs packages from the pulled
`install/macos.cli.manifest` / `install/debian.cli.manifest`. An unattended merge is therefore equivalent to remote root
execution, so the self-update asks first, and shows any manifest or channel change:

| Gate | Shows | Skips when | Override |
|---|---|---|---|
| devkit upgrade (npx) and dotfiles self-update | incoming commits with each one's signer (your key / another key / key not in your keyring / unsigned) + a diffstat, plus the diff of `install/macos.cli.manifest` / `install/debian.cli.manifest`, their `.gui` counterparts and `install/channels/` when they change | no tty, or you decline | `DOTFILES_UPDATE_ASSUME_YES=1` (both repos) |
| vendor installer scripts (`omp`, `uv`, `zed`, `herdr-app`; Debian) | the download URL and its sha256, before running the script | no tty, or you decline | `CLI_ASSUME_YES=1` |

Both **fail closed**: with no terminal to answer on, nothing is applied. Set the
overrides only where accepting unreviewed upstream code is acceptable.

The devkit step runs `npx 'github:YQuaresma/devkit#semver:*' check`, and only when a newer release exists asks before running `upgrade` (same tty rule and override; it shows no diff, only the commit list `upgrade` prints after applying). The rest of this section is about `~/.dotfiles`: `sys-update.sh` takes whichever branch is checked out, from that
branch's own remote branch, and never switches branches. It pulls only when the tree
is clean and the branch is strictly behind; a dirty tree, detached HEAD, no remote
branch, or a branch that is only ahead is left alone. If the branch has **diverged**,
its local-only commits are rebased onto the remote branch — after the same review and
confirmation, with the previous tip saved to a `backup/<branch>-<timestamp>` branch.
If the rebase hits conflicts it is aborted and nothing changes; an interactive run
then offers to discard the local-only commits and take the remote version instead
(they stay on the backup branch). Unattended runs never discard commits.

Unsigned or foreign-signed incoming commits are reported, not rejected — GitHub
web merges are signed by GitHub's own key, which is usually absent from a local
keyring (import it once with `curl -fsSL https://github.com/web-flow.gpg | gpg --import`).

**The CLI tier is always latest — by design, not a bug.** Every `sys-update.sh` run
(`run-manifest.sh --upgrade`) installs whatever Homebrew, apt, npm and the GitHub releases
serve at that moment; nothing records or pins the previous version, and Debian stable
lags macOS (parity is by tool, not by version). Don't add version pins or a lock file
to "fix" it. If you ever want reproducible installs, that's the change to make.

## CLI tier + asdf (macOS + Debian)

CLI and dev tooling is split in three: the **CLI tier** (same tools on both OSes, driven by
one manifest), **asdf** (language/runtime versions) and the **GUI/Docker extras** (opt-in,
free to diverge per OS).

| Layer | Owns | Config |
|-------|------|--------|
| CLI tier (`install/run-manifest.sh`) | CLI utils (`bat`, `eza`, `fzf`, `jq`, `zoxide`, …), `azure-cli`, `awscli2`, `google-cloud-cli`, `azurite`, `claude-code`, `omp`, `uv`, Nerd Font, oh-my-zsh + Powerlevel10K + plugins, `asdf` itself | `install/macos.cli.manifest` / `install/debian.cli.manifest` (one row per tool: macOS channel and spec, Debian channel and spec; the channel decides the run order), `install/channels/` (one script per mechanism; see its `README.md`) |
| asdf | Node.js, Go, Terraform, pnpm, .NET SDK | `install/macos.cli.manifest` / `install/debian.cli.manifest` (`asdf` channel rows; a plugin outside the asdf registry takes `;repo=<https url>`, as terraform does), always latest; asdf writes `~/.tool-versions` directly (a real, local, untracked file — a record of what's installed, not hand-edited). Node.js is installed before the npm rows so they work on a fresh machine |
| Neither (GUI/Docker extras) | GUI apps — `run-manifest.sh --gui`: Homebrew casks (macOS), official apt repos/packages/installers (Debian: 1Password, Claude, Firefox, Flameshot, Ghostty, GitKraken, Google Chrome, Helium, Herdr, Solaar, JetBrains Toolbox, Postman, VS Code, Zed), the WebStorm plugin Atom Material Icons (both OSes), Docker (macOS: Desktop cask; Debian: Engine and Desktop, two rows) | `install/macos.gui.manifest` / `install/debian.gui.manifest` (same row format and channels as the CLI manifests) |

How a tool is installed:

- **macOS:** Homebrew formula or cask; the `asdf`, `git-clone` and vendor-script channels are the same as on Debian; `curl` and `zsh` are the system copies. `zip` and `unzip` are keg-only, so `.zshrc`/`.bashrc` put their Homebrew `opt/<name>/bin` dirs on `PATH`.
- **Debian:** the distro apt archive first, then npm (explicit package name), then a per-tool installer (GitHub release download verified against the API sha256 digest, a vendor script behind a confirm, a release zip) only where neither exists. `google-cloud-cli` is the one vendor apt repo (Google's, pinned key).
- **Parity is by tool, not by version.** Debian stable lags macOS.
- `git`, `curl`, `zsh`, `gnupg` and `gh` are installed by `initialise.sh`; `run-manifest.sh` never installs or removes them, but `--upgrade` keeps them current (OS-shipped `curl` and `zsh` on macOS are left to the OS update).

```bash
# Install / upgrade / inspect the CLI tier
~/.devkit/install/run-manifest.sh --install [--only NAME] [--dry-run]
~/.devkit/install/run-manifest.sh --check      # report each row's state
~/.devkit/install/run-manifest.sh --list

# Update everything: CLI tier (incl. asdf tools) + OS packages + Python (always latest available
# release — see bin/sys-update.sh)
sys-update.sh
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
