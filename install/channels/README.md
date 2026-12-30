# Channels

One file per channel, sourced (never executed) by `install/run-manifest.sh` in a subshell for each manifest row.
`system` is built into `run-manifest.sh` and has no file. Files starting with `_` are shared helpers, not channels
(`_download.sh`: https downloads, checksums, arch and unpack helpers).

## Manifest row

Four manifests, one row per tool or app, read line by line (never sourced). `detect_pkg_manager` picks the OS, `--gui` the app manifest:

| | CLI tools | GUI apps (`run-manifest.sh --gui`) |
|---|---|---|
| macOS | `install/macos.cli.manifest` | `install/macos.gui.manifest` |
| Debian | `install/debian.cli.manifest` | `install/debian.gui.manifest` |

```
name|channel|spec
```

`#` starts a comment. The two CLI manifests list the same tools (`tests/test-static.sh` enforces it); the channel and spec differ per OS. The Debian GUI manifest is a subset of the macOS one and uses the same row names, except Docker: macOS has the one `docker` row (the Docker Desktop cask, which bundles its engine) and Debian two independent rows, `docker-engine` and `docker-desktop`. A file is kept sorted by name; the run order comes from the channel, never from the file:

| Group | Channels | Why here |
|---|---|---|
| 1 | the OS package manager: `brew` (macOS), `apt` (Debian) | everything else may rely on it |
| 2 | the other channels, by channel name: `app-tarball`, `download-zip`, `git-clone`, `github-release`, `jetbrains-plugin`, `login-shell`, `system`, `vendor-script` | asdf itself is installed here on Debian |
| 3 | `asdf`, `uv` | need the asdf / uv binary from group 1 or 2 |
| 4 | `npm` | needs the node that group 3 installed; on macOS the npm tools are brew casks and run in group 1 |

Inside a group rows run by channel name, then by tool name, and the run prints a header per channel.

A spec is parsed by its channel. Sub-fields are separated by `;`; the first is the main value, the rest are
options (`key=value` or a bare flag). `spec_main SPEC` and `spec_opt SPEC KEY` read them.

