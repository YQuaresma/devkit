#!/usr/bin/env node
// npx installer. Run it as `npx 'github:YQuaresma/devkit#semver:*'`: the
// `#semver:*` suffix makes npm fetch the newest release tag instead of main.
// It clones the repo, links bin/ and install/ into ~/.devkit and links sys-update.sh
// into ~/bin. It installs nothing else: run-manifest.sh does that, behind its own gates.
"use strict";

const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const env = process.env;
const home = os.homedir();
const devkitDir = env.DEVKIT_REPO_DIR || path.join(home, "Developer", "Repos", "devkit");
const binDir = env.DEVKIT_BIN_DIR || path.join(home, "bin");
const repoUrl = env.DEVKIT_REPO || "https://github.com/YQuaresma/devkit.git";
const branch = env.DEVKIT_BRANCH || "main";

// ~/.devkit is the path every script and the dotfiles repo use; it is not configurable.
const homeLink = path.join(home, ".devkit");
const homeLinks = ["bin", "install"]; // the only parts of the checkout linked into ~/.devkit
const binScripts = ["sys-update.sh", "sys-cleanup.sh", "sys-remove-dsstore.sh"]; // from bin/ of the checkout, linked into binDir

const NPX = "npx 'github:YQuaresma/devkit#semver:*'";

const USAGE = `Usage: ${NPX} [command]

  install           clone the repo at the latest release, link its bin/ and install/
                    into ~/.devkit and sys-update.sh into the bin folder (default)
  upgrade [vX.Y.Z]  fast-forward the checkout to the latest release (or the given
                    one) and relink
  check             report whether a newer release exists (exit 1 if so, 2 on failure)
  uninstall         remove the links (checkout and backups stay)

Env: DEVKIT_REPO_DIR (default ~/Developer/Repos/devkit), DEVKIT_BIN_DIR
(default ~/bin), DEVKIT_REPO, DEVKIT_BRANCH (default main, used for the clone).
Releases are the git tags matching v<major>.<minor>.<patch>.`;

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
    if (tag) git(["reset", "--hard", "--quiet", tag]);
    console.log(tag ? `Release ${tag}` : "No releases yet; using the tip of the branch");
  }
  link();
  if (!(env.PATH || "").split(path.delimiter).includes(binDir)) {
    console.log(`\n${binDir} is not on your PATH; add it to run ${binScripts.join(", ")} by name.`);
  }
  console.log("\nInstalled. Nothing else was installed: run the installer yourself, it asks before running vendor scripts:");
  console.log("\n  bash ~/.devkit/install/run-manifest.sh --install\n");
  console.log("The dotfiles repo (shell config, symlinks into $HOME) is separate: see its README.");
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
// (nothing else of the repo is exposed), and sys-update.sh is linked into binDir
// through it, the path the dotfiles' sys-symlinks.sh uses for the same link.
// Anything in the way of a link is moved to a backup; a ~/.devkit that is a link to the
// checkout (an earlier layout) is replaced by the folder; a link elsewhere stops the run.
function link() {
  const backup = (dir) => path.join(`${dir}.backup`, new Date().toISOString().replace(/\D/g, "").slice(0, 14));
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
    linkOne(path.join(devkitDir, name), path.join(homeLink, name), backup(homeLink), `~/.devkit/${name}`);
  }

  fs.mkdirSync(binDir, { recursive: true });
  for (const name of binScripts) {
    linkOne(path.join(homeLink, "bin", name), path.join(binDir, name), backup(binDir), name);
  }
}

const releasePattern = "v[0-9]*.[0-9]*.[0-9]*";

function latestTag() {
  return git(["tag", "--list", releasePattern, "--sort=-v:refname"]).out.split("\n")[0] || null;
}

// Fetch tags, then resolve the release to move to (the given one, else the
// latest). Returns { tag, remote, local }, or null when the fetch fails.
function fetchTarget(version) {
  const f = git(["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=10", "fetch", "--quiet", "--tags", "origin"]);
  if (!f.ok) return null;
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
    return;
  }
  if (git(["status", "--porcelain"]).out) {
    throw new Error(`devkit: ${devkitDir} has local changes; commit or discard them first`);
  }
  if (!git(["merge", "--ff-only", "--quiet", t.remote]).ok) {
    throw new Error(`devkit: cannot fast-forward to ${t.tag}; resolve it by hand in ${devkitDir}`);
  }
  console.log(`devkit: updated to ${t.tag}`);
  console.log(git(["log", "--oneline", `${t.local}..HEAD`]).out);
  link();
}

function uninstall() {
  const st = lstat(homeLink);
  if (st?.isSymbolicLink() && realpath(homeLink) === realpath(devkitDir)) {
    fs.unlinkSync(homeLink); // the whole-folder link of an earlier install
    console.log("removed ~/.devkit");
  }
  for (const name of binScripts) {
    const p = path.join(binDir, name);
    if (lstat(p)?.isSymbolicLink() && fs.readlinkSync(p) === path.join(homeLink, "bin", name)) {
      fs.unlinkSync(p);
      console.log(`removed ${name}`);
    }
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
  console.log(`Checkout kept in ${devkitDir}; delete it yourself to finish. Backups, if any: ${binDir}.backup/, ${homeLink}.backup/`);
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
