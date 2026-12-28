# devkit

Installer for a developer machine (macOS and Debian): the package manifests and the installers that apply them.

> [!WARNING]
> **These are one person's tools, not an installer you should run blind.**
> `run-manifest.sh --install` uses `sudo` and is not additive-only. It will:
>
> - install the CLI tier from the OS manifest
> - change your **default login shell** to Zsh
> - run third-party installer scripts:
>   - Homebrew's runs whatever upstream serves
>   - the Zed and Herdr scripts are pinned by sha256 and run only after you confirm
>
> Read `install/run-manifest.sh` and `install/channels/` first, or cherry-pick the parts you want.

Working in this repo with an AI coding agent? Its rules live in [`AGENTS.md`](AGENTS.md):
where things are added, the safety invariants, and the test conventions.
`CLAUDE.md` only imports it (`@AGENTS.md`), so every Claude Code version loads it.

## Layout

| Path | Holds |
|---|---|
| `install/` | `initialise.sh` (bootstrap), `run-manifest.sh` (installer), `library.sh`, the four manifests, `channels/` (one script per install mechanism) |
| `bin/` | `functions.sh`, the helpers every script sources |
| `npm/` | `cli.js`, the npx installer (see [Bootstrap](#2-bootstrap)) |
| `scripts/` | `release.sh`, the maintainer's release tool |
| `tests/` | the test harness and one test file per script |

### Manifest and Channels

A manifest is a plain-text list of what to install: one row per tool or app, read line by line. There are four, one per OS and tier:

| | CLI tools | GUI apps (`--gui`) |
|---|---|---|
| macOS | `install/macos.cli.manifest` | `install/macos.gui.manifest` |
| Debian | `install/debian.cli.manifest` | `install/debian.gui.manifest` |

A row is `name|channel|spec`: the tool's name, the channel that installs it, and the channel's own settings (package name, pinned version, hash, …). The channel is the install mechanism: a script in `install/channels/` that `run-manifest.sh` runs for that row. The row format and every option are in [`install/channels/README.md`](install/channels/README.md).

| Channel | Installs | Trust |
|---|---|---|
| `brew` | Homebrew formulae and casks (macOS) | Homebrew's checksums; a third-party tap is pinned by commit |
| `apt` | apt packages (Debian), from the distro or a vendor repo, or a vendor `.deb` | apt signatures; a vendor key pinned by fingerprint; a `.deb` pinned by sha256 |
| `github-release` | a binary from a GitHub release asset | pinned tag and sha256 per architecture |
| `download-zip` | a zip from a GitHub release, unpacked (fonts) | pinned tag and sha256; symlink entries refused |
| `app-tarball` | a vendor app tarball (JetBrains Toolbox, Postman) | pinned version and sha256 |
| `vendor-script` | a vendor's installer script (Zed, Herdr) | pinned sha256, and a confirm before it runs |
| `git-clone` | a git repository (oh-my-zsh, its theme and plugins) | pinned commit |
| `asdf` | a runtime through an asdf plugin (Node.js, Go, Terraform, .NET SDK, pnpm) | plugin pinned by commit |
| `uv` | uv-managed Python | uv's own checks |
| `npm` | a global npm package (Debian) | pinned version |
| `jetbrains-plugin` | an IDE plugin, through the IDE's own `installPlugins` | the JetBrains Marketplace |
| `login-shell` | Zsh as your login shell | the shell is looked up only in system folders |
| `system` | nothing: tools that ship with the OS are only verified | none |

### Default installation sequence

`--install` and `--upgrade` do not follow the manifest line by line. They run the rows in four groups, because later groups rely on the earlier ones:

| Group | Channels | Why here |
|---|---|---|
| 1 | `brew` (macOS) or `apt` (Debian) | everything else may rely on the OS package manager |
| 2 | `app-tarball`, `download-zip`, `git-clone`, `github-release`, `jetbrains-plugin`, `login-shell`, `system`, `vendor-script` | downloads that need no runtime; on Debian this group installs asdf itself |
| 3 | `asdf`, `uv` | need the asdf or uv binary from group 1 or 2 |
| 4 | `npm` | needs the Node.js that group 3 installed (on macOS the npm tools are Homebrew casks and run in group 1) |

Inside a group, rows run by channel name and then by tool name, and the run prints a header per channel. A failing row does not stop the rest: the failures are listed at the end and the exit status is 1. The bootstrap tools (`git`, `curl`, `zsh`, `gnupg`, `gh`) are only verified.

## Installation Process

Three stages, each one building on the last. Each step is safe to re-run.

### 1. Initialise Fresh Machine and Minimum requirements

What the npx installer needs before it can run:

- **Node 18 or later** (`npx` comes with it): runs `npm/cli.js`.
- **`git`**: clones this repo and checks out the release tag.
- **`gnupg`**: verifies that the release tag is signed by the release key.
- **`gh` and a GitHub sign-in**: only while this repo is private; `gh auth login` (run by `initialise.sh`) signs you in, and `gh auth setup-git` hands git the credentials for the clone.

On a bare machine, `initialise.sh` installs these and is the one thing you download by hand. On a machine that already has them, skip it.

```bash
bash <(curl --proto '=https' --tlsv1.2 -fsSL https://github.com/YQuaresma/devkit/releases/latest/download/initialise.sh)
```

The URL is the `initialise.sh` attached to the latest release, not the moving `main` branch. The script:

- installs `git`, `gnupg`, `zsh`, `curl`, asdf and the `gh` CLI, installs Node through asdf (the pinned plugin and the latest Node, as the manifest's `nodejs` row does, so `run-manifest.sh` manages it afterwards and no second Node is left from apt or Homebrew), and signs in to GitHub over HTTPS (no SSH key needed yet);
- checks that Node is 18 or later, then prints the next steps, starting with the `export PATH=…` line that puts asdf's shims and `~/.local/bin` on `PATH` for your shell (the dotfiles that normally do it come later); ([Bootstrap](#2-bootstrap) and [Installing apps](#3-installing-apps)); it does not run npx;
- deletes itself, only when it is a standalone download (never from inside a git work tree or `~/.devkit`).

For an unattended sign-in, put a token in a `0600` file and run with `GH_TOKEN_FILE=<file>` (recipe at the top of `install/initialise.sh`). Never `GH_TOKEN=<token> bash …`, which leaks it to shell history and `ps`.

### 2. Bootstrap

Bootstrap puts the devkit repo on the machine at the newest signed release. The manifests and installers live in it, so step 3 can't run before it. Run the npx installer after `initialise.sh`, or on its own on any machine with Node 18 or later and `git`.

It does four things:

1. **Clones the repo** into `DEVKIT_REPO_DIR`, by default `~/Developer/Repos/devkit`.
2. **Checks out the newest release tag, after verifying its signature.** The tag is checked against the pinned release key in a throwaway keyring. An unsigned or foreign-signed tag is refused and the fresh clone is deleted. This is why `gnupg` is a minimum requirement.
3. **Links `bin/` and `install/` into `~/.devkit`.**
4. **Puts `.zshrc.seed` at `~/.zshrc`, when it differs.** The old `~/.zshrc` is first moved to `~/.zshrc.bak-<timestamp>`, except a link (say, into a dotfiles repo): that stays: its content is copied to `~/.zshrc.bak-<timestamp>` (unless a backup already holds it) and the seed is written into the file the link points to, keeping that file's mode. Regular files get mode 600, so an old file that holds secrets is not left readable. `upgrade` does the same when a release changes the seed. Machine-specific settings belong in `~/.zshrc.private`, which the seed sources and nothing here touches. Set `DEVKIT_SKIP_ZSHRC=1` to leave `~/.zshrc` alone.

#### Variables

Set them in front of the command; all are optional.

- `DEVKIT_REPO_DIR`: the repo checkout, default `~/Developer/Repos/devkit`.
- `DEVKIT_REPO`: the URL `install` clones; no other command reads it. Default `https://github.com/YQuaresma/devkit.git`.
- `DEVKIT_BRANCH`: the branch `install` clones; no other command reads it. Default `main`.
- `DEVKIT_SKIP_ZSHRC`: `1` makes `install` and `upgrade` leave `~/.zshrc` alone.

Nothing stores the values, so give every later command the same `DEVKIT_REPO_DIR` as `install`, or `export` it once in your shell startup file.

#### Customised Bootstrap Commands

```bash
DEVKIT_REPO_DIR=~/src/devkit npx 'github:YQuaresma/devkit#semver:*' install      # install into another folder
DEVKIT_REPO_DIR=~/src/devkit npx 'github:YQuaresma/devkit#semver:*' upgrade      # later commands need the same folder
DEVKIT_REPO_DIR=~/src/devkit npx 'github:YQuaresma/devkit#semver:*' check
DEVKIT_REPO_DIR=~/src/devkit npx 'github:YQuaresma/devkit#semver:*' uninstall
export DEVKIT_REPO_DIR=~/src/devkit                                              # or once, in your shell startup file
```

#### Default Bootstrap Commands

```bash
npx 'github:YQuaresma/devkit#semver:*'                  # install
npx 'github:YQuaresma/devkit#semver:*' upgrade          # fast-forward to the latest release and relink
npx 'github:YQuaresma/devkit#semver:*' upgrade v1.2.0   # fast-forward to that release
npx 'github:YQuaresma/devkit#semver:*' check            # exit 0 up to date, 1 newer release, 2 check failed
npx 'github:YQuaresma/devkit#semver:*' uninstall        # remove the links; checkout, ~/.zshrc and backups stay
```

`#semver:*` makes npm run the CLI from the newest release tag, not from `main`; keep the quotes, or zsh expands the `*`.

`install`:

- Reuses a `DEVKIT_REPO_DIR` that is already a git checkout; any other existing folder stops the install.
- Puts a fresh clone on the newest release tag (`vMAJOR.MINOR.PATCH`; prereleases and other tag names are not releases), or the tip of `main` while there is none. The tag must be signed by the release key (fingerprint `EE31823D2AEF2A36B2C8921BF8917E2CD78733A5`, public key in `npm/release-key.asc`, shipped in the package): `git verify-tag` runs against a throwaway keyring holding only that key, the signature's primary-key fingerprint must equal the pinned one, and otherwise the install stops and removes the fresh clone. `gpg` is required; nothing needs to be in your own keyring.
- Makes `~/.devkit` a real folder and links only the checkout's `bin/` and `install/` into it. Other files in that folder stay; an earlier whole-folder link to the checkout is replaced; a link elsewhere stops the install.
- Prints the next step, `bash ~/.devkit/install/run-manifest.sh --install`, and does not run it: that script has its own [gates](#update-gates).

`upgrade`:

- Fast-forwards the checkout to the latest release, or the one you name, and relinks, so added files get a link and deleted ones lose theirs. It relinks even when already at that release, so it also repairs missing links.
- Verifies the target tag the same way as `install`: an unsigned or foreign-signed tag is refused, and there is no override.
- Refuses to run over local changes, never goes backwards and never merges.

### 3. Installing apps

`run-manifest.sh` reads the manifest of your OS and installs what is listed, one channel script per install mechanism (Homebrew, apt, npm, GitHub releases, …):

```bash
bash ~/.devkit/install/run-manifest.sh --install                  # install the CLI tools
bash ~/.devkit/install/run-manifest.sh --gui --install            # install the GUI apps
bash ~/.devkit/install/run-manifest.sh --install --only NAME      # install one row
bash ~/.devkit/install/run-manifest.sh --install --dry-run        # show what would happen, change nothing
bash ~/.devkit/install/run-manifest.sh --check                    # print each tool's installed version; exit 1 if any is missing
bash ~/.devkit/install/run-manifest.sh --list                     # print the tool names for this OS, in install order
bash ~/.devkit/install/run-manifest.sh --upgrade                  # upgrade the installed tools
bash ~/.devkit/install/run-manifest.sh --uninstall                # remove the installed tools
bash ~/.devkit/install/run-manifest.sh --bump                     # move the pinned versions in the manifests; installs nothing
```

`--install`:

- Installs every row of the manifest of your OS (`install/macos.cli.manifest` or `install/debian.cli.manifest`) that is missing, in channel order, and leaves installed rows alone.
- Only verifies the bootstrap tools (`git`, `curl`, `zsh`, `gnupg`, `gh`); it never installs or removes them.
- Runs every row, lists the failures at the end and exits 1.
- Asks before running a vendor installer script, and skips it without a terminal (see [Update gates](#update-gates)).
- On Debian, `--refresh-keys` also re-verifies and rewrites every vendor apt key and repo file, even for installed apps.
- Covers the Debian build packages, the CLI tier, the runtimes and Zsh as the default login shell.
- Does not upgrade the OS packages. Docker and the GUI apps are optional, see [GUI Apps installation (Optional)](#gui-apps-installation-optional).

`--upgrade`:

- Upgrades the installed tools: a pinned row moves only to its pin, an apt or Homebrew row to the newest the package manager offers.
- `--skip-pkg-manager` leaves the Homebrew and apt rows to the system package upgrade.

`--uninstall`:

- Removes the installed tools and reverses what `--install` set up (see [Uninstall](#uninstall)); the bootstrap tools stay.

`--check` and `--list` only read: `--check` prints each tool's installed version and exits 1 if any is missing, `--list` prints the tool names in install order.

`--bump`:

- Moves every pinned row of both OSes' manifests to the newest upstream release and prints the diff.
- Installs nothing: you review the diff and commit it, so every upgrade is a manifest change.

Options that apply to the modes above:

- `--gui` acts on the GUI apps (`install/macos.gui.manifest` or `install/debian.gui.manifest`) instead of the CLI tools.
- `--only NAME` limits the action to that row; repeat it for several.
- `--dry-run` reports what the action would do and changes nothing.

Every download is pinned and verified, and the steps that run vendor code ask first: see [Update gates](#update-gates).

## CLI apps installation (Default)

The CLI tier is what `--install` installs without `--gui`:

```bash
bash ~/.devkit/install/run-manifest.sh --install                                  # every CLI tool
bash ~/.devkit/install/run-manifest.sh --install --only gitleaks                  # just gitleaks
bash ~/.devkit/install/run-manifest.sh --install --only gitleaks --only yq        # just gitleaks and yq
bash ~/.devkit/install/run-manifest.sh --install --dry-run                        # show what would happen, change nothing
```

| Tool | macOS (`macos.cli.manifest`) | Debian (`debian.cli.manifest`) |
|---|---|---|
| asdf | Homebrew formula | GitHub release, pinned sha256 |
| AWS CLI | Homebrew formula | apt package |
| Azure CLI | Homebrew cask | apt package |
| Azurite | Homebrew formula | npm package, pinned version |
| bat | Homebrew formula | apt package |
| build-essential | — | apt package |
| ca-certificates | — | apt package |
| Claude Code | Homebrew cask | npm package, pinned version |
| curl | ships with macOS, only verified | apt package |
| Default shell | sets Zsh as the login shell | sets Zsh as the login shell |
| direnv | Homebrew formula | apt package |
| eza | Homebrew formula | apt package |
| fzf | Homebrew formula | apt package |
| gh | Homebrew formula | apt package |
| git | Homebrew formula | apt package |
| git-filter-repo | Homebrew formula | apt package |
| gitleaks | Homebrew formula | GitHub release, pinned sha256 |
| gnupg | Homebrew formula | apt package |
| Go | asdf plugin, pinned commit | asdf plugin, pinned commit |
| gojq | Homebrew formula | apt package |
| Google Cloud CLI | Homebrew cask | apt package |
| jq | Homebrew formula | apt package |
| nano | Homebrew formula | apt package |
| Nerd Font Inconsolata | Homebrew cask | GitHub release zip, pinned sha256 |
| .NET SDK | asdf plugin, pinned commit | asdf plugin, pinned commit |
| Node.js | asdf plugin, pinned commit | asdf plugin, pinned commit |
| Oh My Zsh | git clone, pinned commit | git clone, pinned commit |
| omp | GitHub release, pinned sha256 | GitHub release, pinned sha256 |
| pnpm | asdf plugin, pinned commit | asdf plugin, pinned commit |
| Powerlevel10k | git clone, pinned commit | git clone, pinned commit |
| Python | uv-managed Python | uv-managed Python |
| rsync | Homebrew formula | apt package |
| software-properties-common | — | apt package |
| Terraform | asdf plugin, pinned commit | asdf plugin, pinned commit |
| unzip | Homebrew formula | apt package |
| uv | Homebrew formula | GitHub release, pinned sha256 |
| yq | Homebrew formula | GitHub release, pinned sha256 |
| zip | Homebrew formula | apt package |
| zoxide | Homebrew formula | apt package |
| zsh | ships with macOS, only verified | apt package |
| zsh-autosuggestions | git clone, pinned commit | git clone, pinned commit |
| zsh-syntax-highlighting | git clone, pinned commit | git clone, pinned commit |

## GUI Apps installation (Optional)

Nothing installs these automatically. Docker is a row of the GUI manifests:

```bash
bash ~/.devkit/install/run-manifest.sh --gui --install                                             # every GUI app, Docker included
bash ~/.devkit/install/run-manifest.sh --gui --install --only docker-desktop                       # just Docker Desktop (macOS)
bash ~/.devkit/install/run-manifest.sh --gui --install --only docker-engine --only docker-desktop  # just Docker Engine and Desktop (Debian)
```

`--gui` takes the same modes and options as the CLI tier (see [Installing apps](#3-installing-apps)); `--upgrade` only touches installed apps. How each row installs, upgrades and uninstalls is in
[`install/channels/README.md`](install/channels/README.md). Things worth knowing:

- **Docker on Debian** is two independent rows. `docker-engine` adds you to the `docker` group (next
  login); `docker-desktop` is Docker's `.deb`. On macOS the `docker-desktop` cask bundles its own engine.
- **JetBrains plugins** (`atom-material-icons-webstorm`, `-rider`) install through each IDE's own
  `installPlugins`. A row is skipped, not failed, until its IDE from JetBrains Toolbox has been
  started once, and while the IDE is running. The IDE updates its plugins itself.
- **Architectures**: JetBrains Toolbox and Postman install their arm64 builds on arm64; GitKraken
  is amd64-only. Google Chrome comes from Google's apt repo, which carries amd64 builds only: on
  arm64 the row is skipped.

| Name | macOS (`macos.gui.manifest`) | Debian (`debian.gui.manifest`) |
|---|---|---|
| 1Password | Homebrew cask | apt repo |
| Atom Material Icons (Rider) | Rider plugin | Rider plugin |
| Atom Material Icons (WebStorm) | WebStorm plugin | WebStorm plugin |
| Claude | Homebrew cask | apt repo |
| Claude Duet | Homebrew cask | — |
| Docker Desktop | Homebrew cask | downloaded `.deb`, with Docker's apt repo |
| Docker Engine | — | apt repo |
| Etcher | Homebrew cask | — |
| Firefox | Homebrew cask | apt repo |
| Flameshot | — | apt package, no repo |
| Ghostty | Homebrew cask | apt package, no repo |
| GitKraken | Homebrew cask | downloaded `.deb`, pinned url and sha256 |
| Google Chrome | Homebrew cask | apt repo |
| Helium Browser | Homebrew cask | apt repo |
| Herdr App | Homebrew cask | curl installer, no apt/dpkg; the app updates itself |
| JetBrains Toolbox | Homebrew cask | tarball pinned by version and sha256, no apt/dpkg |
| MeetingBar | Homebrew cask | — |
| Notion | Homebrew cask | — |
| Orca | Homebrew cask | — |
| Postman | Homebrew cask | official tarball, no apt/dpkg |
| Rectangle | Homebrew cask | — |
| Solaar | — | apt package, no repo |
| Sourcetree | Homebrew cask | — |
| VS Code | Homebrew cask | apt repo |
| WhatsApp | Homebrew cask | — |
| Zed | Homebrew cask | curl installer, no apt/dpkg |

## Uninstall

Every install is reversed by the same command with `--uninstall`:

| Command | Removes |
|---------|---------|
| `run-manifest.sh --uninstall [--only NAME]` | Every CLI manifest row except the bootstrap tools (`git`, `curl`, `zsh`, `gnupg`, `gh`); a vendor-script row without `remove=` prints its own uninstall step instead |
| `run-manifest.sh --gui --uninstall [--only NAME]` | The GUI apps of this OS: Homebrew casks (macOS), or on Debian the package plus its apt repo, keyring and pin (config is never purged), downloaded `.deb`s, tarball installs and the files the Zed and Herdr installers leave under `~/.local` (herdr-core stays: the app manages it); on both, the JetBrains plugins |
| `asdf uninstall <name> <version>` | One runtime version (Node, Go, Terraform, pnpm, .NET SDK) |

## Update gates

`run-manifest.sh` runs `sudo apt` and installs packages from `install/macos.cli.manifest` / `install/debian.cli.manifest`, so
a pulled manifest change is equivalent to remote root execution. The devkit's own upgrade (`npm/cli.js upgrade`) verifies the release tag's signature, and the steps that run vendor code ask first:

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

## Releases

Releases are git tags matching `^v[0-9]+\.[0-9]+\.[0-9]+$` (one rule in `npm/cli.js`, `scripts/release.sh` and `release.yml`): `scripts/release.sh patch|minor|major|vX.Y.Z [--dry-run] [--yes]` creates a **signed** tag (`git tag -s`, so it needs your signing key and refuses when signing fails) on `main` and pushes it, and `.github/workflows/release.yml` creates the GitHub release and attaches `install/initialise.sh` as it is at the tag. `package.json` carries no real version; the tag is the version.

## Tests

```bash
bash tests/run.sh                 # all test files, in parallel
bash tests/run.sh manifest cli      # only test files whose name contains one of these
bash tests/run.sh --debian        # the whole suite inside a Debian container (needs Docker)
bash tests/test-functions.sh regex   # one file, only tests whose name contains "regex"
```

Every script under `bin/` and `install/` has a `tests/test-<name>.sh`, plus repo-wide static checks (syntax,
shellcheck, shebangs, bash 3.2 compatibility, README tables matching the manifests). Each test runs against a
throwaway `$HOME` with `sudo`, `brew`, `apt-get`, `npm` and similar stubbed, so nothing on the machine is
modified. Needs `git`; the `shellcheck` tests are skipped when it is not installed, and Debian-only cases skip
on macOS (`--debian` runs them for real). How the harness works and the conventions for new tests are in
[`AGENTS.md`](AGENTS.md#tests).