| Option | Channel | Meaning |
|---|---|---|
| `bootstrap` | any | installed by `initialise.sh`: `run-manifest.sh` verifies it and never installs or removes it; `--upgrade` upgrades it, except a `system` tool (the OS update owns it) |
| `locate=<command>` | any | the command `--check` looks up to show a location, when it differs from the row name (`gnupg` is `gpg`, `google-cloud-cli` is `gcloud`); display only, never changes what is installed |
| `<shell>` | login-shell | the spec's main value: the shell to make the login shell (`zsh`, a plain name); installed means `$SHELL` is it. It is looked up only in `/bin`, `/usr/bin` and the Homebrew prefixes, never through `$PATH`, and refused when the file, a symlink hop or their directory is group- or world-writable (the path goes into the root-owned `/etc/shells`); the account is `id -un`, validated like any user name, never the inherited `$USER`. `--upgrade` and `--uninstall` do nothing (the previous shell is not recorded) |
| `bin=<name>` | apt | the package installs the binary as `<name>`; the channel links `~/.local/bin/<row name>` to it |
| `<package>[@<version>]` | npm | the spec's main value: an explicit package name, optionally pinned to a plain semver (`azurite`, `azurite@3.38.0`). Pinned: install and upgrade run `npm install -g <name>@<version>` (an upgrade only when another version is installed) and `--bump` sets the registry's newest (`npm view <name> version`). Unpinned: they take the newest release |
| `tap-ref=<40-hex sha>` | brew | optional, third-party taps only (`owner/tap/name`; refused elsewhere): install and upgrade tap it, check the tap out at that commit (detached) and run brew with `HOMEBREW_NO_AUTO_UPDATE=1`, because `brew update` moves taps back to their default branch. So a `brew update` or `brew upgrade` outside this channel ignores the pin. `--bump` moves it to the tip of `github.com/<owner>/homebrew-<tap>` |
| `python` | uv | the only tool the uv channel manages: uv-managed Python (`uv python install` / `upgrade`) |
| `version=<x.y.z>` | asdf, uv | optional: install exactly this runtime version instead of the latest and make it the global one (`uv`: `python pin --global`, which stays if the option is removed). After changing it, run `--upgrade`. `--bump` never moves it |
| `repo=<https url>`, `ref=<40-hex sha>` | asdf | the plugin's git source (the registry's, for plugins in it; required for one that is not, terraform) and the commit it is pinned to. With `ref`: the plugin is added, `asdf plugin update <name> <ref>` checks the commit out, and the row fails unless the plugin's HEAD is that commit; `--bump` moves `ref` to the tip of `repo`. Without `ref` the plugin follows its default branch |
| `repo=<id>` | apt | add that vendor apt source and its fingerprint-pinned key first: `google`, `google-chrome` (Chrome's own paths: `google-chrome.sources` and `/usr/share/keyrings/google-chrome.gpg`, the files the `google-chrome-stable` package writes itself, so its postinst and cron job add no second, unscoped key; Google's primary key fingerprint is pinned), `1password` (deb822 `1password.sources`, the file the `1password` package writes itself; the `1password.list` an older version wrote is removed on install, upgrade and uninstall), `helium`, `mozilla` (also writes Firefox's apt pin, limited to `firefox*` packages, and installs with `--allow-downgrades`; installed means Mozilla's real deb, not Ubuntu's snap stub), `ngrok`, `vscode`, `claude` (armored key kept at the path the `claude-desktop` package uses), `docker` (Docker's `ubuntu` or `debian` repo by `/etc/os-release`; shared by `docker-engine` and `docker-desktop`, so uninstalling one keeps the source while the other is installed). May be combined with `deb=`: the source is added first, for the `.deb`'s own dependencies |
| `deb=<https url>`, `arch=<dpkg arch>` | apt | install the `.deb` downloaded from the url instead of an apt package (`--upgrade` downloads it again); use a versioned url, so the pinned hash stays valid; `arch` refuses any other architecture; `{arch}` in the url stands for this machine's dpkg architecture |
| `sha256-amd64=<hex>`, `sha256-arm64=<hex>` | apt (with `deb=`) | required: the lowercase sha256 of the pinned `.deb` for that dpkg architecture. A row without a hash for this machine, or a download that does not match, is refused: no prompt, no override (`CLI_ASSUME_YES` included), since apt does not verify a local `.deb` whose scripts run as root. A newer build is a manifest change: `run-manifest.sh --cli --bump` rewrites `deb=` and the hashes |
| `latest=<https url>` | apt (with `deb=`) | where `--bump` finds the newest build: a url that redirects to the versioned `.deb` (GitKraken), or a release-notes page listing versioned `.deb` urls of the same shape as `deb=`, newest first (Docker Desktop). The hashes come from a `checksums.txt` next to the `.deb` when the vendor publishes one, else from the downloaded file |
| `group=<name>` | apt | `--install` adds the user (`$USER`) to that group, `--uninstall` removes the user again (tolerant when not a member); takes effect at the next login |
| `user-service=<unit>` | apt | `--install` runs `systemctl --user enable <unit>`, `--uninstall` runs `disable` (best effort) |
| `optional` | apt | warn and skip (return 10) instead of failing when the apt archive has no such package |
| `tag=<tag>`, `sha256-amd64=<hex>`, `sha256-arm64=<hex>` | github-release | the pinned release and the lowercase sha256 of this architecture's asset; required. Install and upgrade download exactly that tag and refuse a file with another hash (no override, `CLI_ASSUME_YES` included); an upgrade installs the pin, never a newer release. `--bump` sets all three from the latest release and that release's own asset digests (`releases/tags/<tag>`) |
| `amd64=<asset>`, `arm64=<asset>`, `extract=<member>` | github-release | asset per architecture (`{tag}` is the release tag, `{version}` the tag without a leading `v`); `extract` is the binary inside a tarball (`{asset}` in it is the asset name without `.tar.gz`/`.tgz`, for a tarball with one directory: `uv-x86_64-unknown-linux-gnu.tar.gz` holds `{asset}/uv`) |
| `asset=<file>`, `dest=<dir>`, `tag=<tag>`, `sha256=<hex>` | download-zip | release asset to fetch, the directory to unpack it into, and the pinned release and sha256 of the zip (required, same refusal and `--bump` as github-release). A zip with a symlink entry (`unzip -Z` mode starting with `l`) or an absolute or `..` path is refused before anything is unpacked |
| `dest=<dir>`, `ref=<40-hex sha>` | git-clone | clone target (a leading `~` means `$HOME`) and the commit it is pinned to. With `ref`, install clones without a checkout, then fetches the sha, checks it out detached and verifies `HEAD`; upgrade moves a clean clone to the pin only and never follows the branch; `--bump` sets `ref` to the tip of the remote's default branch. Without `ref` install and upgrade take that tip |
| `sha256=<hex>` | vendor-script | required: the sha256 of the installer script. A script that hashes differently is refused, with or without a terminal and `CLI_ASSUME_YES` (which only answers the confirm). `--bump` downloads the script again and rewrites the pin: read the script before committing the new hash |
| `upgrade=<command>` | vendor-script | the tool's own updater, run by `--upgrade` instead of the script |
| `reinstall` | vendor-script | no updater: `--upgrade` runs the installer again (same confirm gate), unless `NAME --version` already names `tag=` as a whole word (a leading `v` ignored) |
| `bundle=<https url>`, `bundle-env=<VAR>`, `tag=<tag>`, `sha256-amd64=<hex>`, `sha256-arm64=<hex>` | vendor-script | for an installer that fetches "latest" itself but can be handed a local payload (zed's `install.sh` reads `$ZED_BUNDLE_PATH`): the channel downloads the payload (`{tag}` is `tag=`, `{machine}` is `uname -m`), verifies it against the pinned sha256 and starts the script with `VAR` set to its path. `--bump` supports a GitHub release url (`https://github.com/<owner>/<repo>/releases/download/{tag}/<asset>`) and sets the tag and both digests |
| `remove=<~/path>,...` | vendor-script | the paths under `$HOME` the installer leaves; `--uninstall` deletes exactly those. A path must be `~/dir/file` made of letters, digits, `.`, `_`, `-` and single `/`: `~//`, a `.` or empty segment, a trailing `/` and `..` are refused, so no spelling can expand to `$HOME` |
| `title=<name>`, `dir=<dir>`, `bin=<path>` | app-tarball | the three required options: the app's display name (messages and the generated `.desktop` `Name=`), its directory `~/Applications/<dir>`, and the binary inside it (installed means that file is executable; `~/.local/bin/<row name>` links to it) |
| `release=<version>`, `sha256-amd64=<hex>`, `sha256-arm64=<hex>` | app-tarball | required: the pinned release (`{release}` in the url) and the lowercase sha256 of that tarball per architecture. The download is verified before anything is replaced and a mismatch is refused (no override). `--bump` needs `release-feed=<https url>` (a JSON document) and `release-key=<jq path>` (the newest release in it, `.version`, `.TBA[0].build`); it takes each checksum from the vendor's `<tarball url>.sha256` file, or hashes the downloaded tarball when there is none. Needs `jq` |
| `amd64=<value>`, `arm64=<value>` | app-tarball | the value for this dpkg architecture: what replaces `{arch}` in the url (it may be empty: JetBrains' amd64 tarball has no arch suffix); any other architecture is refused |
| `strip=<n>` | app-tarball | unpack into `~/Applications/<dir>` dropping `n` leading path components; without it the tarball's own top-level directory must be `<dir>` and is unpacked into `~/Applications` |
| `desktop=<path>`, `icon=<path>` | app-tarball | the menu entry `~/.local/share/applications/<row name>.desktop`: `desktop` is the vendor's `.desktop` file inside `<dir>`, copied with its `Exec=` pointed at the installed binary; otherwise `icon` (a file inside `<dir>`) is required and the channel writes the entry itself. Paths are relative, without `..` |
| `note=<text>` | app-tarball | a warning printed after a successful `--install` (a first-launch step), not after `--upgrade` |
| `version=<path>` | app-tarball | the file inside `<dir>` that records the installed version: the `"version"` key of a `.json` file, else its first line (Toolbox: `bin/build.txt`, Postman: `app/resources/app/package.json`). `--check` and the upgrade row show it; without it, or when the file is missing, they show `installed` |
| `<plugin id>`, `ide=<product>` | jetbrains-plugin | the JetBrains Marketplace plugin id (`com.mallowigi`) and the IDE that installs it with its own `installPlugins` (`WebStorm`: the binary inside `WebStorm.app` on macOS, Toolbox's `webstorm` script on Linux). Installed means a plugin whose jar declares that id is in the newest `<product><version>` plugins directory (`<config dir>/plugins` on macOS, `~/.local/share/JetBrains/<product><version>` itself on Linux). Install is skipped (10) while the IDE is missing, was never started, or is running; `--uninstall` removes it from every version; `--upgrade` does nothing, the IDE updates its plugins |

An apt spec names one package, or several separated by spaces (`docker-ce docker-ce-cli ...`): the first decides "installed" and is the one `--check` reports, `--install` and `--upgrade` act on all of them, and `--uninstall` removes those that are installed in one `apt-get remove`, never `purge`.

## Pins and `--bump`

Everything downloaded from a third party is pinned in the manifest row, and `--install` and `--upgrade` fetch exactly the pinned thing and refuse on a mismatch, with no confirm that overrides it: `github-release` and `download-zip` (`tag=` and sha256), `vendor-script` (`sha256=` of the script, `bundle=` with the payload's sha256 where the installer takes a local payload), `app-tarball` (`release=` and sha256), `git-clone` and `asdf` (`ref=` commit), `npm` (`name@version`), and `apt` rows with `deb=`. Moving a pin is an edit of the manifest, so it is a reviewable diff. The pins of `git-clone`, `asdf` and `npm` are optional; no manifest row sets them, so those follow upstream.

`run-manifest.sh --bump <--cli|--gui> [--only NAME]... [--dry-run]` does that edit and nothing else (it installs nothing and needs neither brew nor sudo). For each selected row of both OSes' manifests of the tier it asks the channel for the spec with the newest upstream pins, rewrites the row in the manifest files of the checkout (the real path behind the `~/.devkit/install` link) and prints the diff. A row whose lookup fails keeps its old pin and is listed at the end (exit 1); `--dry-run` prints the diff and writes nothing. The lookups are read-only network queries (`gh api`, `git ls-remote`, `npm view`, the vendor's feed); the hashes come from GitHub's asset digests, the vendor's checksum files, or the downloaded file itself, so read the diff and the upstream release before committing it.

A channel takes part by defining `_<channel>_bump SPEC` (dashes in the channel name become underscores, `_github_release_bump`) that prints the new spec on one line, using `spec_set SPEC KEY VALUE` to replace an option in place, and fails with a message on stderr when it cannot. The `apt` channel's hook is `_apt_deb_bump`, called for rows with `deb=` only. `brew` moves `tap-ref=` where a row has one. A channel without a hook (`uv`, `system`) pins nothing.

## Channel contract

Each channel defines these functions. `NAME` is the manifest row name, `SPEC` the spec of the current OS column.

| Function | Must |
|---|---|
| `channel_installed NAME SPEC` | return 0 if installed, else non-zero; print nothing |
| `channel_install NAME SPEC` | install; return non-zero on failure |
| `channel_upgrade NAME SPEC` | upgrade to the latest, or to the pinned version for a pinned row (never beyond the pin); return non-zero on failure |
| `channel_uninstall NAME SPEC` | remove only what `channel_install` created; return non-zero on failure |
| `channel_check NAME SPEC` | print the installed version on one line, plus ` (<location>)` for channels that install to a path of their own (`app-tarball`, `download-zip`, `git-clone`, `github-release`, `jetbrains-plugin`, `vendor-script`); return non-zero if missing |
| `channel_refresh NAME SPEC` | optional (`--refresh-keys`, Debian): re-fetch, verify and rewrite the vendor keys and repo files of an installed row; only `apt` has it |
| `channel_foreign NAME SPEC` | optional: return 0 when the app is on this machine but not managed by the channel (a drag-installed cask, a formula binary from elsewhere); `--upgrade` and `--uninstall` then print `Installed but not adopted` instead of `Not installed`; only `brew` has it |

`channel_install` and `channel_uninstall` may return 10 after printing why they did nothing (Ghostty on an archive without it, a Zed
that did not come from zed.dev, a WebStorm that is running): not a failure, and no "Installed:"/"Removed:" line follows.

Rules:

- Run every state-changing command through `cli_run CMD...` so `--dry-run` only reports it. Read-only queries run directly.
- The subshell inherits `set -e`, but `run-manifest.sh` calls channels inside `if`, which disables it: check every
  command with `|| return 1`.
- Helpers available from `run-manifest.sh`: `spec_main`, `spec_opt`, `spec_set`, `cli_run`, and everything in `functions.sh`.
- Never pipe a download straight into a shell. Never add repos or keys for a row marked `bootstrap`.
- Downloads are https only (`--proto '=https' --proto-redir '=https' --tlsv1.2`, `_dl_https`). A vendor apt key is trusted only when
  its file holds exactly the pinned primary fingerprint (`key_pin_matches`); a mismatch fails the row and writes nothing.
- State shared across rows lives in `$CLI_CACHE_DIR`, a scratch dir per run (`apt` refreshes the package index once per
  run before an upgrade there). `--refresh-keys` reaches the channels as `CLI_REFRESH_KEYS=1`; `run-manifest.sh` also exports
  `DEBIAN_FRONTEND=noninteractive` on Debian, so no apt call prompts.
- A `deb=` row skips the `--upgrade` download while the vendor's stamp (ETag and Last-Modified, or the versioned URL a
  redirect names; `_dl_remote_stamp` in `_download.sh`) matches the one kept in `~/.local/state/devkit/stamps/<row>` from
  the last install; an `app-tarball` row, whose url is versioned and pinned, keeps that url there and skips the download
  while it is the pinned one. A GUI `--uninstall` on Debian ends with one
  `apt-get autoremove -y`.
