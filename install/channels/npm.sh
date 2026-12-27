#!/usr/bin/env bash
# npm channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: an explicit npm package name, e.g. "opencode-ai" or "@anthropic-ai/claude-code".
# On Linux the global prefix is fixed to ~/.local, so globals survive asdf node version bumps.

# _npm_parse NAME SPEC — set NPM_PKG from SPEC; return 1 unless it is a plain package name
# (optionally @scope/name): lowercase letters, digits, ".", "-", "_", no version, URL or path.
_npm_parse() {
    local name_re='^(@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*$'
    NPM_PKG="$(spec_main "$2")"
    if [[ "${#NPM_PKG}" -gt 214 ]] || ! [[ "${NPM_PKG}" =~ ${name_re} ]]; then
        error "Invalid npm package name: $(printf '%q' "${NPM_PKG}")"
        return 1
    fi
}

# _npm_prepare — fix the global prefix (Linux only) and make sure npm is on PATH, taking the asdf
# shims if needed. Under --dry-run a missing npm is not an error (the commands are only reported).
_npm_prepare() {
    local shims
    if [[ "$(uname -s)" == Linux ]]; then
        export NPM_CONFIG_PREFIX="${HOME}/.local"
    fi
    if command -v npm &>/dev/null; then
        return 0
    fi
    shims="${ASDF_DATA_DIR:-${HOME}/.asdf}/shims"
    if [[ -d "${shims}" ]]; then
        PATH="${shims}:${PATH}"
    fi
    if command -v npm &>/dev/null || [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        return 0
    fi
    error "npm was not found. Install nodejs through asdf first (run-manifest.sh --only nodejs) and make sure ${shims} exists."
    return 1
}

channel_installed() {
    _npm_parse "$1" "$2" || return 1
    _npm_prepare || return 1
    npm ls -g --depth=0 "${NPM_PKG}" &>/dev/null
}

channel_install() {
    _npm_parse "$1" "$2" || return 1
    _npm_prepare || return 1
    cli_run npm install -g "${NPM_PKG}" || return 1
}

channel_upgrade() {
    _npm_parse "$1" "$2" || return 1
    _npm_prepare || return 1
    cli_run npm update -g "${NPM_PKG}" || return 1
}

channel_uninstall() {
    _npm_parse "$1" "$2" || return 1
    _npm_prepare || return 1
    cli_run npm uninstall -g "${NPM_PKG}" || return 1
}

# channel_check NAME SPEC — print the installed version from `npm ls -g --depth=0 --json`.
channel_check() {
    local json out
    _npm_parse "$1" "$2" || return 1
    _npm_prepare || return 1
    json="$(npm ls -g --depth=0 --json 2>/dev/null)" || return 1
    # The first "version" after the package's own key (NPM_PKG has no quote or backslash).
    out="$(awk -v p="${NPM_PKG}" '
        index($0, "\"" p "\": {") { f = 1; next }
        f && /"version":/ { gsub(/.*"version": *"/, ""); gsub(/".*/, ""); print; exit }
    ' <<<"${json}")"
    [[ -n "${out}" ]] || return 1
    printf '%s\n' "${out}"
}
