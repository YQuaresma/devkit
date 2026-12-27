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
| `<shell>` | login-shell | the spec's main value: the shell to make the login shell (`zsh`); installed means `$SHELL` is it. `--upgrade` and `--uninstall` do nothing (the previous shell is not recorded) |
| `bin=<name>` | apt | the package installs the binary as `<name>`; the channel links `~/.local/bin/<row name>` to it |
| `python` | uv | the only tool the uv channel manages: uv-managed Python (`uv python install` / `upgrade`) |
| `repo=<https url>` | asdf | plugin source for a plugin that is not in the asdf registry (terraform); passed to `asdf plugin add` |
| `repo=<id>` | apt | add that vendor apt source and its fingerprint-pinned key first: `google`, `1password` (deb822 `1password.sources`, the file the `1password` package writes itself; the `1password.list` an older version wrote is removed on install, upgrade and uninstall), `helium`, `mozilla` (also writes Firefox's apt pin and installs with `--allow-downgrades`; installed means Mozilla's real deb, not Ubuntu's snap stub), `ngrok`, `vscode`, `claude` (armored key kept at the path the `claude-desktop` package uses), `docker` (Docker's `ubuntu` or `debian` repo by `/etc/os-release`; shared by `docker-engine` and `docker-desktop`, so uninstalling one keeps the source while the other is installed). May be combined with `deb=`: the source is added first, for the `.deb`'s own dependencies |
| `deb=<https url>`, `arch=<dpkg arch>` | apt | install the `.deb` downloaded from the url instead of an apt package (`--upgrade` downloads it again); `arch` refuses any other architecture; `{arch}` in the url stands for this machine's dpkg architecture |
| `sha256-env=<VAR>` | apt (with `deb=`) | verify the downloaded `.deb` against the sha256 in the environment variable `VAR` when it is set; when it is not, warn that the `.deb` is installed unverified (a vendor "latest" url has no checksum to pin in the manifest). On a mismatch (usually a newer vendor build) it shows the installed and downloaded versions and the actual sha256, installs only after an interactive `confirm` (no tty or `CLI_ASSUME_YES` never accepts it), and prints the value to set `VAR` to |
| `group=<name>` | apt | `--install` adds the user (`$USER`) to that group, `--uninstall` removes the user again (tolerant when not a member); takes effect at the next login |
| `user-service=<unit>` | apt | `--install` runs `systemctl --user enable <unit>`, `--uninstall` runs `disable` (best effort) |
| `optional` | apt | warn and skip (return 10) instead of failing when the apt archive has no such package |
| `amd64=<asset>`, `arm64=<asset>`, `extract=<member>` | github-release | asset per architecture (`{tag}` is the release tag, `{version}` the tag without a leading `v`); `extract` is the binary inside a tarball |
| `asset=<file>`, `dest=<dir>` | download-zip | release asset to fetch and the directory to unpack it into |
| `dest=<dir>` | git-clone | clone target; a leading `~` means `$HOME` |
| `upgrade=<command>` | vendor-script | the tool's own updater, run by `--upgrade` instead of the script |
| `reinstall` | vendor-script | no updater: `--upgrade` runs the installer again (same confirm gate) |
| `latest=<https url>` | vendor-script (with `reinstall`) | `--upgrade` skips the installer when the url's JSON `{"version":"X"}` names the version `NAME --version` already prints; any doubt (no answer, odd version) runs it. `{machine}` in the url is `uname -m` |
| `remove=<~/path>,...` | vendor-script | the paths under `$HOME` the installer leaves; `--uninstall` deletes exactly those |
| `title=<name>`, `dir=<dir>`, `bin=<path>` | app-tarball | the three required options: the app's display name (messages and the generated `.desktop` `Name=`), its directory `~/Applications/<dir>`, and the binary inside it (installed means that file is executable; `~/.local/bin/<row name>` links to it) |
| `amd64=<value>`, `arm64=<value>` | app-tarball | the value for this dpkg architecture: what replaces `{arch}` in the url, or in the `feed=` path; any other architecture is refused |
| `feed=<jq path>` | app-tarball | the main url is a JSON release feed, not the tarball: the path (`{arch}` replaced as above, e.g. `.TBA[0].downloads.{arch}`) holds `.link` (the tarball) and `.checksumLink` (a sha256 file). Needs `jq`; the tarball is verified before anything is replaced and a mismatch refuses the install. Without it the url is the tarball, `{arch}` in it is replaced, and no checksum is checked |
| `strip=<n>` | app-tarball | unpack into `~/Applications/<dir>` dropping `n` leading path components; without it the tarball's own top-level directory must be `<dir>` and is unpacked into `~/Applications` |
| `desktop=<path>`, `icon=<path>` | app-tarball | the menu entry `~/.local/share/applications/<row name>.desktop`: `desktop` is the vendor's `.desktop` file inside `<dir>`, copied with its `Exec=` pointed at the installed binary; otherwise `icon` (a file inside `<dir>`) is required and the channel writes the entry itself. Paths are relative, without `..` |
| `note=<text>` | app-tarball | a warning printed after a successful `--install` (a first-launch step), not after `--upgrade` |
| `version=<path>` | app-tarball | the file inside `<dir>` that records the installed version: the `"version"` key of a `.json` file, else its first line (Toolbox: `bin/build.txt`, Postman: `app/resources/app/package.json`). `--check` and the upgrade row show it; without it, or when the file is missing, they show `installed` |
| `<plugin id>`, `ide=<product>` | jetbrains-plugin | the JetBrains Marketplace plugin id (`com.mallowigi`) and the IDE that installs it with its own `installPlugins` (`WebStorm`: the binary inside `WebStorm.app` on macOS, Toolbox's `webstorm` script on Linux). Installed means a plugin whose jar declares that id is in the newest `<product><version>` plugins directory (`<config dir>/plugins` on macOS, `~/.local/share/JetBrains/<product><version>` itself on Linux). Install is skipped (10) while the IDE is missing, was never started, or is running; `--uninstall` removes it from every version; `--upgrade` does nothing, the IDE updates its plugins |

An apt spec names one package, or several separated by spaces (`docker-ce docker-ce-cli ...`): the first decides "installed" and is the one `--check` reports, `--install` and `--upgrade` act on all of them, and `--uninstall` removes those that are installed in one `apt-get remove`, never `purge`.

## Channel contract

Each channel defines these functions. `NAME` is the manifest row name, `SPEC` the spec of the current OS column.

| Function | Must |
|---|---|
| `channel_installed NAME SPEC` | return 0 if installed, else non-zero; print nothing |
| `channel_install NAME SPEC` | install; return non-zero on failure |
| `channel_upgrade NAME SPEC` | upgrade to the latest; return non-zero on failure |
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
- Helpers available from `run-manifest.sh`: `spec_main`, `spec_opt`, `cli_run`, and everything in `functions.sh`.
- Never pipe a download straight into a shell. Never add repos or keys for a row marked `bootstrap`.
- Downloads are https only (`--proto '=https' --proto-redir '=https' --tlsv1.2`, `_dl_https`). A vendor apt key is trusted only when
  its file holds exactly the pinned primary fingerprint (`key_pin_matches`); a mismatch fails the row and writes nothing.
- State shared across rows lives in `$CLI_CACHE_DIR`, a scratch dir per run (`apt` refreshes the package index once per
  run before an upgrade there). `--refresh-keys` reaches the channels as `CLI_REFRESH_KEYS=1`; `run-manifest.sh` also exports
  `DEBIAN_FRONTEND=noninteractive` on Debian, so no apt call prompts.
- A `deb=` or `app-tarball` row skips the `--upgrade` download while the vendor's stamp (ETag and Last-Modified, the
  versioned URL a redirect names, or a feed's versioned link; `_dl_remote_stamp` in `_download.sh`) matches the one kept
  in `~/.local/state/dotfiles/stamps/<row>` from the last install. A GUI `--uninstall` on Debian ends with one
  `apt-get autoremove -y`.
