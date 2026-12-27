#!/usr/bin/env bash
# System cleanup — stale temp files, logs, caches, package-manager leftovers, old runtimes and
# JetBrains/VS Code versions, and orphaned app data (macOS). Dry-run by default: nothing is removed
# without --apply, each removal asks first (--yes skips the prompts), and removed folders go to the
# Trash, not rm (except the final trash stage, which empties it). Every stage is a function; main() at the bottom calls them in order.
#
# Usage: sys-cleanup.sh [--apply] [--yes] [--days N] [--only stage[,stage]]
# Stages: tmp aitmp brew caches logs mobilesync docker nix asdf jetbrains vscode xcode claude notion leftovers trash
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

APPLY=0
ASSUME_YES=0
DAYS=7
ONLY=""
LIB="$HOME/Library"
APP_SUPPORT="$LIB/Application Support"

# want STAGE — true when --only is unset or names STAGE.
want() { [[ -z "$ONLY" || ",$ONLY," == *",$1,"* ]]; }

# size PATH — human-readable disk usage, "?" when unreadable.
size() { du -sh "$1" 2>/dev/null | cut -f1 || true; }

# ask "question" — 0 when the destructive action should run. Dry-run only announces it;
# --apply prompts (or auto-yes with --yes), and a missing tty declines.
ask() {
    if [[ "$APPLY" -eq 0 ]]; then
        info "(dry-run) would: $1"
        return 1
    fi
    [[ "$ASSUME_YES" -eq 1 ]] && return 0
    confirm "$1"
}

# trash_paths PATH... — move to ~/.Trash (never rm), so every deletion is reversible. A name
# already in the Trash gets a timestamp suffix.
trash_paths() {
    local p dest
    for p in "$@"; do
        dest="$HOME/.Trash/$(basename "$p")"
        [[ ! -e "$dest" ]] || dest="${dest}.$(date +%s)"
        mv -- "$p" "$dest" || return 1
    done
}

# app_running NAME — true when NAME.app is running, so its caches are not pulled out from under it.
app_running() { pgrep -f "/$1.app/Contents/" >/dev/null 2>&1; }

