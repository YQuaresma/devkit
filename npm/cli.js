#!/usr/bin/env node
// npx installer. Run it as `npx 'github:YQuaresma/devkit#semver:*'`: the
// `#semver:*` suffix makes npm fetch the newest release tag instead of main.
// It clones the repo and links bin/ and install/ into ~/.devkit, and replaces ~/.zshrc with .zshrc.seed when they differ
// (the old file is kept as ~/.zshrc.bak-<timestamp>). It installs nothing else: run-manifest.sh does that, behind its own gates.
"use strict";

const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const env = process.env;
const home = os.homedir();
const devkitDir = path.resolve(env.DEVKIT_REPO_DIR || path.join(home, "Developer", "Repos", "devkit"));
const repoUrl = env.DEVKIT_REPO || "https://github.com/YQuaresma/devkit.git";
const branch = env.DEVKIT_BRANCH || "main";

// ~/.devkit is the path every script uses; it is not configurable.
const homeLink = path.join(home, ".devkit");
const homeLinks = ["bin", "install"]; // the only parts of the checkout linked into ~/.devkit

// Releases are tags signed by the owner's key. The fingerprint is pinned here and the public key
// ships beside this file; verification imports it into a throwaway keyring, so nothing needs to be
// in the user's own. TEST ONLY: tests/test-cli.sh sets DEVKIT_TEST_RELEASE_KEY_FILE and
// DEVKIT_TEST_RELEASE_FPR (both, or neither is used) to sign fixture tags with a throwaway key.
const RELEASE_FPR = "EE31823D2AEF2A36B2C8921BF8917E2CD78733A5";
const releaseKeyFile = env.DEVKIT_TEST_RELEASE_KEY_FILE && env.DEVKIT_TEST_RELEASE_FPR
  ? env.DEVKIT_TEST_RELEASE_KEY_FILE
  : path.join(__dirname, "release-key.asc");
const releaseFpr = env.DEVKIT_TEST_RELEASE_KEY_FILE && env.DEVKIT_TEST_RELEASE_FPR
  ? env.DEVKIT_TEST_RELEASE_FPR.toUpperCase()
  : RELEASE_FPR;
const releaseRe = /^v\d+\.\d+\.\d+$/; // the one rule for what a release tag is

const NPX = "npx 'github:YQuaresma/devkit#semver:*'";

const USAGE = `Usage: ${NPX} [command]

  install           clone the repo at the latest release, link its bin/ and install/
                    into ~/.devkit, and put .zshrc.seed at ~/.zshrc (default)
  upgrade [vX.Y.Z]  fast-forward the checkout to the latest release (or the given
                    one), relink, and refresh ~/.zshrc from .zshrc.seed
  check             report whether a newer release exists (exit 1 if so, 2 on failure)
  uninstall         remove the links (checkout, ~/.zshrc and backups stay)

~/.zshrc is replaced only when it differs from .zshrc.seed; the old one is first moved
to ~/.zshrc.bak-<timestamp>. A ~/.zshrc that is a link stays: its content is copied to the backup
and the seed is written into the file it points to.
DEVKIT_SKIP_ZSHRC=1 leaves ~/.zshrc alone.

Env: DEVKIT_REPO_DIR (default ~/Developer/Repos/devkit)
DEVKIT_REPO, DEVKIT_BRANCH (default main, used for the clone).
Releases are the git tags matching v<major>.<minor>.<patch> signed by the release key;
install and upgrade refuse a tag whose signature does not verify.`;

function git(args, { cwd = devkitDir, inherit = false } = {}) {
  const r = spawnSync("git", args, {
    cwd,
    encoding: "utf8",
    stdio: inherit ? "inherit" : ["ignore", "pipe", "pipe"],
    env: { ...env, GIT_TERMINAL_PROMPT: "0" },
  });
  if (r.error) throw new Error(`git is required (${r.error.message})`);
  return { ok: r.status === 0, status: r.status, out: (r.stdout || "").trim() };
}

// Text from git (commit subjects, tag messages, gpg output) is attacker-controlled: drop control
// characters (ESC, CR, ...) before it reaches the terminal. Newline is kept.
function clean(s) {
  return String(s).replace(/[\x00-\x09\x0b-\x1f\x7f-\x9f]/g, "");
}

