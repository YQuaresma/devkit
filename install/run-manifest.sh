#!/usr/bin/env bash
# Installs, upgrades, checks or removes the CLI tier: every row of the OS manifest (macos.cli.manifest / debian.cli.manifest), one
# channel per OS (macOS: Homebrew and friends; Debian: apt, npm and per-tool installers). With --gui it acts on the GUI
# apps instead: every row of macos.gui.manifest (Homebrew casks) / debian.gui.manifest (vendor apt repos, a downloaded
# .deb, tarballs and installers).
# Usage: run-manifest.sh <--install | --uninstall | --upgrade | --list | --check | --bump | -h> [--gui] [--only NAME]... [--dry-run]
#                        [--skip-pkg-manager] [--refresh-keys]
#   --install     install each row that is missing (rows marked bootstrap are only verified)
#   --uninstall   remove each row that is installed (bootstrap rows are never removed)
#   --upgrade     upgrade each row that is installed (bootstrap rows too)
#   --gui         act on the GUI apps of this OS instead of the CLI tools
#   --skip-pkg-manager  with --upgrade: skip the brew/apt rows (the dotfiles repo's sys-update.sh upgrades them already)
#   --refresh-keys  Debian, with --install: fetch, verify and rewrite every vendor apt key and repo file again, even
#                 for rows that are already installed (after a vendor rotated its signing key)
#   --list        print the row names for this OS, one per line, in install order
#   --check       print each row's installed version; exit 1 if any row is missing
#   --bump        look up the newest upstream version of every pinned row (both OSes' manifests of the tier), rewrite its
#                 pin in the manifest files of the checkout and print the diff; installs nothing (with --dry-run it
#                 only prints the diff). --install and --upgrade install exactly the pinned version.
#   --only NAME   limit the action to that row (repeatable)
#   --dry-run     report what the action would do, change nothing
#
# Manifest format and channel contract: see install/channels/README.md.
#
# Exit status: a failing row never stops the others, but the run ends with a list of the
# rows that failed and exit status 1.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "${SCRIPT_DIR}/../bin/functions.sh"
source "${SCRIPT_DIR}/library.sh"

# Overridable so the tests can run against fixture manifests and stub channels.
CLI_MANIFEST_DIR="${CLI_MANIFEST_DIR:-${SCRIPT_DIR}}"
CLI_LABEL="CLI tools"   # "GUI apps" with --gui
CLI_CHANNELS_DIR="${CLI_CHANNELS_DIR:-${SCRIPT_DIR}/channels}"
CLI_PM=""               # brew | apt, set by main
CLI_GUI=0               # 1 with --gui
export CLI_REFRESH_KEYS=0   # 1 with --refresh-keys: apt channels rewrite their vendor keys and repo files

CLI_ROWS=""   # "order|name|channel|spec" per row of this OS, in run order

# -----------------------------------------------------------------------------
# Helpers shared with the channel scripts (they run in a subshell of this script)
# -----------------------------------------------------------------------------

# spec_main SPEC — the first sub-field of a spec (everything before the first ";").
spec_main() { printf '%s\n' "${1%%;*}"; }

# spec_opt SPEC KEY — true if the option KEY (bare, or KEY=value) is in SPEC; prints the
# value for KEY=value.
spec_opt() {
    local spec="$1" key="$2" part
    local -a parts
    [[ "${spec}" == *";"* ]] || return 1
    IFS=';' read -r -a parts <<<"${spec#*;}"
    for part in ${parts[@]+"${parts[@]}"}; do
        if [[ "${part}" == "${key}" ]]; then return 0; fi
        if [[ "${part}" == "${key}="* ]]; then printf '%s\n' "${part#*=}"; return 0; fi
    done
    return 1
}

# spec_set SPEC KEY VALUE — SPEC with the option KEY=VALUE: replaced in place when SPEC has it, else appended.
spec_set() {
    local spec="$1" key="$2" value="$3" part out found=0
    local -a parts
    out="$(spec_main "${spec}")"
    if [[ "${spec}" == *";"* ]]; then
        IFS=';' read -r -a parts <<<"${spec#*;}"
        for part in ${parts[@]+"${parts[@]}"}; do
            if [[ "${part}" == "${key}="* ]]; then
                part="${key}=${value}"
                found=1
            fi
            out+=";${part}"
        done
    fi
    if [[ "${found}" -eq 0 ]]; then out+=";${key}=${value}"; fi
    printf '%s\n' "${out}"
}

# cli_run CMD... — run CMD, or with --dry-run only report it.
cli_run() {
    if [[ "${MANAGE_DRY_RUN}" -eq 1 ]]; then
        info "Would run: $*"
        return 0
    fi
    "$@"
}

# -----------------------------------------------------------------------------
# Manifest
# -----------------------------------------------------------------------------

