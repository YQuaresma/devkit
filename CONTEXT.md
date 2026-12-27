# Devkit

The installers and updater of a personal macOS and Debian machine: package manifests, the channels that apply them, and the system update. Config files live in the dotfiles repo.

## Language

### Updates

**Gate**:
A prompt that must be answered before newly fetched code is run, and that declines when no terminal is available.
_Avoid_: approval step, review step

### Software

**CLI utility**:
A command-line tool, font or shell framework piece installed by `run-manifest.sh` from a row of `install/macos.cli.manifest` / `install/debian.cli.manifest`.
_Avoid_: package, dev tool

**Channel**:
The mechanism that installs one CLI utility or GUI app on one OS: `brew`, `apt`, `npm`, `asdf`, `uv`, `github-release`, `download-zip`, `vendor-script`, `git-clone`, `app-tarball`, `jetbrains-plugin`, `login-shell`, or `system` (verify only). Each is a script in `install/channels/` except `system`, which is built into `run-manifest.sh`.
_Avoid_: source, backend, provider

**Tier**:
One of the three groups the installers manage: the CLI tier (same utilities on both OSes, from the manifest), Runtimes (asdf, uv), and the extras (GUI apps, Docker included, opt-in, free to diverge per OS: the GUI manifests list Docker as one `docker-desktop` row on macOS and two independent rows, `docker-engine` and `docker-desktop`, on Debian).
_Avoid_: layer, stack

**Runtime**:
A language or build tool version installed through asdf (Node, Go, Terraform, pnpm, .NET SDK); each is a manifest row on the `asdf` channel.
_Avoid_: dev tool, SDK

**GUI app**:
A desktop application, a row of `install/macos.gui.manifest` / `install/debian.gui.manifest` installed by `run-manifest.sh --gui` through a channel (Homebrew cask, apt repo or `.deb`, tarball, vendor script).
_Avoid_: app (alone), package

**Unpinned**:
Resolved to the newest upstream release on every update, with nothing recording the previous version. CLI utilities and Runtimes are unpinned.
_Avoid_: floating, rolling, latest