// Require a good signature on refs/tags/<tag> from the pinned release key (primary-key
// fingerprint of the VALIDSIG line), checked against a throwaway keyring.
function verifyTag(tag) {
  const gh = fs.mkdtempSync(path.join(os.tmpdir(), "devkit-gpg-"));
  const genv = { ...env, GNUPGHOME: gh };
  try {
    const imp = spawnSync("gpg", ["--batch", "--no-tty", "--import", releaseKeyFile], { env: genv, encoding: "utf8" });
    if (imp.error || imp.status !== 0) {
      throw new Error(`devkit: cannot verify ${tag}: importing the release key failed (is gpg installed?)`);
    }
    const r = spawnSync("git", ["verify-tag", "--raw", `refs/tags/${tag}`], { cwd: devkitDir, env: genv, encoding: "utf8" });
    const valid = (r.stderr || "").split("\n").some((l) => {
      const f = l.trim().split(/\s+/);
      return f[0] === "[GNUPG:]" && f[1] === "VALIDSIG" && (f[11] || "").toUpperCase() === releaseFpr;
    });
    if (r.status !== 0 || !valid) {
      throw new Error(`devkit: refusing ${tag}: its signature is missing or not from the release key ${releaseFpr}`);
    }
  } finally {
    spawnSync("gpgconf", ["--kill", "gpg-agent"], { env: genv, stdio: "ignore" });
    fs.rmSync(gh, { recursive: true, force: true });
  }
}

function lstat(p) {
  try {
    return fs.lstatSync(p);
  } catch {
    return null;
  }
}

function realpath(p) {
  try {
    return fs.realpathSync(p);
  } catch {
    return null;
  }
}

function install() {
  let fresh = false;
  const st = lstat(devkitDir);
  if (st && fs.existsSync(path.join(devkitDir, ".git"))) {
    console.log(`Using the existing checkout in ${devkitDir}`);
  } else if (st) {
    throw new Error(`${devkitDir} exists and is not a git checkout; remove it or set DEVKIT_REPO_DIR`);
  } else {
    fs.mkdirSync(path.dirname(devkitDir), { recursive: true });
    const r = git(["clone", "--quiet", "--branch", branch, repoUrl, devkitDir], {
      cwd: process.cwd(),
      inherit: true,
    });
    if (!r.ok) throw new Error("git clone failed");
    fresh = true;
  }
  if (fresh) {
    // Fresh clone, nothing to lose: put the branch on the latest release.
    const tag = latestTag();
    if (tag) {
      try {
        verifyTag(tag);
      } catch (e) {
        fs.rmSync(devkitDir, { recursive: true, force: true }); // the clone made just now, never trusted
        throw e;
      }
      git(["reset", "--hard", "--quiet", tag]);
    }
    console.log(tag ? `Release ${tag}` : "No releases yet; using the tip of the branch");
  }
  link();
  applyZshrc();
  console.log("\nInstalled. Nothing else was installed: run the installer yourself, it asks before running vendor scripts:");
  console.log("\n  bash ~/.devkit/install/run-manifest.sh --cli --install\n");
  console.log(`Update with: ${NPX} upgrade`);
}

// Link `from` at `to`; move anything in the way to `backup` first.
function linkOne(from, to, backup, label) {
  const st = lstat(to);
  if (st?.isSymbolicLink() && fs.readlinkSync(to) === from) return;
  if (st) {
    fs.mkdirSync(backup, { recursive: true });
    fs.renameSync(to, path.join(backup, path.basename(to)));
    console.log(`backed up ${label} to ${backup}/`);
  }
  fs.symlinkSync(from, to);
  console.log(`linked ${label}`);
}

