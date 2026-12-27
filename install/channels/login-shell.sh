#!/usr/bin/env bash
# login-shell channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: the shell to make the login shell, e.g. "zsh" (resolved on PATH). installed = $SHELL is that shell.
# The change takes effect at the next login. --uninstall leaves it: the previous shell is not recorded.

_login_shell_path() { command -v "$(spec_main "$1")"; }

channel_installed() {
    local path
    path="$(_login_shell_path "$2")" || return 1
    [[ "${SHELL:-}" == "${path}" ]]
}

channel_install() {
    local path os
    path="$(_login_shell_path "$2")" || { error "$1: $(spec_main "$2") not found on PATH"; return 1; }
    os="$(detect_os)" || return 1
    case "${os}" in
        macos)
            if ! grep -qxF "${path}" /etc/shells; then
                # A here-string, not a pipe: a dry run never reads stdin, and `printf | cli_run` then dies of SIGPIPE
                # under pipefail depending on timing.
                cli_run sudo tee -a /etc/shells <<<"${path}" >/dev/null || return 1
            fi
            cli_run sudo chsh -s "${path}" "${USER}" || return 1
            ;;
        debian) cli_run sudo usermod -s "${path}" "${USER}" || return 1 ;;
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