# cli_fatal MESSAGE — report on stderr and exit. cli_rows runs inside $(...), where a message
# on stdout would be captured and never shown.
cli_fatal() { error "$*" >&2; exit 1; }

# cli_rank CHANNEL — the run group of a channel: 1 the OS package manager (brew, apt), 2 everything else (downloads,
# git clones, vendor scripts, the GUI tarball channels, login-shell, system), 3 runtimes (asdf, uv), 4 npm globals.
# They need their own binary (group 1 or 2) and npm needs asdf's node, so the groups also encode the dependencies.
# The dotfile symlinks are not a row: install/initialise.sh runs sys-symlinks.sh before the first run of this script.
cli_rank() {
    case "$1" in
        brew|apt) echo 1 ;;
        asdf|uv)  echo 3 ;;
        npm)      echo 4 ;;
        *)        echo 2 ;;
    esac
}

# cli_rows PM [gui] — print "rank|name|channel|spec" for package manager PM (brew|apt) from that OS's
# manifest (macos.cli.manifest / debian.cli.manifest; macos.gui.manifest / debian.gui.manifest with "gui"), sorted by
# rank, then channel, then name. Aborts on a malformed row.
cli_rows() {
    local pm="$1" kind="${2:-cli}" line seps name channel spec manifest
    kind=".${kind}"
    case "${pm}" in
        brew) manifest="${CLI_MANIFEST_DIR}/macos${kind}.manifest" ;;
        apt)  manifest="${CLI_MANIFEST_DIR}/debian${kind}.manifest" ;;
        *)    cli_fatal "Unsupported package manager: ${pm}" ;;
    esac
    [[ -r "${manifest}" ]] || cli_fatal "Manifest not found: ${manifest}"
    while IFS= read -r line || [[ -n "${line}" ]]; do
        case "${line}" in ""|"#"*) continue ;; esac
        seps="${line//[^|]/}"
        if [[ ${#seps} -ne 2 ]]; then
            cli_fatal "Manifest: expected 3 fields (name|channel|spec): $(printf '%q' "${line}")"
        fi
        IFS='|' read -r name channel spec <<<"${line}"
        [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || cli_fatal "Manifest: bad name $(printf '%q' "${name}")"
        printf '%s|%s|%s|%s\n' "$(cli_rank "${channel}")" "${name}" "${channel}" "${spec}"
    done <"${manifest}" | LC_ALL=C sort -t'|' -k1,1n -k3,3 -k2,2
}

# cli_row NAME — print the row for NAME.
cli_row() { awk -F'|' -v n="$1" '$2 == n { print; exit }' <<<"${CLI_ROWS}"; }

# -----------------------------------------------------------------------------
# Channels
# -----------------------------------------------------------------------------

# cli_dispatch ACTION NAME CHANNEL SPEC — call channel_<ACTION> NAME SPEC of the channel.
# The channel is sourced in a subshell, so nothing it defines leaks. `system` is built in. The refresh action
# is optional: a channel without channel_refresh has nothing to refresh.
cli_dispatch() {
    local action="$1" name="$2" channel="$3" spec="$4" hook
    if [[ "${channel}" == system ]]; then
        if [[ "${action}" == bump ]]; then printf '%s\n' "${spec}"; return 0; fi
        "system_${action}" "${name}" "${spec}"
        return
    fi
    [[ "${channel}" =~ ^[a-z][a-z-]*$ && -f "${CLI_CHANNELS_DIR}/${channel}.sh" ]] \
        || { error "No channel script for: ${channel}"; return 1; }
    (
        # shellcheck disable=SC1090
        source "${CLI_CHANNELS_DIR}/${channel}.sh"
        if [[ "${action}" == refresh ]] && ! declare -F channel_refresh >/dev/null; then exit 0; fi
        if [[ "${action}" == foreign ]] && ! declare -F channel_foreign >/dev/null; then exit 1; fi
        if [[ "${action}" == bump ]]; then
            # The pin hook of a channel is _<channel>_bump SPEC (dashes become underscores): it prints the spec with
            # its pins moved to the newest upstream release. The apt channel pins only deb= rows (_apt_deb_bump). A
            # channel without a hook pins nothing, so its spec is returned as it is.
            hook="_${channel//-/_}_bump"
            if ! declare -F "${hook}" >/dev/null; then
                if [[ "${channel}" == apt ]] && declare -F _apt_deb_bump >/dev/null && spec_opt "${spec}" deb >/dev/null; then
                    hook=_apt_deb_bump
                else
                    printf '%s\n' "${spec}"
                    exit 0
                fi
            fi
            "${hook}" "${spec}"
            exit
        fi
        "channel_${action}" "${name}" "${spec}"
    )
}

# cli_version NAME CHANNEL SPEC — the installed version, empty when the channel reports none.
cli_version() { cli_dispatch check "$1" "$2" "$3" 2>/dev/null || true; }

# Channels whose install/upgrade/uninstall can run silent for a long time and never prompt. vendor-script (it asks
# to confirm), login-shell and symlinks (chsh and sudo prompts) and brew (its cask installers ask for a password)
# keep their output live instead.
CLI_BUSY_CHANNELS=" apt app-tarball github-release download-zip git-clone npm asdf uv jetbrains-plugin "

# Channels whose --upgrade only says why it does nothing (the OS or the app updates the row itself), so no
# "version (latest)" line follows it.
CLI_SELF_UPDATING=" system jetbrains-plugin "

# cli_dispatch_busy ACTION NAME CHANNEL SPEC — cli_dispatch, but on a terminal a long step shows a growing run of
# dots (after a short pause, so quick rows stay clean) instead of looking frozen. The step's own output is held
# back: on success only its status lines (the log helpers' icons) are printed, on failure all of it.
cli_dispatch_busy() {
    local channel="$3" out pid rc=0 tick=0 dots=0
    if [[ ! -t 1 || "${MANAGE_DRY_RUN}" -eq 1 || "${CLI_BUSY_CHANNELS}" != *" ${channel} "* ]]; then
        cli_dispatch "$@"
        return
    fi
    # sudo asks for its password on the terminal: do it here, in the open, not behind the dots.
    if [[ "${channel}" == apt ]] && command -v sudo >/dev/null 2>&1; then
        sudo -n true 2>/dev/null || sudo -v || return 1
    fi
    out="$(mktemp)" || return 1
    cli_dispatch "$@" >"${out}" 2>&1 </dev/null &
    pid=$!
    # A background job ignores Ctrl-C in a script: stop it ourselves.
    trap 'kill "${pid}" 2>/dev/null' INT TERM
    while kill -0 "${pid}" 2>/dev/null; do
        sleep 0.1
        tick=$((tick + 1))
        # First dot after 1s, then one per second; start over after 30 so the line never wraps.
        if (( tick >= 10 && tick % 10 == 0 )); then
            if (( dots >= 30 )); then printf '\r\033[K'; dots=0; fi
            printf '.'
            dots=$((dots + 1))
        fi
    done
    wait "${pid}" || rc=$?
    trap - INT TERM
    if (( dots > 0 )); then printf '\r\033[K'; fi
    if (( rc == 0 )); then
        grep -F -e "${ICON_SUCCESS}" -e "${ICON_WARN}" -e "${ICON_ERROR}" -e "${ICON_INFO}" -e "${ICON_POINTER}" "${out}" || true
    else
        cat "${out}"
    fi
    rm -f "${out}"
    return "${rc}"
}

# cli_channel_header CHANNEL — print the "Channel: X" header when CHANNEL differs from the last one.
CLI_LAST_CHANNEL=""
cli_channel_header() {
    if [[ "$1" != "${CLI_LAST_CHANNEL}" ]]; then
        header "Channel: $1"
        CLI_LAST_CHANNEL="$1"
    fi
}

# system channel: the tool ships with the OS, nothing to install or remove.
system_installed() { command -v "$1" &>/dev/null; }
system_install()   { error "$1 is not on PATH and the system channel cannot install it."; return 1; }
# system_version NAME — the version NAME reports (first line of `NAME --version`, second word),
# empty when it reports none.
system_version() {
    local ver
    ver="$("$1" --version 2>/dev/null)" || ver=""
    ver="${ver%%$'\n'*}"       # first line, e.g. "curl 8.7.1 (x86_64-...)"
    ver="${ver#* }"
    printf '%s\n' "${ver%% *}"
}

# cli_say LEVEL NAME VERSION REASON — one per-row line as columns, "NAME  REASON  VERSION", the name padded to the
# longest selected row (CLI_W_NAME) and the reason to CLI_W_REASON, so the rows of a run line up like --check's table.
# The version goes last: it is free-form (a location or a build string can run to 80 characters) and not known
# before the row ran, so no column width could fit it.
# LEVEL is info, success, warning or error; VERSION and REASON may be empty.
CLI_W_NAME=0
CLI_W_REASON=17   # "Already installed"
cli_say() {
    local level="$1" name="$2" version="${3:-}" reason="${4:-}" msg
    if [[ -n "${reason}" && -n "${version}" ]]; then
        msg="$(printf '%-*s  %-*s  %s' "${CLI_W_NAME:-0}" "${name}" "${CLI_W_REASON}" "${reason}" "${version}")"
    elif [[ -n "${reason}" ]]; then
        msg="$(printf '%-*s  %s' "${CLI_W_NAME:-0}" "${name}" "${reason}")"
    elif [[ -n "${version}" ]]; then
        msg="$(printf '%-*s  %s' "${CLI_W_NAME:-0}" "${name}" "${version}")"
    else
        msg="${name}"
    fi
    "${level}" "${msg}"
}

# cli_split_location VERSION — split a channel_check line into CLI_VER and CLI_LOC: the last "(/path)" or "(~/path)"
# group becomes the location, anything after it stays with the version. A version line that names its own binary as
# "VERSION – /path" (Zed) is split the same way.
cli_split_location() {
    local re='^(.*[^[:space:]]) \(((/|~/)[^()]*)\)(.*)$' re_dash='^(.*[^[:space:]]) (–|-) ((/|~/)[^[:space:]]*)(.*)$'
    CLI_VER="$1"
    CLI_LOC=""
    if [[ "$1" =~ ${re} ]]; then
        CLI_LOC="${BASH_REMATCH[2]}"
        CLI_VER="${BASH_REMATCH[1]}${BASH_REMATCH[4]}"
    elif [[ "$1" =~ ${re_dash} ]]; then
        CLI_LOC="${BASH_REMATCH[3]}"
        CLI_VER="${BASH_REMATCH[1]}${BASH_REMATCH[5]}"
    fi
}

# cli_note NAME — print, and clear, the short note a channel left for NAME's summary row (the apt channel's
# "checksum verified"): a file in CLI_CACHE_DIR, because a channel runs in a subshell and cannot set a variable here.
cli_note() {
    local file="${CLI_CACHE_DIR:-}/note-$1"
    [[ -n "${CLI_CACHE_DIR:-}" && -f "${file}" ]] || return 0
    cat "${file}"
    rm -f "${file}"
}

# cli_not_installed NAME CHANNEL SPEC REASON — the row is not managed here. When the app is nevertheless on
# the machine (the channel's optional channel_foreign says so), say it was not adopted instead of REASON.
cli_not_installed() {
    if cli_dispatch foreign "$1" "$2" "$3" &>/dev/null; then
        cli_say warning "$1" "" "Installed but not adopted - run --install to adopt it"
    else
        cli_say warning "$1" "" "$4"
    fi
}
system_upgrade() {
    local ver
    ver="$(system_version "$1")"
    cli_say info "$1" "${ver}" "Comes with the OS, nothing to upgrade"
}
system_uninstall() { cli_say info "$1" "" "Comes with the OS, nothing to remove"; }
# The refresh action (--refresh-keys) has nothing to do for a tool that ships with the OS.
system_refresh() { :; }
system_foreign() { return 1; }
# channel_check prints the version, or "system" when the tool reports none.
system_check() {
    local ver
    command -v "$1" >/dev/null || return 1
    ver="$(system_version "$1")"
    printf '%s\n' "${ver:-system}"
}

# -----------------------------------------------------------------------------
# Actions
# -----------------------------------------------------------------------------

# CLI_SKIPPED — a channel returns it from install or uninstall after printing why it did nothing (not a failure,
# and no "Installed:"/"Removed:" line follows). See install/channels/README.md.
CLI_SKIPPED=10

# cli_manage install|uninstall|upgrade — run the action over the selected rows and end with
# a summary of the rows that failed (returns 1 then).
cli_manage() {
    local mode="$1" name row channel spec bootstrap installed failed=() noun dry=0 version before rc full note
    case "${mode}" in
        install)   header "Installing ${CLI_LABEL}..."; noun="installation" ;;
        uninstall) header "Removing ${CLI_LABEL}...";   noun="removal" ;;
        upgrade)   header "Upgrading ${CLI_LABEL}...";  noun="upgrade" ;;
    esac
    if [[ "${MANAGE_DRY_RUN}" -eq 1 ]]; then dry=1; fi

    # The names come in on fd 3, not stdin: brew, apt and the vendor scripts read stdin and
    # would swallow the rest of the list (the run stopped after the first row).
    while IFS= read -r name <&3; do
        if [[ "${#name}" -gt "${CLI_W_NAME}" ]]; then CLI_W_NAME="${#name}"; fi
    done 3< <(manage_selected)
    while IFS= read -r name <&3; do
        row="$(cli_row "${name}")"
        IFS='|' read -r _ _ channel spec <<<"${row}"
        if [[ "${mode}" == upgrade ]] && manage_flag_given --skip-pkg-manager && [[ "$(cli_rank "${channel}")" -eq 1 ]]; then
            continue
        fi
        cli_channel_header "${channel}"
        bootstrap=0
        if spec_opt "${spec}" bootstrap >/dev/null; then bootstrap=1; fi
        installed=0
        if cli_dispatch installed "${name}" "${channel}" "${spec}" &>/dev/null; then installed=1; fi

        # Bootstrap rows are only verified, except that --upgrade treats an installed one like any
        # other row (an OS-shipped `system` tool just reports its version).
        if [[ "${bootstrap}" -eq 1 ]] && ! [[ "${mode}" == upgrade && "${installed}" -eq 1 ]]; then
            case "${mode}" in
                uninstall) cli_say info "${name}" "" "Bootstrap tool, never removed" ;;
                *)
                    if [[ "${installed}" -eq 1 ]]; then
                        version="$(cli_version "${name}" "${channel}" "${spec}")"
                        cli_say warning "${name}" "${version}" "Already installed"
                    else
                        cli_say error "${name}" "" "Bootstrap tool missing - run install/initialise.sh"
                        failed+=("${name}")
                    fi ;;
            esac
            continue
        fi

        case "${mode}" in
            install)
                if [[ "${installed}" -eq 1 ]]; then
                    if manage_flag_given --refresh-keys && ! cli_dispatch refresh "${name}" "${channel}" "${spec}"; then
                        cli_say error "${name}" "" "Failed to refresh the apt key - continuing..."
                        failed+=("${name}")
                        continue
                    fi
                    version="$(cli_version "${name}" "${channel}" "${spec}")"
                    cli_say warning "${name}" "${version}" "Already installed"
                else
                    rc=0
                    cli_dispatch_busy install "${name}" "${channel}" "${spec}" || rc=$?
                    case "${rc}" in
                        0) if [[ "${dry}" -eq 0 ]]; then
                               version="$(cli_version "${name}" "${channel}" "${spec}")"
                               note="$(cli_note "${name}")"
                               if [[ -n "${note}" ]]; then version+=" (${note})"; fi
                               cli_say success "${name}" "${version}" "Installed"
                           fi ;;
                        "${CLI_SKIPPED}") ;;
                        *)
                            cli_say error "${name}" "" "Failed to install - continuing..."
                            failed+=("${name}") ;;
                    esac
                fi ;;
            uninstall)
                if [[ "${installed}" -eq 0 ]]; then
                    cli_not_installed "${name}" "${channel}" "${spec}" "Not installed"
                else
                    rc=0
                    cli_dispatch_busy uninstall "${name}" "${channel}" "${spec}" || rc=$?
                    case "${rc}" in
                        0) if [[ "${dry}" -eq 0 ]]; then cli_say success "${name}" "" "Removed"; fi ;;
                        "${CLI_SKIPPED}") ;;
                        *)
                            cli_say error "${name}" "" "Failed to remove - continuing..."
                            failed+=("${name}") ;;
                    esac
                fi ;;
            upgrade)
                if [[ "${installed}" -eq 0 ]]; then
                    cli_not_installed "${name}" "${channel}" "${spec}" "Not installed - skipping"
                else
                    before=""
                    if [[ "${dry}" -eq 0 && "${CLI_SELF_UPDATING}" != *" ${channel} "* ]]; then before="$(cli_version "${name}" "${channel}" "${spec}")"; fi
                    if cli_dispatch_busy upgrade "${name}" "${channel}" "${spec}"; then
                        note="$(cli_note "${name}")"
                        if [[ "${dry}" -eq 0 && "${CLI_SELF_UPDATING}" != *" ${channel} "* ]]; then
                            version="$(cli_version "${name}" "${channel}" "${spec}")"
                            if [[ -z "${version}" ]]; then
                                cli_say success "${name}" "" "Upgraded"
                            else
                                full="${version}"
                                cli_split_location "${version}"
                                version="${CLI_VER}"
                                cli_split_location "${before}"
                                if [[ -n "${before}" && "${before}" != "${full}" ]]; then
                                    version="${CLI_VER} -> ${version}"
                                    if [[ -n "${note}" ]]; then version+=" (${note})"; fi
                                elif [[ "${version}" == *"(latest"* ]]; then
                                    if [[ -n "${note}" ]]; then version+=" (${note})"; fi
                                elif [[ -n "${note}" ]]; then
                                    version+=" (latest, ${note})"
                                else
                                    version+=" (latest)"
                                fi
                                cli_say success "${name}" "${version}"
                            fi
                        fi
                    else
                        cli_note "${name}" >/dev/null
                        cli_say error "${name}" "" "Failed to upgrade - continuing..."
                        failed+=("${name}")
                    fi
                fi ;;
        esac
    done 3< <(manage_selected)

    # Packages the removed apps pulled in. Runs even after a failed row, like the removals before it.
    if [[ "${mode}" == uninstall && "${CLI_GUI}" -eq 1 && "${CLI_PM}" == apt ]]; then
        cli_run sudo apt-get autoremove -y || failed+=("apt-get-autoremove")
    fi

    if [[ ${#failed[@]} -gt 0 ]]; then
        error "${CLI_LABEL} ${noun} finished with failures: ${failed[*]}"
        return 1
    fi
    if [[ "${dry}" -eq 1 ]]; then
        success "Dry run: nothing was changed."
    else
        success "${CLI_LABEL} ${noun} complete."
        echo
        if [[ "${mode}" == install && "${CLI_GUI}" -eq 0 ]]; then cli_remind_symlinks; fi
    fi
}

# cli_remind_symlinks — after a CLI --install, say so when sys-symlinks.sh --check (every folder and file link it
# makes, not just ~/bin) finds a link missing or pointing elsewhere, and how to fix it. Silent when all are in place or
# the dotfiles clone has no such script.
cli_remind_symlinks() {
    local script missing n sample
    script="${HOME}/.dotfiles/symlinks/home/bin/sys-symlinks.sh"
    [[ -f "${script}" ]] || return 0
    if missing="$(bash "${script}" --check 2>/dev/null)"; then return 0; fi
    n="$(grep -c . <<<"${missing}" || true)"
    sample="$(grep . <<<"${missing}" | head -3 | paste -sd, - || true)"
    if [[ "${n}" -gt 0 ]]; then
        warning "${n} dotfile link(s) are missing or point elsewhere (${sample//,/, }$([[ "${n}" -gt 3 ]] && echo ', ...')). Link them with:"
    else
        warning "The dotfile links could not be checked. Link them with:"
    fi
    echo
    echo "  bash ~/.dotfiles/symlinks/home/bin/sys-symlinks.sh"
    echo
}

# cli_apt_location SPEC — where an apt row's package put its program: its top-level directory under /opt (Helium,
# Docker Desktop), else its only file in a bin directory. Empty when neither is unambiguous (a package with several
# programs has no single location, and the first one listed would be misleading).
cli_apt_location() {
    local pkg files bins
    pkg="$(spec_main "$1")"
    pkg="${pkg%% *}"
    command -v dpkg-query >/dev/null 2>&1 || return 0
    files="$(dpkg-query -L "${pkg}" 2>/dev/null)" || return 0
    if grep -m1 -E '^/opt/[^/]+$' <<<"${files}"; then return 0; fi
    bins="$(grep -E '^/(usr/(local/)?)?s?bin/[^/]+$' <<<"${files}")" || return 0
    if [[ "${bins}" != *$'\n'* ]]; then printf '%s\n' "${bins}"; fi
}

# cli_cask_location SPEC — the .app a Homebrew cask installed, found in /Applications or ~/Applications from the
# cask's "app" artifacts. Empty when the cask has no app (a command-line cask) or the app is not in either directory.
cli_cask_location() {
    local cask app dir json
    cask="$(spec_main "$1")"
    cask="${cask##* }"
    command -v gojq >/dev/null 2>&1 || return 0
    json="$(brew info --json=v2 --cask "${cask}" 2>/dev/null)" || return 0
    while IFS= read -r app; do
        for dir in /Applications "${HOME}/Applications"; do
            if [[ -d "${dir}/${app}" ]]; then printf '%s\n' "${dir}/${app}"; return 0; fi
        done
    done < <(gojq -r '.casks[0].artifacts[] | select(type == "object" and has("app")) | .app[] | strings' <<<"${json}" 2>/dev/null)
    # A font cask has no app: its location is the directory holding the font files.
    app="$(gojq -r '[.casks[0].artifacts[] | select(type == "object" and has("font")) | .target][0] // empty' <<<"${json}" 2>/dev/null)"
    if [[ -n "${app}" && -e "${app}" ]]; then printf '%s\n' "${app%/*}"; fi
}

# cli_check_location NAME VERSION CHANNEL SPEC — VERSION plus " (<location>)" unless it already names a path. The
# location is the install directory for asdf rows (`asdf where`, not the shim) and uv's interpreter for the python
# row; otherwise the path of the command on PATH (the row's locate= option, else its name), and for an apt row with
# no such command the package's files.
# The home directory is written as ~. Only for --check output: install/upgrade compare versions as plain text.
cli_check_location() {
    local bin="" version="$2" home_lit='~/' plugin cmd="$1"
    if [[ "${version}" != /* && "${version}" != *"(/"* && "${version}" != *" /"* ]]; then
        case "$3" in
            asdf)
                plugin="$(spec_main "$4")"
                bin="$(asdf where "${plugin}" 2>/dev/null)" || bin=""
                ;;
            uv) bin="$(uv python find 2>/dev/null)" || bin="" ;;
        esac
        if [[ "${bin}" != /* ]]; then
            spec_opt "$4" locate >/dev/null && cmd="$(spec_opt "$4" locate)"
            if [[ "${cmd}" =~ ^[A-Za-z0-9._+-]+$ ]]; then bin="$(command -v "${cmd}" 2>/dev/null)" || bin=""; fi
        fi
        if [[ "${bin}" != /* && "$3" == apt ]]; then bin="$(cli_apt_location "$4")"; fi
        if [[ "${bin}" != /* && "$3" == brew && "$4" == "--cask "* ]]; then bin="$(cli_cask_location "$4")"; fi
        if [[ "${bin}" == /* ]]; then version="${version} (${bin})"; fi
    fi
    printf '%s\n' "${version//"${HOME}/"/${home_lit}}"
}

# cli_check — print "name  version  location" as aligned columns for each selected row under its channel header (the
# widths are per channel, so one long row cannot stretch the others); returns 1 if any is missing. The rows are
# collected first because a column's width is only known once every row of the channel has been looked up.
cli_check() {
    local name row channel spec version loc i j k n w_name w_ver missing=()
    local names=() chans=() vers=() locs=() dots=-1
    if [[ -t 1 ]]; then dots=0; fi
    header "Checking ${CLI_LABEL}..."
    while IFS= read -r name <&3; do
        row="$(cli_row "${name}")"
        IFS='|' read -r _ _ channel spec <<<"${row}"
        version="$(cli_version "${name}" "${channel}" "${spec}")"
        loc=""
        if [[ -n "${version}" ]]; then
            version="$(cli_check_location "${name}" "${version}" "${channel}" "${spec}")"
            cli_split_location "${version}"
            version="${CLI_VER}"
            loc="${CLI_LOC}"
        fi
        names+=("${name}"); chans+=("${channel}"); vers+=("${version}"); locs+=("${loc}")
        if [[ "${dots}" -ge 0 ]]; then
            # one dot per looked-up row; start over after 30 so the line never wraps
            if [[ "${dots}" -ge 30 ]]; then printf '\r\033[K'; dots=0; fi
            printf '.'
            dots=$(( dots + 1 ))
        fi
    done 3< <(manage_selected)
    if [[ "${dots}" -ge 0 ]]; then printf '\r\033[K'; fi
    n=${#names[@]}
    i=0
    while [[ "${i}" -lt "${n}" ]]; do
        channel="${chans[${i}]}"
        cli_channel_header "${channel}"
        w_name=0; w_ver=0; j="${i}"
        while [[ "${j}" -lt "${n}" && "${chans[${j}]}" == "${channel}" ]]; do
            if [[ "${#names[${j}]}" -gt "${w_name}" ]]; then w_name="${#names[${j}]}"; fi
            if [[ -n "${locs[${j}]}" && "${#vers[${j}]}" -gt "${w_ver}" ]]; then w_ver="${#vers[${j}]}"; fi
            j=$(( j + 1 ))
        done
        for (( k = i; k < j; k++ )); do
            if [[ -z "${vers[${k}]}" ]]; then
                error "$(printf '%-*s  Missing' "${w_name}" "${names[${k}]}")"
                missing+=("${names[${k}]}")
            elif [[ -n "${locs[${k}]}" ]]; then
                success "$(printf '%-*s  %-*s  %s' "${w_name}" "${names[${k}]}" "${w_ver}" "${vers[${k}]}" "${locs[${k}]}")"
            else
                success "$(printf '%-*s  %s' "${w_name}" "${names[${k}]}" "${vers[${k}]}")"
            fi
        done
        i="${j}"
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        warning "Missing: ${missing[*]}"
        return 1
    fi
}

# cli_bump — for each selected row of the macOS and the Debian manifest of this tier (CLI, or GUI with --gui), ask its
# channel for the spec with the newest upstream pins (cli_dispatch bump), rewrite the row in the manifest file of the
# checkout (the real path behind a ~/.devkit/install link) and print the diff. Nothing is installed. A row whose lookup
# fails keeps its old pin and is listed at the end (returns 1). With --dry-run the files stay as they are.
cli_bump() {
    local kind=cli os dir file tmp line name channel spec new sel keep failed=() changed=0
    if [[ "${CLI_GUI}" -eq 1 ]]; then kind=gui; fi
    dir="$(cd "${CLI_MANIFEST_DIR}" && pwd -P)" || cli_fatal "Manifest directory not found: ${CLI_MANIFEST_DIR}"
    header "Bumping the pins of the ${CLI_LABEL}..."
    for os in macos debian; do
        file="${dir}/${os}.${kind}.manifest"
        [[ -r "${file}" ]] || continue
        tmp="$(mktemp)" || return 1
        while IFS= read -r line || [[ -n "${line}" ]]; do
            case "${line}" in
                "" | "#"*)
                    printf '%s\n' "${line}" >>"${tmp}"
                    continue
                    ;;
            esac
            IFS='|' read -r name channel spec <<<"${line}"
            keep=1
            if [[ ${#MANAGE_ONLY[@]} -gt 0 ]]; then
                keep=0
                for sel in "${MANAGE_ONLY[@]}"; do
                    if [[ "${sel}" == "${name}" ]]; then keep=1; fi
                done
            fi
            if [[ "${keep}" -eq 1 ]]; then
                if new="$(cli_dispatch bump "${name}" "${channel}" "${spec}")" && [[ -n "${new}" && "${new}" != *"|"* && "${new}" != *$'\n'* ]]; then
                    line="${name}|${channel}|${new}"
                else
                    error "${name}: could not look up the newest pin (${os} ${kind} manifest); the old one stays"
                    failed+=("${name}")
                fi
            fi
            printf '%s\n' "${line}" >>"${tmp}"
        done <"${file}"
        if cmp -s "${file}" "${tmp}"; then
            rm -f "${tmp}"
            continue
        fi
        changed=1
        diff -u -L "${file}" -L "${file} (bumped)" "${file}" "${tmp}" || true
        if [[ "${MANAGE_DRY_RUN}" -eq 1 ]]; then
            info "Would rewrite ${file}"
        else
            # cat keeps the file's mode and, for a link, writes through it
            cat "${tmp}" >"${file}" || { rm -f "${tmp}"; return 1; }
        fi
        rm -f "${tmp}"
    done
    if [[ "${changed}" -eq 0 && ${#failed[@]} -eq 0 ]]; then success "Every pin is already the newest"; fi
    if [[ ${#failed[@]} -gt 0 ]]; then
        warning "Not bumped: ${failed[*]}"
        return 1
    fi
}

usage() {
    printf "Usage: %s <--install | --uninstall | --upgrade | --list | --check | --bump | -h> [--gui] [--only NAME]... [--dry-run] [--skip-pkg-manager] [--refresh-keys]\n" "$(basename "$0")"
    printf "  --install     Install every missing tool (bootstrap tools are only verified)\n"
    printf "  --uninstall   Remove the installed tools (bootstrap tools stay)\n"
    printf "  --upgrade     Upgrade the installed tools\n"
    printf "  --skip-pkg-manager  With --upgrade: leave the brew/apt rows to the system package upgrade\n"
    printf "  --refresh-keys  Debian, with --install: re-verify and rewrite every vendor apt key and repo file, even for installed apps\n"
    printf "  --gui         Act on the GUI apps (macos.gui.manifest / debian.gui.manifest) instead of the CLI tools\n"
    printf "  --bump        Move every pinned row of both OSes' manifests to the newest upstream release and print the diff; installs nothing\n"
    printf "  --list        Print the tool names for this OS, one per line, in install order\n"
    printf "  --check       Print each tool's installed version; exit 1 if any is missing\n"
    printf "  --only NAME   Limit the action to that tool (repeatable)\n"
    printf "  --dry-run     Report what the action would do and change nothing\n"
    printf "  -h, --help    Show this help\n"
    exit "${1:-0}"
}

main() {
    local pm name _r _c _s arg gui=""
    for arg in "$@"; do
        case "${arg}" in
            -h|--help) usage ;;   # needs no OS state
            --gui) gui=gui ;;
        esac
    done
    pm="$(detect_pkg_manager)" || exit 1
    CLI_PM="${pm}"
    if [[ -n "${gui}" ]]; then
        CLI_GUI=1
        CLI_LABEL="GUI apps"
    fi
    CLI_ROWS="$(cli_rows "${pm}" "${gui}")"
    MANAGE_ITEMS=()
    while IFS='|' read -r _r name _c _s; do
        if [[ -n "${name}" ]]; then MANAGE_ITEMS+=("${name}"); fi
    done <<<"${CLI_ROWS}"
    # shellcheck disable=SC2034  # read by manage_parse_args in library.sh
    MANAGE_EXTRA_MODES="check bump"
    manage_parse_args "--skip-pkg-manager --gui --refresh-keys" "$@"
    if manage_flag_given --skip-pkg-manager && [[ "${MANAGE_MODE}" != upgrade ]]; then usage 1; fi
    if manage_flag_given --refresh-keys; then
        if [[ "${MANAGE_MODE}" != install || "${pm}" != apt ]]; then usage 1; fi
        export CLI_REFRESH_KEYS=1
    fi

    if [[ "${MANAGE_MODE}" == list ]]; then
        printf '%s\n' ${MANAGE_ITEMS[@]+"${MANAGE_ITEMS[@]}"}
        return 0
    fi

    if [[ "${MANAGE_MODE}" == bump ]]; then
        cli_bump
        return
    fi

    if [[ "${pm}" == brew ]]; then
        command -v brew &>/dev/null || error_abort "Homebrew is not installed — see install/initialise.sh."
    else
        # No apt call may prompt.
        export DEBIAN_FRONTEND=noninteractive
        if [[ "${MANAGE_MODE}" != check && "${MANAGE_DRY_RUN}" -eq 0 ]]; then
            command -v sudo &>/dev/null || error_abort "sudo is required but not installed — install it (as root: apt-get install sudo) and re-run."
        fi
    fi

    # Per-run scratch space channels use to avoid repeating slow queries (see brew.sh _brew_cached).
    CLI_CACHE_DIR="$(mktemp -d)"
    export CLI_CACHE_DIR
    trap 'rm -rf "${CLI_CACHE_DIR}"' EXIT

    if [[ "${MANAGE_MODE}" == check ]]; then
        cli_check
    else
        cli_manage "${MANAGE_MODE}"
    fi
}

main "$@"