// ~/.devkit is a real folder holding links to the checkout's bin/ and install/
// (nothing else of the repo is exposed). Anything in the way of a link is moved to a backup; a ~/.devkit that is a link to the
// checkout (an earlier layout) is replaced by the folder; a link elsewhere stops the run.
function link() {
  const backup = path.join(`${homeLink}.backup`, new Date().toISOString().replace(/\D/g, "").slice(0, 14));
  const st = lstat(homeLink);
  if (st?.isSymbolicLink()) {
    if (realpath(homeLink) !== realpath(devkitDir)) {
      throw new Error(`${homeLink} is a link to somewhere else; move it away first`);
    }
    fs.unlinkSync(homeLink);
    console.log("removed the ~/.devkit link of an earlier install; it is a folder now");
  } else if (st && !st.isDirectory()) {
    throw new Error(`${homeLink} exists and is not a folder; move it away first`);
  }
  fs.mkdirSync(homeLink, { recursive: true });
  for (const name of homeLinks) {
    linkOne(path.join(devkitDir, name), path.join(homeLink, name), backup, `~/.devkit/${name}`);
  }
}

// Put the checkout's .zshrc.seed at ~/.zshrc, but only when the content differs. A regular file in the way is
// moved to ~/.zshrc.bak-<timestamp> first, never overwritten; both are mode 600. A link is managed elsewhere
// (dotfiles repo): its content is copied to the backup, then the seed is written into the link's target and the
// link stays. DEVKIT_SKIP_ZSHRC=1 skips it.
function zshrcBackupName(dest) {
  return `${dest}.bak-${new Date().toISOString().replace(/\D/g, "").slice(0, 14)}`;
}

// True when a ~/.zshrc.bak-* file already holds exactly this content.
function hasIdenticalBackup(dest, content) {
  const prefix = `${path.basename(dest)}.bak-`;
  for (const name of fs.readdirSync(path.dirname(dest))) {
    if (!name.startsWith(prefix)) continue;
    try {
      if (fs.readFileSync(path.join(path.dirname(dest), name)).equals(content)) return true;
    } catch {}
  }
  return false;
}

function applyZshrc() {
  if (env.DEVKIT_SKIP_ZSHRC === "1") return;
  const seed = path.join(devkitDir, ".zshrc.seed");
  const dest = path.join(home, ".zshrc");
  let want;
  try {
    want = fs.readFileSync(seed);
  } catch {
    return; // a release without a seed
  }
  const st = lstat(dest);
  if (st?.isDirectory()) throw new Error(`${dest} is a folder; move it away first`);
  if (st?.isSymbolicLink()) {
    let have = null;
    try {
      have = fs.readFileSync(dest); // follows the link
    } catch {} // dangling: nothing to copy
    if (have?.equals(want)) return;
    if (have && !hasIdenticalBackup(dest, have)) {
      const backup = zshrcBackupName(dest);
      if (lstat(backup)) throw new Error(`${backup} already exists; move it away first`);
      fs.writeFileSync(backup, have, { mode: 0o600, flag: "wx" }); // a copy of the content; the link stays
      fs.chmodSync(backup, 0o600);
      console.log(`copied ~/.zshrc to ${backup}`);
    }
    fs.writeFileSync(dest, want); // follows the link: the target gets the seed, the link stays; its mode is kept
    console.log(`installed .zshrc.seed through the ~/.zshrc link into ${fs.realpathSync(dest)}`);
    return;
  }
  if (st) {
    let have = null;
    try {
      have = fs.readFileSync(dest);
    } catch {}
    if (have?.equals(want)) return;
    const backup = zshrcBackupName(dest);
    if (lstat(backup)) throw new Error(`${backup} already exists; move it away first`);
    fs.renameSync(dest, backup);
    fs.chmodSync(backup, 0o600); // an old .zshrc may hold secrets
    console.log(`backed up ~/.zshrc to ${backup}`);
  }
  fs.writeFileSync(dest, want, { mode: 0o600, flag: "wx" });
  fs.chmodSync(dest, 0o600); // the mode above is filtered by the umask; this one is exact
  console.log("installed ~/.zshrc from .zshrc.seed");
}

function latestTag() {
  return git(["tag", "--list", "v*", "--sort=-v:refname"]).out.split("\n").find((t) => releaseRe.test(t)) || null;
}

