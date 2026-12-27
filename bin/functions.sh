#!/usr/bin/env bash
#
# functions.sh — shared helpers, sourced (never executed) by the install
# and bin scripts. Sections:
#
#   Colors & icons    GREEN YELLOW RED CYAN ORANGE BOLD RESET, ICON_*
#   Logging           log_message  bold highlight tick  success warning error info pointer
#                     error_abort  validate_input
#   Layout            header_message header info_table usage_header
#   Prompts           confirm
#   Regex             REGEX_HOST REGEX_DOMAIN REGEX_USER REGEX_IPV4 REGEX_IPV6
#   Platform          detect_os require_os fix_apt_hooks key_pin_matches
#   Files             backup_path
#   Pi-hole scripts   (only for pi-*.sh) source_trusted_config pi_info

# =============================================================================
# SECTION: Colors & icons
# =============================================================================

GREEN="\033[32m"
YELLOW="\033[93m"   # bright yellow, so plain and bold render the same
RED="\033[31m"
CYAN="\033[0;36m"
# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
ORANGE="\033[38;5;208m"
BOLD="\033[1m"
RESET="\033[0m"

ICON_SUCCESS="🟢"
ICON_WARN="🟡"
ICON_ERROR="🔴"
ICON_INFO="💡"
ICON_COG="⚙️"
ICON_POINTER="👉"
ICON_TICK="  ✔"
# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
ICON_BLOCKED="🚫"

# =============================================================================
# SECTION: Logging
#    One line per call, to stdout. Every helper goes through log_message, which
#    prints the message verbatim (%s): backslashes, "-n" and "%" are not interpreted.
# =============================================================================

# log_message "message" ["color"] ["icon"] — one colored line with an optional
# icon prefix; the base of every helper below. Color and icon are both optional.
# e.g. log_message "Done" "$GREEN" "$ICON_SUCCESS"
log_message() {
    local msg="$1" color="${2:-}" icon="${3:-}"
    if [[ -n "${icon}" ]]; then
        printf '%b%s %s%b\n' "${color}" "${icon}" "${msg}" "${RESET}"
    else
        printf '%b%s%b\n' "${color}" "${msg}" "${RESET}"
    fi
}

# Plain emphasis, no icon.
bold()        { log_message "$*" "${BOLD}"; }
highlight()   { log_message "$*" "${YELLOW}"; }
tick()        { log_message "$*" "" "${ICON_TICK}"; }

# Status messages (icon + color).
success()     { log_message "$*" "${GREEN}" "${ICON_SUCCESS}"; }
warning()     { log_message "$*" "${YELLOW}" "${ICON_WARN}"; }
error()       { log_message "$*" "${RED}" "${ICON_ERROR}"; }
info()        { log_message "$*" "${CYAN}" "${ICON_INFO}"; }
pointer()     { log_message "$*" "${YELLOW}" "${ICON_POINTER}"; }

# error_abort "message" — print an error, then exit 1 (ends the whole script).
error_abort() { error "$*"; exit 1; }

# validate_input "label" "value" "regex" — abort unless value matches. The value is
# %q-quoted so control characters in it cannot reach the terminal.
validate_input() {
    [[ "$2" =~ $3 ]] || error_abort "Invalid $1: $(printf '%q' "$2")"
}

# =============================================================================
# SECTION: Layout
# =============================================================================

