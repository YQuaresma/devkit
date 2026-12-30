#!/usr/bin/env bash
# git-clone channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<https-url>;dest=<dir>;ref=<commit sha>", a leading "~" in dir means $HOME, e.g.
#   "https://github.com/ohmyzsh/ohmyzsh;dest=~/.oh-my-zsh;ref=<40 hex>".
# With ref= (a full commit sha) install and upgrade end with HEAD detached at exactly that commit, and `run-manifest.sh
# --bump` moves the pin. Without ref= they follow the tip of the remote's default branch (also detached).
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

# _git_clone_ref SPEC — set GC_REF to the pinned commit sha, empty without ref=; fail on a ref= that is not 40 hex.
_git_clone_ref() {
    GC_REF="$(spec_opt "$1" ref)" || { GC_REF=""; return 0; }
    if ! [[ "${GC_REF}" =~ ^[0-9a-f]{40}$ ]]; then
        error "git-clone: ref= must be ref=<40-hex commit sha>: $(printf '%q' "${GC_REF}")"
        return 1
    fi
}

# _git_clone_pin — move the clone at GC_DEST to GC_REF, or without one to the remote's default branch tip: fetch,
# check out detached, and with a GC_REF fail unless HEAD is that commit afterwards.
_git_clone_pin() {
    local head fetch="${GC_REF:-HEAD}" target="${GC_REF:-FETCH_HEAD}"
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run git -C "${GC_DEST}" fetch --depth 1 --quiet origin "${fetch}" || return 1
        cli_run git -C "${GC_DEST}" checkout --quiet --detach "${target}" || return 1
        return 0
    fi
    git -C "${GC_DEST}" fetch --depth 1 --quiet origin "${fetch}" || return 1
    git -C "${GC_DEST}" checkout --quiet --detach "${target}" || return 1
    [[ -n "${GC_REF}" ]] || return 0
    head="$(git -C "${GC_DEST}" rev-parse HEAD)" || return 1
    if [[ "${head}" != "${GC_REF}" ]]; then
        error "git-clone: ${GC_DEST} is at ${head}, not the pinned ${GC_REF}"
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
    _git_clone_ref "$2" || return 1
    state="$(_git_clone_state)"
    case "${state}" in
        missing)
            cli_run mkdir -p "${GC_DEST%/*}" || return 1
            # --no-checkout: the default branch's files never land on disk, only the pinned commit's
            cli_run git clone --depth 1 --no-checkout -- "${GC_URL}" "${GC_DEST}" || return 1
            if ! _git_clone_pin; then
                if [[ "${MANAGE_DRY_RUN:-0}" -eq 0 ]]; then rm -rf -- "${GC_DEST}"; fi
                return 1
            fi
            ;;
        repo) cli_say info "$1" "" "${GC_DEST} is already a git clone" ;;
        *) cli_say warning "$1" "" "${GC_DEST} exists and is not a git clone (symlink or plain directory); leaving it alone" ;;
    esac
}

channel_upgrade() {
    local state
    _git_clone_parse "$2" || return 1
    _git_clone_ref "$2" || return 1
    state="$(_git_clone_state)"
    case "${state}" in
        missing)
            cli_say error "$1" "" "${GC_DEST} does not exist"
            return 1
            ;;
        repo)
            if _git_clone_clean; then
                _git_clone_pin || return 1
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

# _git_clone_bump SPEC — print SPEC with ref= set to the tip of the remote's default branch (`git ls-remote URL HEAD`);
# a spec without ref= is returned as it is.
_git_clone_bump() {
    local spec="$1" sha
    _git_clone_parse "${spec}" || return 1
    spec_opt "${spec}" ref >/dev/null || { printf '%s\n' "${spec}"; return 0; }
    sha="$(git ls-remote -- "${GC_URL}" HEAD | awk 'NR == 1 { print $1 }')" || return 1
    if ! [[ "${sha}" =~ ^[0-9a-f]{40}$ ]]; then
        error "git-clone: could not read HEAD of ${GC_URL}" >&2
        return 1
    fi
    spec_set "${spec}" ref "${sha}"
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
