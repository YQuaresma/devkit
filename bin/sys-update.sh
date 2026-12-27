#!/usr/bin/env bash
# System update — Homebrew (macOS) or apt/firmware (Debian), plus the CLI tier
# (run-manifest.sh --upgrade, which covers the asdf runtimes and Python) and the installed GUI apps on both. Every stage is a function; main() at the bottom calls them in order.
set -euo pipefail

# Resolve symlinks first: ~/bin links to this file, and functions.sh sits beside the real one.
SCRIPT_PATH="${BASH_SOURCE[0]}"
while [[ -L "$SCRIPT_PATH" ]]; do
    link_dir="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
    SCRIPT_PATH="$(readlink "$SCRIPT_PATH")"
    [[ "$SCRIPT_PATH" == /* ]] || SCRIPT_PATH="$link_dir/$SCRIPT_PATH"
done
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd -P)"
source "${SCRIPT_DIR}/functions.sh"
OS="$(detect_os)"

# ---------------------------------
# Update Homebrew
# ---------------------------------
update_brew() {
    header "Updating Homebrew & Formulae ..."
    brew update || return 1
    success "Homebrew updated."
}

# ---------------------------------
# Update Debian (APT index)
# ---------------------------------
# Index refresh only, mirroring update_brew. The OS-wide upgrade is upgrade_debian,
# which main() runs after the CLI tier.
update_debian() {
    header "Updating Debian package index..."
    fix_apt_hooks
    sudo apt update || return 1
    success "Debian package index updated."
}

# ---------------------------------
# Upgrade Debian (APT)
# ---------------------------------
upgrade_debian() {
    header "Upgrading Debian packages..."
    fix_apt_hooks
    sudo DEBIAN_FRONTEND=noninteractive apt full-upgrade -y \
        -o Dpkg::Options::='--force-confdef' \
        -o Dpkg::Options::='--force-confold' || return 1
    success "Debian packages upgraded."
}

# ---------------------------------
# Clean Up Debian (APT)
# ---------------------------------
cleanup_debian() {
    header "Cleaning up Debian packages..."
    sudo apt autoremove -y || return 1
    sudo apt clean || return 1
    success "Debian packages cleaned up."
}

# ---------------------------------
# Update Firmware (fwupd)
# ---------------------------------
update_firmware() {
    if ! command -v fwupdmgr &>/dev/null; then
        info "fwupd not installed — skipping firmware updates."
        return 0
    fi
    header "Checking firmware updates..."
    sudo fwupdmgr refresh
    sudo fwupdmgr get-updates
    if sudo fwupdmgr update --no-reboot-check; then
        success "Firmware updated."
    else
        warning "No firmware updates or update failed."
    fi
}

# ---------------------------------
# Update Repos (devkit through npx, dotfiles through git)
# ---------------------------------
# update_repo NAME — updates the checked-out branch of ~/.NAME (the dotfiles; the devkit has update_devkit) from its own
# upstream, so the dotfiles are current. It never
# switches branches: the checkout is what gets applied. Pulls only when the tree is clean;
# fast-forwards when strictly behind, rebases when diverged (see the apply step), and
# skips on a detached HEAD, no upstream, or uncommitted changes. Ahead-only = nothing to pull.
update_repo() {
    local name="$1"
    local repo="$HOME/.${name}"
    header "Updating ${name} repo..."

    if [[ ! -d "$repo/.git" ]]; then
        warning "~/.${name} isn't a git repo — skipping ${name} update."
        return 0
    fi

    local branch remote merge_ref upstream
    branch="$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null || true)"
    if [[ -z "$branch" ]]; then
        warning "~/.${name} is on a detached HEAD at $(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo '?') — skipping ${name} update."
        info "Run \`git -C ~/.${name} switch main\` to return to a branch, then re-run."
        return 0
    fi

    # The checked-out branch IS the configuration this run applies (CLI manifest, the
    # scripts): it is updated from its own upstream and never switched.
    remote="$(git -C "$repo" config "branch.${branch}.remote" 2>/dev/null || true)"
    merge_ref="$(git -C "$repo" config "branch.${branch}.merge" 2>/dev/null || true)"
    if [[ -z "$remote" || "$remote" == "." || -z "$merge_ref" ]]; then
        info "'${branch}' has no remote upstream branch — nothing to pull."
        return 0
    fi
    upstream="${remote}/${merge_ref#refs/heads/}"

    if [[ -n "$(git -C "$repo" status --porcelain)" ]]; then
        warning "~/.${name} has uncommitted local changes — skipping ${name} update."
        return 0
    fi

    info "Checking for ${name} updates (${branch})..."
    if ! git -C "$repo" fetch --quiet "$remote" "+${merge_ref}:refs/remotes/${upstream}" 2>/dev/null; then
        warning "Failed to fetch ${upstream} (deleted or unreachable?) — skipping ${name} update."
        return 0
    fi

    # Everything originating from origin (subjects, author names, signer
    # fields) is attacker-controlled text: strip control characters (ESC, CR,
    # ...) before it reaches the terminal. Newline (\012) is kept as the record
    # separator.
    strip_cc() { LC_ALL=C tr -d '\000-\010\013-\037\177'; }

    local ahead behind
    read -r ahead behind < <(git -C "$repo" rev-list --left-right --count "HEAD...${upstream}")
    if (( behind == 0 )); then
        if (( ahead == 0 )); then
            success "~/.${name} already up to date. (${branch})"
        else
            info "Nothing to pull - local branch is ${ahead} commit(s) ahead of ${upstream}."
        fi
        return 0
    fi

    # Diverged: the local-only commits are rebased onto the upstream (see the apply step
    # below), after the usual review + confirmation.
    local diverged=0 confirm_msg="Apply these updates to ~/.${name}?"
    if (( ahead > 0 )); then
        diverged=1
        confirm_msg="Apply these updates and rebase '${branch}' onto ${upstream}?"
        warning "'${branch}' has diverged from ${upstream} (${ahead} ahead, ${behind} behind) — rebasing your local-only commits onto it."
        highlight "Local-only commits (to be replayed on top of ${upstream}):"
        git -C "$repo" log --format='    %h %s' "${upstream}..HEAD" | strip_cc
        echo
    fi

    # This repo updates itself and then runs the scripts it just pulled —
    # run-manifest.sh below feeds the pulled manifest to sudo apt. That makes an
    # unattended merge equivalent to remote root execution, so show what is
    # coming, say WHO signed it, and require an explicit yes.

    # `git verify-commit` success only means "a good signature from SOME key in
    # the local keyring", which says nothing about whether the owner signed it.
    # Compare each commit's primary-key fingerprint (%GP) against the key this
    # repo is configured to sign with (resolved, never hardcoded).
    local owner_key owner_fpr=""
    owner_key="$(git -C "$repo" config user.signingkey 2>/dev/null || true)"
    if [[ -n "$owner_key" ]] && command -v gpg >/dev/null 2>&1; then
        owner_fpr="$(gpg --with-colons --list-keys "$owner_key" 2>/dev/null \
            | awk -F: '/^fpr:/ { print $10; exit }' || true)"
    fi
    if [[ -z "$owner_key" ]]; then
        warning "No user.signingkey configured for ~/.${name} — reporting signer key IDs only."
    elif [[ -z "$owner_fpr" ]]; then
        warning "Could not resolve signing key '${owner_key}' to a fingerprint — reporting signer key IDs only."
    fi

    highlight "Incoming commits:"
    local owner_signed=0 other_signed=0 unknown_key=0 unverified=0
    local h st gp gf gk an subj label
    # Unit-separator field delimiter: IFS=tab would collapse the empty %GP/%GF/%GK
    # fields of an unsigned commit and shift every later column. The signature
    # fields come from git/gpg; author and subject (the only free text) come last,
    # so a stray separator inside them can only spill into the subject.
    while IFS=$'\x1f' read -r h st gp gf gk an subj; do
        [[ -z "$h" ]] && continue
        an="$(printf '%s' "$an" | strip_cc)"
        subj="$(printf '%s' "$subj" | strip_cc)"
        gk="$(printf '%s' "$gk" | strip_cc)"
        case "$st" in
            G|U|X|Y)  # a signature exists and its crypto checks out (X/Y: key/sig expired)
                if [[ -n "$owner_fpr" && ( "$gp" == "$owner_fpr" || "$gf" == "$owner_fpr" ) ]]; then
                    label="signed by your key"
                    owner_signed=$((owner_signed + 1))
                else
                    if [[ -n "$owner_fpr" ]]; then label="signed by OTHER key ${gk:-?}"; else label="signed by key ${gk:-?}"; fi
                    other_signed=$((other_signed + 1))
                fi ;;
            N)  label="UNSIGNED"; unverified=$((unverified + 1)) ;;
            # E: signed, but the signer's public key isn't in the local keyring
            # (e.g. GitHub's key on squash/web merges) — not the same as unsigned.
            E)  label="signed by key ${gk:-?}, not in your keyring"; unknown_key=$((unknown_key + 1)) ;;
            *)  label="UNVERIFIABLE (${st}${gk:+, key ${gk}})"; unverified=$((unverified + 1)) ;;
        esac
        printf '    %s  [%s]  %s — %s\n' "$h" "$label" "$an" "$subj"
    done < <(git -C "$repo" log --format='%h%x1f%G?%x1f%GP%x1f%GF%x1f%GK%x1f%an%x1f%s' "HEAD..${upstream}" 2>/dev/null)

    echo
    highlight "Files changed:"
    # Three dots: only what the upstream changed since the branches parted. With two dots a
    # diverged branch would list its own local-only files as deletions.
    git -C "$repo" diff --stat "HEAD...${upstream}" 2>/dev/null \
        | strip_cc | sed 's/^/    /'
    echo

    # run-manifest.sh feeds the manifests (CLI and GUI) and the channel scripts to sudo apt (and vendor
    # installers), so changes to them get their full diff here, not just a stat line.
    local trust_paths=(install/macos.cli.manifest install/debian.cli.manifest install/macos.gui.manifest install/debian.gui.manifest install/channels/) trust_files
    trust_files="$(git -C "$repo" diff --name-status "HEAD...${upstream}" -- "${trust_paths[@]}" 2>/dev/null \
        | strip_cc || true)"
    if [[ -n "$trust_files" ]]; then
        warning "Incoming changes to the CLI manifest/channels — these run with sudo; review the diff:"
        printf '%s\n' "$trust_files" | sed 's/^/    /'
        echo
        git -C "$repo" diff --no-ext-diff "HEAD...${upstream}" -- "${trust_paths[@]}" 2>/dev/null \
            | strip_cc | sed 's/^/    /'
        echo
    fi

    # Report only — never reject: GitHub web merges are signed by GitHub's
    # web-flow key, which is a good signature from a key that isn't yours.
    info "Signatures: ${owner_signed} by your key, ${other_signed} by another key, ${unknown_key} by a key not in your keyring, ${unverified} unsigned/unverifiable."
    if (( other_signed > 0 )); then
        warning "Commits signed by another key are expected for GitHub web merges (web-flow); check the key IDs above otherwise."
    fi
    if (( unknown_key > 0 )); then
        warning "${unknown_key} commit(s) signed by a key you don't have. GitHub web merges use key B5690EEEBB952194;"
        warning "import it once to verify them: curl -fsSL https://github.com/web-flow.gpg | gpg --import"
    fi
    if (( unverified > 0 )); then
        warning "${unverified} incoming commit(s) are unsigned or cannot be verified — suspicious unless you expect them."
    fi

    # Fail closed: no tty means nobody can answer, so do not apply.
    if [[ "${DOTFILES_UPDATE_ASSUME_YES:-0}" == "1" ]]; then
        info "DOTFILES_UPDATE_ASSUME_YES=1 — applying without prompting."
    elif [[ ! -t 0 ]]; then
        warning "Not an interactive shell — skipping ${name} update."
        warning "Re-run interactively, or set DOTFILES_UPDATE_ASSUME_YES=1 to accept unreviewed updates."
        return 0
    elif ! confirm "$confirm_msg"; then
        warning "Declined — skipping ${name} update."
        return 0
    fi

    if (( diverged )); then
        # Rebase first, so the local-only commits stay on top of the latest upstream. A backup
        # branch is made beforehand (the tree is clean here — uncommitted changes were refused
        # earlier), and any failure aborts the rebase, leaving the repo exactly as it was.
        local backup tip conflicts reason
        backup="backup/${branch}-$(date +%Y%m%d%H%M%S)"
        tip="$(git -C "$repo" rev-parse HEAD)"
        if ! git -C "$repo" branch "$backup" "$tip" 2>/dev/null; then
            warning "Could not create backup branch ${backup} — skipping ${name} update."
            return 0
        fi
        if git -C "$repo" rebase --quiet "$upstream" >/dev/null 2>&1; then
            success "~/.${name} updated ('${branch}' rebased onto ${upstream}; previous state on ${backup})."
            return 0
        fi
        conflicts="$(git -C "$repo" diff --name-only --diff-filter=U 2>/dev/null | strip_cc | tr '\n' ' ')"
        git -C "$repo" rebase --abort 2>/dev/null || true
        reason="conflicts or a signing failure"
        if [[ -n "$conflicts" ]]; then reason="conflicts in ${conflicts% }"; fi
        warning "Rebase onto ${upstream} failed (${reason}) — aborted, '${branch}' is unchanged."
        # Unattended runs never discard commits; an interactive one may, after an explicit yes.
        if [[ "${DOTFILES_UPDATE_ASSUME_YES:-0}" != "1" && -t 0 ]] \
            && confirm "Discard your ${ahead} local-only commit(s) and take ${upstream} instead? (they stay on ${backup})"; then
            if git -C "$repo" reset --hard --quiet "$upstream"; then
                success "~/.${name} updated ('${branch}' reset to ${upstream}; your commits are on ${backup})."
            else
                warning "Could not reset '${branch}' to ${upstream} (your commits are on ${backup})."
            fi
            return 0
        fi
        # Nothing changed: drop the redundant backup (it still points at the untouched tip).
        if [[ "$(git -C "$repo" rev-parse HEAD)" == "$tip" ]]; then
            git -C "$repo" branch -D "$backup" >/dev/null 2>&1 || true
        fi
        warning "Skipping ${name} update — resolve it yourself, e.g. git -C ~/.${name} rebase ${upstream}"
        return 0
    fi

    if ! git -C "$repo" merge --ff-only --quiet "$upstream" 2>/dev/null; then
        warning "~/.${name} '${branch}' can't fast-forward to ${upstream} — skipping ${name} update."
        return 0
    fi
    success "~/.${name} updated. (${branch})"
}

# update_devkit — updates ~/.devkit through its own npx installer, which fast-forwards the checkout to the latest
# release tag and relinks (README: Install with npx). Same gate as update_repo, since the new scripts run right after:
# `check` reports whether a release is waiting, and the upgrade is applied only after a confirm, which declines
# without a tty (DOTFILES_UPDATE_ASSUME_YES=1 overrides). Every outcome returns 0, like update_repo: a failed check
# or upgrade only warns. The installer reads DEVKIT_REPO_DIR / DEVKIT_BIN_DIR, so export them if you changed them.
update_devkit() {
    local spec='github:YQuaresma/devkit#semver:*' rc=0
    header "Updating devkit repo..."
    if ! command -v npx &>/dev/null; then
        warning "npx not found (Node 18 or later) — skipping devkit update."
        return 0
    fi

    npx --yes "$spec" check || rc=$?
    case "$rc" in
        0) return 0 ;;
        1) ;;
        *) warning "Could not check for a devkit release — skipping devkit update."; return 0 ;;
    esac

    # Fail closed: no tty means nobody can answer, so do not apply.
    if [[ "${DOTFILES_UPDATE_ASSUME_YES:-0}" == "1" ]]; then
        info "DOTFILES_UPDATE_ASSUME_YES=1 — applying without prompting."
    elif [[ ! -t 0 ]]; then
        warning "Not an interactive shell — skipping devkit update."
        warning "Re-run interactively, or set DOTFILES_UPDATE_ASSUME_YES=1 to accept unreviewed updates."
        return 0
    elif ! confirm "Upgrade ~/.devkit to the new release?"; then
        warning "Declined — skipping devkit update."
        return 0
    fi

    if npx --yes "$spec" upgrade; then
        success "~/.devkit updated."
    else
        warning "The devkit upgrade failed — skipping devkit update."
    fi
}

# update_repos — devkit first (it holds the manifest and this script), then dotfiles. update_repo skips a repo
# that is missing, so a machine without dotfiles still updates.
update_repos() {
    update_devkit
    echo
    update_repo dotfiles
}

# ---------------------------------
# Update System Packages
# ---------------------------------
# macOS: Homebrew (fatal on failure). Debian: apt (fatal on failure), then
# firmware (warn-only).
update_system_packages() {
    if [[ "$OS" == "macos" ]]; then
        if ! update_brew; then
            error_abort "Problem updating Homebrew."
        fi
        echo

    elif [[ "$OS" == "debian" ]]; then
        if ! update_debian; then
            error_abort "Problem updating Debian."
        fi
        echo
        if ! update_firmware; then
            warning "Firmware update failed."
        fi
        echo

    else
        error_abort "Unsupported OS: ${OS}"
    fi
}

# ---------------------------------
# Update CLI Tier
# ---------------------------------
# Upgrades every installed row of the OS manifest (install/macos.cli.manifest / debian.cli.manifest) (brew formulae/casks,
# apt packages, npm globals, per-tool installers, git clones). run-manifest.sh owns both
# the first install and the upgrade; it runs every row and exits 1 if any failed.
update_cli() {
    "$HOME/.devkit/install/run-manifest.sh" --upgrade || { error "CLI tier upgrade failed."; return 1; }
}

# ---------------------------------
# Upgrade System Packages (Debian)
# ---------------------------------
# Debian only: apt full-upgrade right after the index refresh, before the CLI and GUI tiers so their apt rows find
# the dependencies already current (fatal on failure). macOS has no
# equivalent stage — its upgrades run inside the CLI tier's brew channel.
upgrade_system_packages() {
    [[ "$OS" == "debian" ]] || return 0
    if ! upgrade_debian; then
        error_abort "Problem upgrading Debian."
    fi
    echo
}

# ---------------------------------
# Clean Up System Packages (Debian)
# ---------------------------------
# Debian only: apt autoremove and clean once every upgrade is done, so what the CLI and GUI tiers
# orphaned goes too. A failure only warns: the updates already happened.
cleanup_system_packages() {
    [[ "$OS" == "debian" ]] || return 0
    cleanup_debian || { warning "Problem cleaning up Debian packages."; return 1; }
    echo
}

# ---------------------------------
# GUI apps
# ---------------------------------
# Upgrades only the GUI apps that are already installed (never installs), on both OSes: the rows of
# macos.gui.manifest (Homebrew casks) / debian.gui.manifest (vendor apt repos, a .deb, tarballs, installers).
update_gui() {
    "$HOME/.devkit/install/run-manifest.sh" --gui --upgrade || { error "GUI apps upgrade failed."; return 1; }
}

# ---------------------------------
# Zed associations in place
# ---------------------------------
# zed_handlers prints "<type> <handler>" per type Zed is set up for, one per line, nothing when the tool to ask is
# missing (read-only). macOS asks NSWorkspace for each UTI in one Swift run; Debian asks xdg-mime for each MIME type.
zed_handlers() {
    if [[ "$OS" == "macos" ]]; then
        command -v swift >/dev/null 2>&1 || return 0
        swift - public.json public.xml public.yaml com.apple.log net.daringfireball.markdown public.plain-text <<'SWIFT' || true
        import AppKit
        import UniformTypeIdentifiers
        for id in CommandLine.arguments.dropFirst(1) {
            var handler = "(none)"
            if let type = UTType(id), let url = NSWorkspace.shared.urlForApplication(toOpen: type),
               let bundle = Bundle(url: url)?.bundleIdentifier { handler = bundle }
            print("\(id) \(handler)")
        }
SWIFT
    else
        command -v xdg-mime >/dev/null 2>&1 || return 0
        local mime handler
        for mime in application/json application/xml text/xml application/yaml application/x-yaml text/yaml text/x-yaml text/x-log text/markdown text/plain; do
            handler="$(xdg-mime query default "$mime" 2>/dev/null || true)"
            printf '%s %s\n' "$mime" "${handler:-(none)}"
        done
    fi
}

# show_zed_defaults [BEFORE] — the handler of each type, under the section header set_zed_defaults printed (informational:
# nothing here fails the run). BEFORE is the zed_handlers output from before the types were set; a type whose handler
# changed since is a new association and prints as success tagged "(new)", every other row as info.
show_zed_defaults() {
    local before="${1:-}" now type handler prior is_new
    now="$(zed_handlers)"
    [[ -n "$now" ]] || { info "Cannot read the current associations (swift / xdg-mime not available)."; echo; return 0; }
    while read -r type handler; do
        is_new=0
        if [[ -n "$before" ]]; then
            prior="$(awk -v t="$type" '$1 == t { print $2 }' <<<"$before")"
            [[ "$prior" == "$handler" ]] || is_new=1
        fi
        if (( is_new )); then success "${type} -> ${handler} (new)"; else info "${type} -> ${handler}"; fi
    done <<<"$now"
    echo
}

# ---------------------------------
# Zed as default editor
# ---------------------------------
# Makes Zed the default app for JSON, XML, YAML, log, Markdown and plain-text files. Every run reads the current handlers and sets
# only the types not already on Zed, so a type added to the lists takes effect on the next run, and a run with nothing
# to change touches nothing. A type pointed at another app since is pointed at Zed again. Skipped while Zed is not
# installed (it is a GUI row; install it with run-manifest.sh --gui --install --only zed). macOS goes through
# NSWorkspace (Swift), because the third-party CLI for this silently ignores public.json and public.plain-text on current macOS. Debian uses
# xdg-mime with the desktop file zed.dev's installer leaves.
set_zed_defaults() {
    local before="" type
    local -a pending=()
    header "Zed File Associations"

    if [[ "$OS" == "macos" ]]; then
        [[ -d "${ZED_APP:-/Applications/Zed.app}" ]] || { info "Zed not installed — skipping default-editor setup."; return 0; }
        command -v swift >/dev/null 2>&1 || { warning "swift not found (xcode-select --install) — skipping Zed default-editor setup."; return 1; }
        before="$(zed_handlers)"
        [[ -n "$before" ]] || { warning "Cannot read the current associations — skipping Zed default-editor setup."; return 1; }
        while read -r type; do [[ -n "$type" ]] && pending+=("$type"); done < <(awk '$2 != "dev.zed.Zed" { print $1 }' <<<"$before")
        if (( ${#pending[@]} )); then
            swift - dev.zed.Zed "${pending[@]}" <<'SWIFT' || { warning "Could not set Zed as default editor."; return 1; }
        import AppKit
        import UniformTypeIdentifiers
        let a = CommandLine.arguments
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: a[1]) else {
            FileHandle.standardError.write(Data("app not found: \(a[1])\n".utf8)); exit(3)
        }
        var failed = false
        for id in a.dropFirst(2) {
            guard let type = UTType(id) else { failed = true; continue }
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.setDefaultApplication(at: url, toOpen: type) { e in
                if let e = e { FileHandle.standardError.write(Data("\(id): \(e.localizedDescription)\n".utf8)); failed = true }
                sem.signal()
            }
            sem.wait()
        }
        exit(failed ? 1 : 0)
SWIFT
        fi
    else
        local desktop="dev.zed.Zed.desktop"
        [[ -f "$HOME/.local/share/applications/$desktop" || -f "/usr/share/applications/$desktop" ]] \
            || { info "Zed not installed — skipping default-editor setup."; return 0; }
        command -v xdg-mime >/dev/null 2>&1 || { warning "xdg-mime not found (xdg-utils) — skipping Zed default-editor setup."; return 1; }
        before="$(zed_handlers)"
        while read -r type; do [[ -n "$type" ]] && pending+=("$type"); done < <(awk -v z="$desktop" '$2 != z { print $1 }' <<<"$before")
        for type in ${pending[@]+"${pending[@]}"}; do
            xdg-mime default "$desktop" "$type" || { warning "Could not set Zed as the handler of ${type}."; return 1; }
        done
    fi

    show_zed_defaults "$before"
}

# ---------------------------------
# Check Reboot Required
# ---------------------------------
check_reboot_required() {
    if [[ "$OS" == "debian" ]] && [ -f /var/run/reboot-required ]; then
        highlight "Reboot required to complete updates."
        echo
    fi
}

# ---------------------------------
# Main
# ---------------------------------
main() {
    local had_warnings=0

    update_repos
    echo
    update_system_packages
    upgrade_system_packages
    update_cli || had_warnings=1
    update_gui || had_warnings=1
    set_zed_defaults || had_warnings=1
    cleanup_system_packages || had_warnings=1
    echo

    check_reboot_required

    header "System Update has completed. (sys-update.sh)"
    if [[ "$had_warnings" -eq 0 ]]; then
        success "All selected updates completed!"
    else
        warning "Updates completed with warnings — see above."
    fi
    echo
}

# update_repos may fast-forward or rebase, rewriting this very file while it
# runs; `exit` on the same line stops bash from reading further lines of the new file.
main "$@"; exit $?
