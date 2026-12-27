#!/usr/bin/env bash
# login-shell channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: the shell to make the login shell, e.g. "zsh" (a plain name, resolved only in /bin, /usr/bin or a Homebrew
# prefix, never through $PATH, and refused when the file or its directory is group- or world-writable: the path goes
# into the root-owned /etc/shells and becomes the login shell). installed = $SHELL is that shell.
# The account is `id -un`, never the inherited $USER. The change takes effect at the next login.
# --uninstall leaves it: the previous shell is not recorded.
# CLI_LOGIN_SHELL_DIRS (space separated) replaces the directory list, for the tests.

# _login_shell_dirs — the directories a login shell may come from.
_login_shell_dirs() {
    if [[ -n "${CLI_LOGIN_SHELL_DIRS:-}" ]]; then
        # shellcheck disable=SC2086  # a space-separated list on purpose
        printf '%s\n' ${CLI_LOGIN_SHELL_DIRS}
    else
        # Linuxbrew's prefix is a fixed system path under /home, not a user's home (kept apart for test-static.sh).
        printf '%s\n' /bin /usr/bin /opt/homebrew/bin /usr/local/bin "/home""/linuxbrew/.linuxbrew/bin"
    fi
}

# _login_shell_writable PATH — true when PATH is group- or world-writable.
_login_shell_writable() {
    [[ -n "$(find "$1" -maxdepth 0 \( -perm -020 -o -perm -002 \) 2>/dev/null)" ]]
}

# _login_shell_safe PATH — true when PATH, every symlink hop and the directories holding them are not group- or
# world-writable (a symlink's own mode is meaningless; its directory decides who can swap it).
_login_shell_safe() {
    local p="$1" dir target hops=0
    while (( hops++ < 10 )); do
        dir="$(cd "$(dirname "${p}")" 2>/dev/null && pwd -P)" || return 1
        _login_shell_writable "${dir}" && return 1
        p="${dir}/$(basename "${p}")"
        if [[ -L "${p}" ]]; then
            target="$(readlink "${p}")" || return 1
            [[ "${target}" == /* ]] || target="${dir}/${target}"
            p="${target}"
            continue
        fi
        [[ -f "${p}" && -x "${p}" ]] || return 1
        _login_shell_writable "${p}" && return 1
        return 0
    done
    return 1
}

# _login_shell_path SPEC — print the shell's path from the trusted directories. 1: no such shell, 2: found only
# where it is group- or world-writable (or swappable through such a directory).
_login_shell_path() {
    local name dir seen=0
    name="$(spec_main "$1")"
    [[ "${name}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
    while IFS= read -r dir; do
        [[ -x "${dir}/${name}" && -f "${dir}/${name}" ]] || continue
        if _login_shell_safe "${dir}/${name}"; then
            printf '%s\n' "${dir}/${name}"
            return 0
        fi
        seen=1
    done < <(_login_shell_dirs)
    [[ "${seen}" -eq 1 ]] && return 2
    return 1
}

# _login_shell_user — the account the shell is changed for: `id -un`, validated.
_login_shell_user() {
    local user
    user="$(id -un)" || return 1
    if ! [[ "${user}" =~ ${REGEX_USER} ]]; then
        error "Invalid user name for the login shell: $(printf '%q' "${user}")" >&2
        return 1
    fi
    printf '%s\n' "${user}"
}

channel_installed() {
    local path
    path="$(_login_shell_path "$2")" || return 1
    [[ "${SHELL:-}" == "${path}" ]]
}

channel_install() {
    local path os user rc=0
    path="$(_login_shell_path "$2")" || rc=$?
    case "${rc}" in
        0) ;;
        2) error "$1: $(spec_main "$2") is only in a group- or world-writable place - refusing to make it the login shell"; return 1 ;;
        *) error "$1: $(spec_main "$2") not found in /bin, /usr/bin or the Homebrew prefix"; return 1 ;;
    esac
    user="$(_login_shell_user)" || return 1
    os="$(detect_os)" || return 1
    case "${os}" in
        macos)
            if ! grep -qxF "${path}" /etc/shells; then
                # A here-string, not a pipe: a dry run never reads stdin, and `printf | cli_run` then dies of SIGPIPE
                # under pipefail depending on timing.
                cli_run sudo tee -a /etc/shells <<<"${path}" >/dev/null || return 1
            fi
            cli_run sudo chsh -s "${path}" "${user}" || return 1
            ;;
        debian) cli_run sudo usermod -s "${path}" "${user}" || return 1 ;;
        *) error "$1: unsupported OS: ${os}"; return 1 ;;
    esac
    info "$1: takes effect at the next login"
}

channel_upgrade() { :; }

channel_uninstall() {
    info "$1: the previous login shell is not recorded - change it with chsh"
    return 10
}

channel_check() {
    local path
    path="$(_login_shell_path "$2")" || return 1
    echo "${path}"
}
