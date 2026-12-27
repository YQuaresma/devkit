#!/usr/bin/env bash
# git-clone channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<https-url>;dest=<dir>", a leading "~" in dir means $HOME, e.g.
#   "https://github.com/ohmyzsh/ohmyzsh;dest=~/.oh-my-zsh".
# A dest that is a symlink or a directory that is not a git work tree (the home-manager symlinks
# into the Nix store) is never touched: it counts as installed, is skipped by install and upgrade.

# _git_clone_parse SPEC — set GC_URL and GC_DEST (absolute) from SPEC; non-zero if invalid.
_git_clone_parse() {
    local spec="$1" dest
    local re_url='^https://[A-Za-z0-9.-]+/[A-Za-z0-9._/-]+$'
    local re_dest='^~?/[A-Za-z0-9._/-]+$'
    GC_URL="$(spec_main "${spec}")"
    if ! [[ "${GC_URL}" =~ ${re_url} ]]; then
        error "git-clone: the spec must start with an https URL, got: $(printf '%q' "${GC_URL}")"
        return 1
    fi
    dest="$(spec_opt "${spec}" dest)" || dest=""
    if ! [[ "${dest}" =~ ${re_dest} ]]; then
        error "git-clone: missing or invalid dest=: $(printf '%q' "${dest}")"
        return 1
    fi
    case "${dest}" in
        */../*|*/..|*/./*|*/.|*//*)
            error "git-clone: dest must be a clean path: $(printf '%q' "${dest}")"
            return 1
            ;;
    esac
    case "${dest}" in
        "~/"*) GC_DEST="${HOME}/${dest#"~/"}" ;;
        *) GC_DEST="${dest}" ;;
    esac
    if [[ "${GC_DEST}" == "${HOME}" || "${GC_DEST}" == "/" ]]; then
        error "git-clone: dest must not be ${GC_DEST}"
        return 1
    fi
}

# _git_clone_state — print missing | foreign | repo for GC_DEST. foreign = a symlink, a file, or a
# directory that is not a git work tree.
_git_clone_state() {
    if [[ -L "${GC_DEST}" ]]; then
        echo foreign
    elif [[ ! -e "${GC_DEST}" ]]; then
        echo missing
    elif [[ -d "${GC_DEST}" && -e "${GC_DEST}/.git" ]] \
        && [[ "$(git -C "${GC_DEST}" rev-parse --is-inside-work-tree 2>/dev/null)" == "true" ]]; then
        echo repo
    else
        echo foreign
    fi
}

# _git_clone_clean — true when the work tree at GC_DEST has no changes (untracked files count).
_git_clone_clean() {
    local status
    status="$(git -C "${GC_DEST}" status --porcelain 2>/dev/null)" || return 1
    [[ -z "${status}" ]]
}

channel_installed() {
    local state
    _git_clone_parse "$2" >/dev/null 2>&1 || return 1
    state="$(_git_clone_state)"
    [[ "${state}" != missing ]]
}

channel_install() {
    local state
    _git_clone_parse "$2" || return 1
    state="$(_git_clone_state)"
    case "${state}" in
        missing)
            cli_run mkdir -p "${GC_DEST%/*}" || return 1
            cli_run git clone --depth 1 -- "${GC_URL}" "${GC_DEST}" || return 1
            ;;
        repo) cli_say info "$1" "" "${GC_DEST} is already a git clone" ;;
        *) cli_say warning "$1" "" "${GC_DEST} exists and is not a git clone (symlink or plain directory); leaving it alone" ;;
    esac
}

channel_upgrade() {
    local state
    _git_clone_parse "$2" || return 1
    state="$(_git_clone_state)"
    case "${state}" in
        missing)
            cli_say error "$1" "" "${GC_DEST} does not exist"
            return 1
            ;;
        repo)
            if _git_clone_clean; then
                cli_run git -C "${GC_DEST}" pull --ff-only --quiet || return 1
            else
                cli_say warning "$1" "" "${GC_DEST} has local changes; not pulling"
            fi
            ;;
        *) cli_say warning "$1" "" "${GC_DEST} is not a git clone (symlink or plain directory); not touching it" ;;
    esac
}

channel_uninstall() {
    local state origin
    _git_clone_parse "$2" || return 1
    state="$(_git_clone_state)"
    case "${state}" in
        missing)
            cli_say info "$1" "" "${GC_DEST} does not exist; nothing to remove"
            return 0
            ;;
        repo) ;;
        *)
            cli_say error "$1" "" "Refusing to remove ${GC_DEST}: it is not a git clone (symlink or plain directory)"
            return 1
            ;;
    esac
    if ! _git_clone_clean; then
        cli_say error "$1" "" "Refusing to remove ${GC_DEST}: the work tree has local changes"
        return 1
    fi
    origin="$(git -C "${GC_DEST}" remote get-url origin 2>/dev/null)" || origin=""
    if [[ "${origin}" != "${GC_URL}" ]]; then
        cli_say error "$1" "" "Refusing to remove ${GC_DEST}: origin is $(printf '%q' "${origin}"), expected ${GC_URL}"
        return 1
    fi
    cli_run rm -rf -- "${GC_DEST}" || return 1
}

# channel_check NAME SPEC — print "<short hash> <date>" of HEAD.
channel_check() {
    local state
    _git_clone_parse "$2" || return 1
    state="$(_git_clone_state)"
    case "${state}" in
        missing) return 1 ;;
        repo) printf '%s (%s)\n' "$(git -C "${GC_DEST}" log -1 --date=short --format='%h %cd')" "${GC_DEST}" || return 1 ;;
        *) echo "not a git clone (${GC_DEST})" ;;
    esac
}
