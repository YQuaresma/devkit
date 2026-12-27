# AGENTS.md

Rules for agents changing this repo. Personal rules in `~/.agents/AGENTS.md` apply too.

Look things up rather than expecting them here:

- [`README.md`](README.md): what each script does, the layout, the update gates, the GUI app table.
- [`CONTEXT.md`](CONTEXT.md): the repo's terms (gate, channel, tier, runtime, …).
- [`install/channels/README.md`](install/channels/README.md): the manifest row format, every spec option, the channel contract.
- `bin/functions.sh`: the shared helpers.

This repo holds only the manifests, the installers, the updater, the cleanup scripts and the shared helpers. Shell, git, editor and other config, the symlinks into `$HOME`, and the Pi-hole scripts live in the dotfiles repo; do not add them here.

## Adding things

- **A CLI tool**: a row in both `install/macos.cli.manifest` and `install/debian.cli.manifest`, not a script. On Debian prefer apt, then npm (explicit package name), then a per-tool channel.
- **A GUI app**: a row, sorted by name, in each GUI manifest that has it (`install/macos.gui.manifest`, `install/debian.gui.manifest`), plus a line in the README app table. `test-static.sh` checks the manifests against that table.
- **A vendor apt repo**: a new `repo=` id in `_apt_repo_load` (`install/channels/_apt-repos.sh`) with the vendor's pinned primary fingerprint.
- **An install script** (only for an opt-in extra no manifest row can express):
  1. Create `install/<name>.sh` taking `--install` and `--uninstall` (usage and exit 1 otherwise); it works on both OSes (`detect_os`), and `--uninstall` fully reverses `--install`.
  2. Add env vars, paths or init hooks to the dotfiles repo's `.zshrc` (and `.bashrc`) inside the existing OS conditionals.
  3. Document it in the README; print its command there, since nothing runs it automatically.
  Done when `bash tests/test-static.sh` passes with the script named in the README.
- **A script under `bin/` or `install/`**: source `functions.sh` (`${SCRIPT_DIR}/functions.sh` from `bin/`, `${SCRIPT_DIR}/../bin/functions.sh` from `install/`) and use its helpers: `error_abort`, `require_os`, `backup_path` for every backup, `validate_input` for every untrusted value. Name the script in the README (`test-static.sh` fails otherwise) and give it a `tests/test-<name>.sh`.

## The npx installer

- `npm/cli.js` is the whole installer (`package.json` `files` ships only `npm/`). It clones, links `bin/` and `install/` into `~/.devkit` and the `bin/` scripts into `~/bin`, and nothing else: never make it run `run-manifest.sh` or any gate-protected step, and never make it link more of the repo into `~/.devkit`, or replace a `~/.devkit` link that points anywhere but at the checkout.
- The links in `~/bin` must stay `~/.devkit/bin/<script>`, the same path the dotfiles' `sys-symlinks.sh` links, or the two tools back each other's link up on every run.
- `tests/test-cli.sh` drives it against a local origin; it needs `node` and skips without it.
- Releases are tags `vMAJOR.MINOR.PATCH` cut by `scripts/release.sh` (a POSIX `sh` script, so `test-static.sh` does not scan it). `package.json` keeps `0.0.0`; do not edit the version.

## Paths and links

- `$HOME/.devkit` is a real folder holding links to the clone's `bin/` and `install/` (made by the npx installer; the clone lives wherever `DEVKIT_REPO_DIR` says), and `$HOME/.dotfiles` is the dotfiles clone. Scripts use those two paths or derive the repo root from their own location (`pwd -P`); no hardcoded paths.
- Nothing here is linked into `$HOME`. The dotfiles repo's `sys-symlinks.sh` links `~/.devkit/bin/sys-update.sh` into `~/bin`, and its shell config calls `~/.devkit/install/run-manifest.sh`. Renaming or moving either script means changing the dotfiles repo too.
- `bin/functions.sh` is the one copy of the shared helpers: the dotfiles repo's scripts source it from `~/.devkit/bin` (`$DEVKIT_DIR` overrides), so a change to a helper can break them. Run the dotfiles tests too.
- Scripts in `bin/` are reached through symlinks in `~/bin`, so each resolves its own symlink before locating `functions.sh` (copy the `SCRIPT_PATH` loop from `sys-update.sh`).
- The dotfiles' `sys-symlinks.sh` is only called (`--check` after an install); this repo never edits dotfiles.

## Safety invariants

Each of these was a deliberate fix. Do not regress them.

- **Gates fail closed.** The self-updates (`~/.devkit` through the npx `upgrade`, `~/.dotfiles` through git) and `vendor-script` rows prompt with `confirm`, which declines without a tty. Only `DOTFILES_UPDATE_ASSUME_YES=1` / `CLI_ASSUME_YES=1`, exactly `1`, override them. Never make them default-yes. (The first one keeps its name though it covers both repos: a renamed variable would silently turn an existing override into a decline.)
- **The self-update never discards local commits unattended**: a diverged branch is rebased after the confirm, with its old tip saved to `backup/<branch>-<timestamp>`; a failed rebase is aborted.
- **Incoming commit subjects are untrusted**: control characters are stripped before printing. Unsigned or foreign-signed commits are reported, not rejected (GitHub's web merges are signed by a key most keyrings lack).
- **Downloads are https only** (`_dl_https`), and a vendor apt key is trusted only when `key_pin_matches` agrees.
- **Deliberately absent**, do not add: version pins or a lock file for the CLI tier (it is unpinned on purpose).

## Portability

- Everything runs on macOS (BSD userland, system bash 3.2) and Debian (GNU). `test-static.sh` rejects bash 4+ syntax.
- Use plain `mktemp` / `mktemp -d`: GNU `mktemp -t` is deprecated and its suffix handling varies.
- Run `bash tests/run.sh --debian` (needs Docker) after changing installers or anything with a Debian-only branch; those tests skip on macOS.

## Tests

`tests/lib.sh` is a pure-bash harness. Each `t_*` function runs in a sandbox: a temp `$HOME`, isolated git config, and `stub`s first on `PATH` for anything external (`brew`, `apt-get`, `sudo`, `uname`, …), so the real machine is never touched. Scripts that run `main` on load cannot be sourced; `load_function` / `load_array` copy the function under test out of them. macOS is simulated with a `uname` stub.

```bash
bash tests/run.sh                    # every tests/test-*.sh in parallel
bash tests/run.sh manifest sys-      # files whose name contains one of these
bash tests/test-functions.sh regex   # one file, tests whose name contains "regex"
TEST_BASH=/bin/bash bash tests/run.sh   # macOS: under the system bash 3.2
```

- Keep the word "work" out of test file names (`framework` included): `.gitignore` ignores `*[Ww][Oo][Rr][Kk]*`.
- Anything that gates unattended execution gets a test pinning its fail-closed behaviour (no tty, `*_ASSUME_YES` other than `1`).