# header_message "message" ["icon"] — dashed rule, bold "icon message", dashed rule,
# each as wide as the line. No trailing blank line; the caller adds it.
# Icon width: emoji above U+1F000 take 2 columns, everything else 1.
header_message() {
    local msg="$1" icon="${2:-}" line="$1" sep c cp i width
    width=${#msg}
    if [[ -n "${icon}" ]]; then
        line="${icon} ${msg}"
        (( width += 1 ))
        for (( i = 0; i < ${#icon}; i++ )); do
            c="${icon:$i:1}"
            printf -v cp '%d' "'${c}"
            (( width += cp >= 0x1F000 ? 2 : 1 ))
        done
    fi
    printf -v sep '%*s' "${width}" ''
    sep="${sep// /-}"
    log_message "${sep}"  "${BOLD}"
    log_message "${line}" "${BOLD}"
    log_message "${sep}"  "${BOLD}"
}

# header "message" — header_message with the cog icon.
header() { header_message "$*" "${ICON_COG}"; }

# info_table "label" "value" ... — key/value rows (label padded to 10, cyan) between
# dashed rules as wide as the longest row. Values should be plain text.
info_table() {
    local -a rows=()
    local row sep width=0
    while (( $# >= 2 )); do
        printf -v row '  %-10s : %s' "$1" "$2"
        rows+=("${row}")
        if (( ${#row} > width )); then width=${#row}; fi
        shift 2
    done
    printf -v sep '%*s' "${width}" ''
    sep="${sep// /-}"
    log_message "${sep}" "${BOLD}"
    for row in "${rows[@]}"; do
        log_message "${row}" "${CYAN}"
    done
    log_message "${sep}" "${BOLD}"
}

# usage_header "command args..." — bold "Usage:" then the command line, blank lines around.
usage_header() { printf '\n%bUsage:%b %s\n\n' "${BOLD}" "${RESET}" "$*"; }

# =============================================================================
# SECTION: Prompts
# =============================================================================

# confirm "question" — Y/N prompt, default No. Declines unless stdin is a terminal
# (and on EOF), so unattended runs fail closed even when an answer is piped in.
confirm() {
    local response prompt
    [[ -t 0 ]] || return 1
    printf -v prompt '%b%s %s [y/N]: %b' "${BOLD}" "${ICON_POINTER}" "$1" "${RESET}"
    while true; do
        read -r -p "${prompt}" response || return 1
        case "${response}" in
            [yY][eE][sS]|[yY]) return 0 ;;
            [nN]|"")           return 1 ;;
            *)
                warning "Please answer with Y or N"
                echo
                ;;
        esac
    done
}

# =============================================================================
# SECTION: Regex
#    Shapes for untrusted values passed to dig/ssh or remote SQL; check with
#    validate_input. None may start with "-" or "+" (read as options).
# =============================================================================

# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
REGEX_HOST='^[A-Za-z0-9:]([A-Za-z0-9.:-]*[A-Za-z0-9:])?$'     # IPv4, IPv6, hostname
# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
REGEX_DOMAIN='^[A-Za-z0-9_]([A-Za-z0-9_.-]*[A-Za-z0-9_])?$'   # DNS name: letters, digits, "." "-" "_"
# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
REGEX_USER='^[A-Za-z_][A-Za-z0-9_-]*$'                        # Unix username: starts with a letter or "_"

# Strict address literals. IPv4: four 0-255 octets, no leading zeros. IPv6: standard
# text form, full or "::"-compressed; no zone ids or embedded IPv4 tail.
_octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
_h16='[0-9A-Fa-f]{1,4}'
# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
REGEX_IPV4="^(${_octet}\.){3}${_octet}\$"
# shellcheck disable=SC2034  # exported for sourcing scripts, not used here
REGEX_IPV6="^(\
(${_h16}:){7}${_h16}|\
(${_h16}:){1,7}:|\
(${_h16}:){1,6}:${_h16}|\
(${_h16}:){1,5}(:${_h16}){1,2}|\
(${_h16}:){1,4}(:${_h16}){1,3}|\
(${_h16}:){1,3}(:${_h16}){1,4}|\
(${_h16}:){1,2}(:${_h16}){1,5}|\
${_h16}:(:${_h16}){1,6}|\
:((:${_h16}){1,7}|:)\
)\$"
unset _octet _h16

# =============================================================================
# SECTION: Platform
# =============================================================================

# detect_os — prints "macos" or "debian" (Debian and derivatives); errors to stderr and
# returns 1 otherwise. Use: OS="$(detect_os)".
# shellcheck disable=SC1091
detect_os() {
    local os_type distro_id distro_like
    os_type="$(uname -s)"
    case "${os_type}" in
        Darwin)
            echo "macos"
            ;;
        Linux)
            distro_id="$(. /etc/os-release 2>/dev/null && printf '%s' "${ID:-unknown}")"
            distro_like="$(. /etc/os-release 2>/dev/null && printf '%s' "${ID_LIKE:-}")"
            if [[ "${distro_id}" != "debian" && "${distro_like}" != *debian* ]]; then
                echo "Unsupported Linux distro: ${distro_id:-unknown}" >&2
                return 1
            fi
            echo "debian"
            ;;
        *)
            echo "Unsupported OS: ${os_type}" >&2
            return 1
            ;;
    esac
}

# require_os macos|debian "hint" — on any other OS, warn "<script> is macOS-only|Debian-only
# — <hint>" and exit 0 (not a failure). The OS name is case-insensitive; anything else is
# a bug and aborts. Needs OS="$(detect_os)" set first.
require_os() {
    local want label
    case "$1" in
        [mM][aA][cC][oO][sS])         want="macos";  label="macOS" ;;
        [dD][eE][bB][iI][aA][nN])     want="debian"; label="Debian" ;;
        *) error_abort "require_os: expected macos or debian, got: $(printf '%q' "$1")" ;;
    esac
    [[ "${OS}" == "${want}" ]] && return 0
    warning "$(basename "$0") is ${label}-only — ${2}"
    exit 0
}

# detect_pkg_manager — prints "brew" on macOS and "apt" on Debian (and derivatives); errors
# to stderr and returns 1 otherwise. It only selects the manifest column in
# install/run-manifest.sh (brew -> mac_*, apt -> deb_*).
detect_pkg_manager() {
    local os
    os="$(detect_os)" || return 1
    case "${os}" in
        macos)  echo "brew" ;;
        debian) echo "apt" ;;
    esac
}