# trash_with_confirm PATH... — list each path with its size, then move them to the Trash after confirmation.
trash_with_confirm() {
    local p
    if [[ $# -eq 0 ]]; then
        info "Nothing found"
        return 0
    fi
    for p in "$@"; do
        tick "$(printf '%8s  %s' "$(size "$p")" "$p")"
    done
    if ask "Move the $# path(s) above to the Trash?"; then
        trash_paths "$@"
        success "Moved $# path(s) to the Trash."
    fi
}

# ---------------------------------
# Old files in /tmp
# ---------------------------------
# /tmp only: $TMPDIR (/var/folders/...) holds live system-daemon state and is left alone.
cleanup_tmp() {
    header "Cleaning /tmp (older than ${DAYS} days) ..."
    local -a found=()
    local f
    while IFS= read -r -d '' f; do
        found+=("$f")
    done < <(find /tmp -mindepth 1 -maxdepth 1 -mtime "+${DAYS}" -user "$(id -un)" -print0 2>/dev/null)
    trash_with_confirm ${found[@]+"${found[@]}"}
}

# ---------------------------------
# AI temporary folder
# ---------------------------------
# ~/Developer/AI/_tmp is where AI agents put temporary files and git worktrees. An entry is old when nothing in
# it (node_modules and .git aside) changed for DAYS days. Files go to the Trash. A worktree is removed with
# `git worktree remove` instead, because a moved one stays registered in its repo; without --force that command
# refuses a worktree with uncommitted changes, which is then kept.
cleanup_aitmp() {
    header "Cleaning ~/Developer/AI/_tmp (untouched for ${DAYS} days) ..."
    local root="$HOME/Developer/AI/_tmp" e common
    local -a files=() trees=()
    if [[ ! -d "$root" ]]; then
        info "$root does not exist; skipped."
        return 0
    fi
    while IFS= read -r -d '' e; do
        [[ -z "$(find "$e" \( -name node_modules -o -name .git \) -prune -o -mtime "-${DAYS}" -print 2>/dev/null | head -1)" ]] || continue
        if [[ -f "$e/.git" ]]; then trees+=("$e"); else files+=("$e"); fi
    done < <(find "$root" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)

    trash_with_confirm ${files[@]+"${files[@]}"}
    [[ ${#trees[@]} -gt 0 ]] || return 0
    for e in "${trees[@]}"; do
        tick "$(printf '%8s  %s (git worktree)' "$(size "$e")" "$e")"
    done
    if ask "Remove the ${#trees[@]} worktree(s) above with git worktree remove? (one with uncommitted changes is kept)"; then
        for e in "${trees[@]}"; do
            common="$(git -C "$e" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
            if [[ -n "$common" ]] && git --git-dir="$common" worktree remove "$e" 2>/dev/null; then
                success "Removed worktree $e"
            else
                warning "Kept $e (uncommitted changes, or git could not remove it)"
            fi
        done
    fi
}

# ---------------------------------
# Homebrew
# ---------------------------------
cleanup_brew() {
    header "Cleaning Homebrew ..."
    if ! command -v brew >/dev/null 2>&1; then
        info "Homebrew not installed; skipped."
        return 0
    fi
    brew cleanup --prune=all -n 2>/dev/null | tail -3 || true
    if ask "Run brew cleanup --prune=all and brew autoremove?"; then
        brew cleanup --prune=all || return 1
        brew autoremove || return 1
        success "Homebrew cleaned up."
    fi
}

# ---------------------------------
# Caches
# ---------------------------------
# Lists big ~/Library/Caches entries for manual review (apps rebuild them) and purges the
# package-manager caches.
cleanup_caches() {
    header "Cleaning caches ..."
    info "Largest ~/Library/Caches entries (over 100MB), review manually:"
    du -sk "$LIB"/Caches/* 2>/dev/null | sort -rn \
        | awk '$1 > 102400 { printf "%6.0fM  %s\n", $1 / 1024, $2 }' \
        | while IFS= read -r row; do tick "$row"; done || true

    if command -v npm >/dev/null 2>&1 && ask "Run npm cache clean --force?"; then
        npm cache clean --force || return 1
    fi
    if command -v bun >/dev/null 2>&1 && ask "Run bun pm cache rm?"; then
        bun pm cache rm || return 1
    fi
    if command -v pip3 >/dev/null 2>&1 && ask "Run pip3 cache purge?"; then
        pip3 cache purge || return 1
    fi

    local -a dirs=()
    local d
    for d in "$HOME/.cache/github-copilot" "$HOME/.cache/pkg" "$HOME/.cache/uv" "$LIB/Caches/pnpm"; do
        [[ -d "$d" ]] && dirs+=("$d")
    done
    trash_with_confirm ${dirs[@]+"${dirs[@]}"}
}

# ---------------------------------
# Logs
# ---------------------------------
cleanup_logs() {
    header "Cleaning ~/Library/Logs (older than ${DAYS} days) ..."
    local -a found=()
    local f
    while IFS= read -r -d '' f; do
        found+=("$f")
    done < <(find "$LIB/Logs" -type f -mtime "+${DAYS}" -print0 2>/dev/null)
    if [[ ${#found[@]} -eq 0 ]]; then
        info "Nothing found"
        return 0
    fi
    tick "${#found[@]} log file(s)"
    if ask "Delete these ${#found[@]} log files?"; then
        rm -f -- "${found[@]}"
        success "Deleted ${#found[@]} log files."
    fi
}

# ---------------------------------
# iOS device backups
# ---------------------------------
# Report only: delete through Finder (device > Manage Backups).
report_mobilesync() {
    header "Checking iOS device backups ..."
    local backups="$APP_SUPPORT/MobileSync/Backup" d any=0
    if [[ -d "$backups" ]]; then
        for d in "$backups"/*/; do
            [[ -d "$d" ]] || continue
            any=1
            tick "$(printf '%8s  %s (modified %s)' "$(size "$d")" "$d" "$(stat -f %Sm -t %F "$d")")"
        done
    fi
    if [[ "$any" -eq 0 ]]; then
        tick "none"
    else
        info "Not auto-removed; delete via Finder."
    fi
}

# ---------------------------------
# Docker
# ---------------------------------
cleanup_docker() {
    header "Cleaning Docker ..."
    if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
        info "Docker not running; skipped (Docker Desktop data: $(size "$LIB/Containers/com.docker.docker"))."
        return 0
    fi
    docker system df
    if ask "Run docker system prune (stopped containers, dangling images, unused networks, build cache)?"; then
        docker system prune -f || return 1
        success "Docker pruned."
    fi
    local installer="$APP_SUPPORT/com.docker.install"
    if [[ -d "$installer" ]]; then
        tick "$(printf '%8s  %s (leftover installer?)' "$(size "$installer")" "$installer")"
        if ask "Move $installer to the Trash?"; then
            trash_paths "$installer"
            success "Moved $installer to the Trash."
        fi
    fi
}

# ---------------------------------
# Nix
# ---------------------------------
cleanup_nix() {
    header "Cleaning Nix ..."
    if ! command -v nix-collect-garbage >/dev/null 2>&1; then
        info "Nix not installed; skipped."
        return 0
    fi
    if ask "Run nix-collect-garbage -d?"; then
        nix-collect-garbage -d || return 1
        success "Nix garbage collected."
    fi
}

# ---------------------------------
# asdf old runtimes
# ---------------------------------
# Keeps, per tool, the version marked current (*) and the newest installed one; lists the rest.
# A project's .tool-versions may still pin an older one, which `asdf install` brings back.
cleanup_asdf() {
    header "Checking old asdf runtimes ..."
    if ! command -v asdf >/dev/null 2>&1; then
        info "asdf not installed; skipped."
        return 0
    fi
    local -a stale=()
    local tool line ver newest
    while IFS= read -r tool; do
        [[ -n "$tool" ]] || continue
        newest="$(asdf list "$tool" 2>/dev/null | tr -d ' *' | grep -E '^[0-9]' | sort -V | tail -1 || true)"
        while IFS= read -r line; do
            [[ "$line" =~ ^[[:space:]]*\*?[[:space:]]*[0-9] ]] || continue
            [[ "$line" != *"*"* ]] || continue
            ver="${line//[ *]/}"
            [[ "$ver" != "$newest" ]] || continue
            stale+=("$tool $ver")
        done < <(asdf list "$tool" 2>/dev/null || true)
    done < <(asdf plugin list 2>/dev/null || true)
    if [[ ${#stale[@]} -eq 0 ]]; then
        info "Nothing found"
        return 0
    fi
    local entry
    for entry in "${stale[@]}"; do
        tick "$(printf '%8s  %s' "$(size "$HOME/.asdf/installs/${entry%% *}/${entry#* }")" "$entry")"
    done
    if ask "Uninstall these ${#stale[@]} old runtime version(s) with asdf?"; then
        for entry in "${stale[@]}"; do
            asdf uninstall "${entry%% *}" "${entry#* }" || return 1
        done
        success "Uninstalled ${#stale[@]} runtime version(s)."
    fi
}

# ---------------------------------
# JetBrains old versions
# ---------------------------------
# Keeps the newest version of each product (e.g. WebStorm2026.3) and lists older per-version
# config/cache/log folders, plus old builds under Toolbox (apps/<product>/ch-*/<build>, newest kept).
cleanup_jetbrains() {
    header "Checking old JetBrains versions ..."
    local -a stale=() old=() versions=()
    local root d name prod ver newest ch v n

    for root in "$APP_SUPPORT/JetBrains" "$LIB/Caches/JetBrains" "$LIB/Logs/JetBrains"; do
        [[ -d "$root" ]] || continue
        for d in "$root"/*/; do
            name="$(basename "$d")"
            [[ "$name" =~ ^([A-Za-z]+)([0-9]{4}\.[0-9]+)$ ]] || continue
            prod="${BASH_REMATCH[1]}"
            ver="${BASH_REMATCH[2]}"
            newest="$( { ls "$APP_SUPPORT/JetBrains" "$LIB/Caches/JetBrains" "$LIB/Logs/JetBrains" 2>/dev/null || true; } \
                | grep -E "^${prod}[0-9]{4}\.[0-9]+$" | sed "s/^${prod}//" \
                | sort -t. -k1,1n -k2,2n | tail -1 || true)"
            [[ "$ver" == "$newest" ]] || stale+=("${d%/}")
        done
    done
    info "Old per-version config, cache and log folders (newest per product kept):"
    trash_with_confirm ${stale[@]+"${stale[@]}"}

    local toolbox="$APP_SUPPORT/JetBrains/Toolbox/apps"
    if [[ -d "$toolbox" ]]; then
        while IFS= read -r ch; do
            versions=()
            while IFS= read -r v; do
                versions+=("$v")
            done < <(find "$ch" -mindepth 1 -maxdepth 1 -name '[0-9]*' 2>/dev/null | sed 's|.*/||' | sort -V || true)
            n=${#versions[@]}
            if [[ "$n" -gt 1 ]]; then
                for v in "${versions[@]:0:n-1}"; do
                    old+=("$ch/$v")
                done
            fi
        done < <(find "$toolbox" -mindepth 2 -maxdepth 2 -type d -name 'ch-*')
        info "Old Toolbox builds (Toolbox may prune itself; check its settings first):"
        trash_with_confirm ${old[@]+"${old[@]}"}
    fi
}

# ---------------------------------
# VS Code old extension versions
# ---------------------------------
# VS Code keeps the previous version of an extension beside the new one; lists all but the newest of each.
cleanup_vscode() {
    header "Checking old VS Code extension versions ..."
    local ext="$HOME/.vscode/extensions" base d
    local -a stale=() versions=()
    local n i
    if [[ ! -d "$ext" ]]; then
        info "No VS Code extensions folder; skipped."
        return 0
    fi
    if app_running "Visual Studio Code"; then
        warning "VS Code is running; quit it first. Skipped."
        return 0
    fi
    while IFS= read -r base; do
        versions=()
        while IFS= read -r d; do
            versions+=("$d")
        done < <(ls -1d "$ext/$base"-[0-9]* 2>/dev/null | sort -V || true)
        n=${#versions[@]}
        for (( i = 0; i < n - 1; i++ )); do
            stale+=("${versions[i]}")
        done
    done < <(ls -1 "$ext" 2>/dev/null | sed -E 's/-[0-9]+\.[0-9]+\.[0-9]+.*$//' | sort -u || true)
    trash_with_confirm ${stale[@]+"${stale[@]}"}
}

# ---------------------------------
# Xcode
# ---------------------------------
cleanup_xcode() {
    header "Cleaning Xcode build data ..."
    local dev="$LIB/Developer" p
    local -a found=()
    for p in "$dev/Xcode/DerivedData" "$dev/Xcode/iOS DeviceSupport"; do
        [[ -d "$p" ]] && found+=("$p")
    done
    if [[ ${#found[@]} -eq 0 ]]; then
        info "Nothing found"
    else
        trash_with_confirm "${found[@]}"
    fi
    if xcrun --find simctl >/dev/null 2>&1 && ask "Run xcrun simctl delete unavailable?"; then
        xcrun simctl delete unavailable || return 1
        success "Unavailable simulators deleted."
    fi
}

# ---------------------------------
# Claude desktop caches
# ---------------------------------
# VM images and web caches the app re-downloads or rebuilds on next launch. Settings and sign-in stay.
cleanup_claude() {
    header "Cleaning Claude desktop caches ..."
    local base="$APP_SUPPORT/Claude" d
    local -a found=()
    if [[ ! -d "$base" ]]; then
        info "Claude desktop data not found; skipped."
        return 0
    fi
    if app_running "Claude"; then
        warning "Claude is running; quit it first. Skipped."
        return 0
    fi
    for d in vm_bundles Cache "Code Cache" GPUCache DawnGraphiteCache DawnWebGPUCache GraphiteDawnCache; do
        [[ -e "$base/$d" ]] && found+=("$base/$d")
    done
    trash_with_confirm ${found[@]+"${found[@]}"}
}

# ---------------------------------
# Notion
# ---------------------------------
# Report only: Partitions holds the web session and offline data, so it is not removed automatically.
report_notion() {
    header "Checking Notion data ..."
    local base="$APP_SUPPORT/Notion" d
    if [[ ! -d "$base" ]]; then
        info "Notion data not found; skipped."
        return 0
    fi
    for d in "$base"/*; do
        [[ -e "$d" ]] || continue
        printf '%s\t%s\n' "$(du -sk "$d" 2>/dev/null | cut -f1)" "$d"
    done | sort -rn | head -5 | while IFS=$'\t' read -r kb path; do
        tick "$(printf '%6.0fM  %s' "$((kb / 1024))" "$path")"
    done || true
    info "Not auto-removed; signing out of Notion clears Partitions."
}

# ---------------------------------
# Leftovers from uninstalled apps
# ---------------------------------
# Report only. A folder counts as owned by an installed app when its name contains the app's bundle ID
# (Containers, widget/agent extensions), starts with the app's code-signing team ID (Group Containers),
# or matches the app's display name (Application Support). Names of macOS-owned data are skipped.
# Still a heuristic, so review before deleting. Also lists LaunchAgents whose program is gone.
report_leftovers() {
    header "Checking leftovers from uninstalled apps ..."
    local names=" " ids=" " teams=" " app bid team dir d n a hit pl prog
    for app in /Applications/*.app "$HOME"/Applications/*.app; do
        [[ -d "$app" ]] || continue
        a="$(basename "$app" .app | tr 'A-Z' 'a-z')"
        names="$names${a// /} "
        bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)"
        [[ -z "$bid" ]] || ids="$ids$(printf '%s' "$bid" | tr 'A-Z' 'a-z') "
        team="$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p' || true)"
        [[ -z "$team" || "$team" == "not set" ]] || teams="$teams$(printf '%s' "$team" | tr 'A-Z' 'a-z') "
    done

    info "Folders with no matching installed app (review manually):"
    for dir in "$APP_SUPPORT" "$LIB/Containers" "$LIB/Group Containers"; do
        [[ -d "$dir" ]] || continue
        for d in "$dir"/*; do
            [[ -e "$d" ]] || continue
            n="$(basename "$d" | tr 'A-Z' 'a-z')"
            case "$n" in
                *apple*|*.plist) continue ;;
                caches|mobilesync|fileprovider|addressbook|crashreporter|clouddocs|knowledge|facetime|music|animoji) continue ;;
                callhistorydb|syncservices|sesstorage|differentialprivacy|networkserviceproxy|symbolsourcesymbols|refsrcsymbols) continue ;;
                "app store"|icloud|askpermission|diskimages|spotlight|symbols|controlcenter|intelligenceflow) continue ;;
                identityservicesd|familycircled|homeenergyd|locationaccessstored|stickersd|tipsd|icdd) continue ;;
                group.is.workflow.*|group.tvappservices.container|default.store|default.store-shm|default.store-wal) continue ;;
                dotnet|isolatedstorage|"microsoft devdiv"|csdevkit|zoxide|ngrok|sentry|segment) continue ;;
                t3code-v2|adobe|mozilla|vivaldi|contactsd|callhistorytransactions|appplaceholdersyncd) continue ;;
                com.logitech.*|azure-functions-core-tools) continue ;;
            esac
            hit=0
            for a in $ids; do
                if [[ "$n" == *"$a"* ]]; then hit=1; break; fi
            done
            if [[ "$hit" -eq 0 ]]; then
                for a in $teams; do
                    if [[ "$n" == "$a".* ]]; then hit=1; break; fi
                done
            fi
            if [[ "$hit" -eq 0 ]]; then
                for a in $names; do
                    if [[ "$n" == *"$a"* || "$a" == *"${n%%.*}"* ]]; then hit=1; break; fi
                done
            fi
            [[ "$hit" -eq 1 ]] || printf '%s\t%s\n' "$(du -sk "$d" 2>/dev/null | cut -f1)" "$d"
        done
    done | sort -rn | head -40 | while IFS=$'\t' read -r kb path; do
        tick "$(printf '%6.0fM  %s' "$((kb / 1024))" "$path")"
    done || true

    info "LaunchAgents whose program no longer exists:"
    hit=0
    for pl in "$LIB"/LaunchAgents/*.plist; do
        [[ -e "$pl" ]] || continue
        prog="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$pl" 2>/dev/null \
            || /usr/libexec/PlistBuddy -c 'Print :Program' "$pl" 2>/dev/null || true)"
        if [[ -n "$prog" && ! -e "$prog" ]]; then
            tick "$pl -> $prog"
            hit=1
        fi
    done
    [[ "$hit" -eq 1 ]] || tick "none"
}

# ---------------------------------
# Trash
# ---------------------------------
# The one permanent deletion in this script: every other stage moves things here, so it runs last.
cleanup_trash() {
    header "Emptying the Trash ..."
    local -a items=()
    local f
    while IFS= read -r -d '' f; do
        items+=("$f")
    done < <(find "$HOME/.Trash" -mindepth 1 -maxdepth 1 -print0 2>/dev/null)
    if [[ ${#items[@]} -eq 0 ]]; then
        info "Nothing found"
        return 0
    fi
    tick "$(printf '%8s  %s item(s) in %s' "$(size "$HOME/.Trash")" "${#items[@]}" "$HOME/.Trash")"
    if ask "Permanently delete everything in the Trash? This cannot be undone."; then
        rm -rf -- "${items[@]}" || return 1
        success "Trash emptied."
    fi
}

# ---------------------------------
# Main
# ---------------------------------
main() {
    local had_warnings=0 stage

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --apply) APPLY=1 ;;
            --yes)   ASSUME_YES=1 ;;
            --days)  DAYS="${2:?--days needs a number}"; shift ;;
            --only)  ONLY="${2:?--only needs a stage list}"; shift ;;
            -h|--help)
                usage_header "sys-cleanup.sh [--apply] [--yes] [--days N] [--only stage[,stage]]"
                info "Stages: tmp aitmp brew caches logs mobilesync docker nix asdf jetbrains vscode xcode claude notion leftovers trash"
                echo
                return 0
                ;;
            *) error_abort "Unknown option: $1" ;;
        esac
        shift
    done

    [[ "$OS" == "macos" ]] || error_abort "sys-cleanup.sh supports macOS only (detected: ${OS})."

    if [[ "$APPLY" -eq 0 ]]; then
        info "Dry-run: nothing will be deleted. Re-run with --apply to delete."
        echo
    fi

    for stage in tmp aitmp brew caches logs mobilesync docker nix asdf jetbrains vscode xcode claude notion leftovers trash; do
        want "$stage" || continue
        case "$stage" in
            mobilesync) report_mobilesync || had_warnings=1 ;;
            notion)     report_notion || had_warnings=1 ;;
            leftovers)  report_leftovers || had_warnings=1 ;;
            *)          "cleanup_${stage}" || had_warnings=1 ;;
        esac
        echo
    done
    header "System Cleanup has completed. (sys-cleanup.sh)"
    if [[ "$had_warnings" -eq 0 ]]; then
        success "All selected cleanups completed!"
    else
        warning "Cleanup completed with warnings — see above."
    fi
    echo
}

main "$@"; exit $?
