# AGENTS.md

Rules for agents changing this repo. Personal rules in `~/.agents/AGENTS.md` apply too.

Look things up rather than expecting them here:

- [`README.md`](README.md): what each script does, the layout, the update gates, the GUI app table.
- [`CONTEXT.md`](CONTEXT.md): the repo's terms (gate, channel, tier, runtime, …).
- [`install/channels/README.md`](install/channels/README.md): the manifest row format, every spec option, the channel contract.
- `bin/functions.sh`: the shared helpers.

This repo holds only the manifests, the installers and the shared helpers (`bin/functions.sh`). Do not add git or editor config, system updaters or cleanup scripts here. The one shell config is `.zshrc.seed`, which the npx installer puts at `~/.zshrc`.

## Adding things

- **A CLI tool**: a row in both `install/macos.cli.manifest` and `install/debian.cli.manifest`, not a script. On Debian prefer apt, then npm (explicit package name), then a per-tool channel.
- **A GUI app**: a row, sorted by name, in each GUI manifest that has it (`install/macos.gui.manifest`, `install/debian.gui.manifest`), plus a line in the README app table. `test-static.sh` checks the manifests against that table.
- **A vendor apt repo**: a new `repo=` id in `_apt_repo_load` (`install/channels/_apt-repos.sh`) with the vendor's pinned primary fingerprint.
- **An install script** (only for an opt-in extra no manifest row can express):
  1. Create `install/<name>.sh` taking `--install` and `--uninstall` (usage and exit 1 otherwise); it works on both OSes (`detect_os`), and `--uninstall` fully reverses `--install`.
  2. Name any env var, path or shell init hook it needs in the README; this repo does not edit shell config.
  3. Document it in the README; print its command there, since nothing runs it automatically.
  Done when `bash tests/test-static.sh` passes with the script named in the README.
- **A script under `install/`**: source `functions.sh` (`${SCRIPT_DIR}/../bin/functions.sh` from `install/`) and use its helpers: `error_abort`, `require_os`, `backup_path` for every backup, `validate_input` for every untrusted value. Name the script in the README (`test-static.sh` fails otherwise) and give it a `tests/test-<name>.sh`.

## The npx installer

- `npm/cli.js` is the whole installer (`package.json` `files` ships only `npm/`). It clones and links `bin/` and `install/` into `~/.devkit`, and `install` and `upgrade` put `.zshrc.seed` at `~/.zshrc` (`applyZshrc`), and nothing else: never make it run `run-manifest.sh` or any gate-protected step, never make it link more of the repo into `~/.devkit`, or replace a `~/.devkit` link that points anywhere but at the checkout.
- `applyZshrc` writes only when `~/.zshrc` differs from the seed, first moves the old regular file to `~/.zshrc.bak-<timestamp>`, never replaces a `~/.zshrc` that is a link (managed elsewhere; it copies the target's content to a backup, then writes the seed into the target and keeps the link), never overwrites a backup, sets mode 600 on both files, and skips when `DEVKIT_SKIP_ZSHRC=1`. `uninstall` leaves `~/.zshrc` and its backups alone. Keep it that way; `tests/test-cli.sh` pins each.
- `tests/test-cli.sh` drives it against a local origin; it needs `node` and skips without it.
- Releases are tags `^v[0-9]+\.[0-9]+\.[0-9]+$` (one rule, in `cli.js`, `scripts/release.sh` and `release.yml`) cut by `scripts/release.sh` (a POSIX `sh` script, so `test-static.sh` does not scan it) as **signed** tags (`git tag -s`). `cli.js` `install` and `upgrade` verify the tag against `npm/release-key.asc` and the pinned fingerprint in a throwaway keyring and refuse otherwise; the only override is the test-only `DEVKIT_TEST_RELEASE_KEY_FILE` + `DEVKIT_TEST_RELEASE_FPR` pair, used by `tests/test-cli.sh`. `package.json` keeps `0.0.0`; do not edit the version.
- Other tools call the local `npm/cli.js` (`check`, `upgrade vX.Y.Z`, exit codes 0/1/2), never `npx`; keep that command line stable. Text from git is stripped of control characters before printing (`cli.js` `clean`).

## Paths and links

- `$HOME/.devkit` is a real folder holding links to the clone's `bin/` and `install/` (made by the npx installer; the clone lives wherever `DEVKIT_REPO_DIR` says). Scripts use that path or derive the repo root from their own location (`pwd -P`); no hardcoded paths.
- Nothing here is linked into `$HOME` (the npx installer copies `.zshrc.seed` to `~/.zshrc`, see above). Other tools may call `~/.devkit/install/run-manifest.sh` and source `~/.devkit/bin/functions.sh`: renaming or moving either breaks them.
- `bin/functions.sh` is the one copy of the shared helpers; other tools source it from `~/.devkit/bin` (`$DEVKIT_DIR` overrides), so a change to a helper can break them.

## Safety invariants

Each of these was a deliberate fix. Do not regress them.

- **Gates fail closed.** `vendor-script` rows prompt with `confirm`, which declines without a tty; only `CLI_ASSUME_YES=1` (exactly `1`) overrides it, and it never skips the sha256 check. Never make a gate default-yes.
- **Downloads are https only** (`_dl_https`), and a vendor apt key is trusted only when `key_pin_matches` agrees.
- **Third-party downloads are pinned and refused on a mismatch.** A row of `github-release`, `download-zip`, `vendor-script`, `app-tarball`, `git-clone`, `asdf`, `npm` or an `apt` `deb=` carries its tag, sha256, commit or version; install and upgrade fetch exactly that, and no confirm or `*_ASSUME_YES` accepts a different hash. A new such channel gets the same pins and a `_<channel>_bump` hook (`--bump`, see `install/channels/README.md`); a channel never reads "latest" when installing, except `git-clone` and `asdf` rows without `ref=` and `npm` rows without a version (by choice); a third-party `brew` tap is pinned only when its row has `tap-ref=`. A `vendor-script` `remove=` path is `~/dir/file` only (no `//`, `.` segment or `$HOME`).
- **Deliberately absent**, do not add: pins for what apt and Homebrew install (third-party taps included), or a lock file (those follow their package manager).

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