# fix_apt_hooks — remove the broken 99-ubuntu-virt.conf apt hook (script missing).
# Call before apt-get on Debian.
fix_apt_hooks() {
    local hook_conf=/etc/apt/apt.conf.d/99-ubuntu-virt.conf
    if [[ -f "${hook_conf}" && ! -f /usr/bin/apt_hook_ubuntu_virt ]]; then
        warning "Removing broken apt hook: 99-ubuntu-virt.conf (hook script missing)"
        sudo rm -f "${hook_conf}"
    fi
}

# key_pin_matches <keyfile> <fingerprint>...
# True only if the file holds exactly the listed primary keys (the fpr record
# right after each pub record — subkey fprs don't count). Checking "the pin
# appears in any fpr line" would let an extra key ride along into the keyring.
key_pin_matches() {
    local keyfile="$1" found expected
    shift
    found="$(gpg --show-keys --with-colons "$keyfile" \
        | awk -F: '/^pub:/ { p=1; next } /^fpr:/ { if (p) { print $10; p=0 } }' | sort)"
    expected="$(printf '%s\n' "$@" | sort)"
    [[ -n "$found" && "$found" == "$expected" ]]
}

# =============================================================================
# SECTION: Files
# =============================================================================

# backup_path PATH [copy] — back PATH up next to itself as PATH.bak.<yyyymmddhhmmss>[.N]
# and print the backup path. N (2, 3, ...) is added only when the same second repeats,
# so the unsuffixed name is backup 1 of that second. Moves PATH; "copy" keeps it.
# Never replaces anything (mv -n / cp -pn), and a name that appears between the check and
# the move is skipped for the next suffix.
backup_path() {
    local src="$1" base dest n=1
    base="${src}.bak.$(date +%Y%m%d%H%M%S)"
    dest="${base}"
    while :; do
        while [[ -e "${dest}" || -L "${dest}" ]]; do
            n=$((n + 1))
            dest="${base}.${n}"
        done
        if [[ "${2:-}" == "copy" ]]; then
            if cp -pn -- "${src}" "${dest}" 2>/dev/null && [[ -f "${dest}" && ! -L "${dest}" ]]; then break; fi
        else
            if mv -n -- "${src}" "${dest}" 2>/dev/null && [[ ( -e "${dest}" || -L "${dest}" ) && ! -e "${src}" && ! -L "${src}" ]]; then break; fi
        fi
        # Not done: retry only when someone else took the name meanwhile, else it is a real failure.
        [[ -e "${dest}" || -L "${dest}" ]] || return 1
    done
    printf '%s\n' "${dest}"
}

# source_trusted_config FILE — source an optional config only if you own it and it is
# not group/world-writable, else exit. A missing file only warns. Exported PI_*
# variables from the caller's environment win over the config's values.
source_trusted_config() {
    local _stc_file="$1" _stc_saved _stc_name
    if [[ ! -f "${_stc_file}" ]]; then
        warning "Config not found, skipping: ${_stc_file/#"${HOME}"/\~}"
        return 0
    fi
    if [[ ! -O "${_stc_file}" ]] || [[ -n "$(find -L "${_stc_file}" -maxdepth 0 \( -perm -020 -o -perm -002 \) -print)" ]]; then
        error_abort "Refusing to source ${_stc_file/#"${HOME}"/\~}: it must be owned by you and not group/world-writable."
    fi
    _stc_saved=""
    while IFS= read -r _stc_name; do
        [[ -n "${_stc_name}" ]] && _stc_saved+="$(printf '%s=%q; ' "${_stc_name}" "${!_stc_name}")"
    done < <(compgen -e PI_)
    # shellcheck source=/dev/null
    source "${_stc_file}"
    eval "${_stc_saved}"
}

# =============================================================================
# SECTION: Pi-hole scripts (used only by pi-check.sh, pi-update.sh, pi-youtube-block.sh)
# =============================================================================

# The Pi scripts' ssh calls pass only BatchMode (never prompt), StrictHostKeyChecking=yes (a host key must already
# be in known_hosts: verify its fingerprint, then add it; a changed key is refused) and ConnectTimeout. The user, key,
# IdentitiesOnly and the no-forwarding options come from the local ~/.ssh/config.d/pihole.conf (README: SSH Requirements).

# pi_info HOST [TIMEOUT_SECS] — prints model, OS and Pi-hole versions (3 lines). Fails only when ssh
# cannot connect, so it doubles as a reachability check. Control characters are stripped from the remote reply.
pi_info() {
    {
        ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout="${2:-5}" "${1}" bash -s 2>/dev/null <<'REMOTE'
model=$(tr -d '\0' </sys/firmware/devicetree/base/model 2>/dev/null || grep -m1 Model /proc/cpuinfo | cut -d: -f2 | xargs)
os=$(. /etc/os-release && echo "${PRETTY_NAME}")
ver=$(sudo -n pihole version 2>/dev/null)
versions() { grep -i "$1 version" <<<"$ver" | grep -oE 'v[0-9]+(\.[0-9]+)+' | head -1; }
printf '%s\n%s\nCore %s  FTL %s\n' "${model:-unknown}" "${os}" "$(versions Core || true)" "$(versions FTL || true)"
REMOTE
    } | LC_ALL=C tr -d '\000-\011\013-\037\177'
}