// Fetch tags, then resolve the release to move to (the given one, else the
// latest). Returns { tag, remote, local }, or null when the fetch fails.
function fetchTarget(version) {
  const f = git(["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=10", "fetch", "--quiet", "--tags", "origin"]);
  if (!f.ok) return null;
  if (version !== undefined && !releaseRe.test(version)) throw new Error("devkit: a release is a tag like v1.2.3");
  const tag = version || latestTag();
  if (!tag) throw new Error("devkit: no releases found (tags like v1.2.3)");
  const rev = git(["rev-parse", "--verify", "--quiet", `refs/tags/${tag}^{commit}`]);
  if (!rev.ok) throw new Error(`devkit: no release ${tag}`);
  return { tag, remote: rev.out, local: git(["rev-parse", "HEAD"]).out };
}

// Equal, or the checkout is already past the release.
function upToDate({ remote, local }) {
  return remote === local || git(["merge-base", "--is-ancestor", remote, "HEAD"]).ok;
}

// One line for "nothing to update": at the release, or already past it.
function describeUpToDate({ tag, remote, local }, what) {
  return remote === local
    ? `devkit: up to date at ${tag}`
    : `devkit: nothing to update; this checkout is already past ${what} ${tag}`;
}

function requireCheckout() {
  if (!fs.existsSync(path.join(devkitDir, ".git"))) {
    throw new Error(`No checkout at ${devkitDir}. Run "install" first or set DEVKIT_REPO_DIR.`);
  }
}

function check() {
  requireCheckout();
  let t;
  try {
    t = fetchTarget();
  } catch (e) {
    console.error(e.message);
    return 2;
  }
  if (!t) {
    console.error("devkit: fetch failed");
    return 2;
  }
  if (upToDate(t)) {
    console.log(describeUpToDate(t, "latest release"));
    return 0;
  }
  console.log(`devkit: release ${t.tag} is available`);
  return 1;
}

function upgrade() {
  requireCheckout();
  const t = fetchTarget(process.argv[3]);
  if (!t) throw new Error("devkit: fetch failed");
  if (upToDate(t)) {
    console.log(describeUpToDate(t, "release"));
    link();
    applyZshrc();
    return;
  }
  verifyTag(t.tag);
  if (git(["status", "--porcelain"]).out) {
    throw new Error(`devkit: ${devkitDir} has local changes; commit or discard them first`);
  }
  if (!git(["merge", "--ff-only", "--quiet", t.remote]).ok) {
    throw new Error(`devkit: cannot fast-forward to ${t.tag}; resolve it by hand in ${devkitDir}`);
  }
  console.log(`devkit: updated to ${t.tag}`);
  console.log(clean(git(["log", "--oneline", `${t.local}..HEAD`]).out));
  link();
  applyZshrc();
}

function uninstall() {
  const st = lstat(homeLink);
  const checkoutReal = realpath(devkitDir);
  if (st?.isSymbolicLink() && checkoutReal !== null && realpath(homeLink) === checkoutReal) {
    fs.unlinkSync(homeLink); // the whole-folder link of an earlier install
    console.log("removed ~/.devkit");
  }
  for (const name of homeLinks) {
    const p = path.join(homeLink, name);
    if (lstat(p)?.isSymbolicLink() && fs.readlinkSync(p) === path.join(devkitDir, name)) {
      fs.unlinkSync(p);
      console.log(`removed ~/.devkit/${name}`);
    }
  }
  try {
    fs.rmdirSync(homeLink); // only when nothing else is in it
    console.log("removed ~/.devkit");
  } catch {}
  console.log(`Checkout kept in ${devkitDir}; delete it yourself to finish. Backups, if any: ${homeLink}.backup/`);
  console.log("~/.zshrc and its .bak-* backups were left as they are.");
  console.log("Nothing run-manifest.sh installed was removed: see its --uninstall.");
}

const commands = { install, upgrade, check, uninstall };
const command = process.argv[2] || "install";

if (command === "-h" || command === "--help") {
  console.log(USAGE);
} else if (!(command in commands)) {
  console.error(USAGE);
  process.exitCode = 2;
} else {
  try {
    process.exitCode = commands[command]() ?? 0;
  } catch (e) {
    console.error(e.message);
    process.exitCode = 1;
  }
}
