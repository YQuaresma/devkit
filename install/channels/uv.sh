#!/usr/bin/env bash
# uv channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "python", optionally ";version=<x.y.z>": that exact version is installed and made uv's global pin
# (`uv python pin --global`; removing version= leaves that pin). --bump never moves it. Installs and upgrades the Python that uv manages (~/.local/share/uv/python); the
# interpreters of Homebrew or apt are not touched. uv itself is its own manifest row and is never
# installed here.

# _uv_parse NAME SPEC — only "python" is supported; return 1 otherwise.
_uv_parse() {
    UV_TOOL="$(spec_main "$2")"
    if [[ "${UV_TOOL}" != python ]]; then
        error "Unsupported uv tool: $(printf '%q' "${UV_TOOL}") (only \"python\")"
        return 1
    fi
}

# _uv_version SPEC — set UV_VERSION to version=, empty without it; fail unless it is x.y.z.
_uv_version() {
    UV_VERSION="$(spec_opt "$1" version)" || { UV_VERSION=""; return 0; }
    if ! [[ "${UV_VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        error "uv: version= must be x.y.z: $(printf '%q' "${UV_VERSION}")"
        return 1
    fi
}

# _uv_pinned — install UV_VERSION and make it the global one.
_uv_pinned() {
    _uv_run uv python install "${UV_VERSION}" || return 1
    _uv_run uv python pin --global "${UV_VERSION}" || return 1
}

# _uv_run CMD... — like cli_run, but uv's progress output is shown only when the command fails.
_uv_run() {
    local out
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run "$@"
        return
    fi
    out="$("$@" 2>&1)" || { printf '%s\n' "${out}" >&2; return 1; }
}

_uv_require() {
    command -v uv &>/dev/null && return 0
    # A dry run on a machine whose uv row has not run yet only reports the commands.
    [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]] && return 0
    error "uv was not found on PATH."
    return 1
}

# _uv_managed — print the uv-managed interpreters, newest first, as "cpython-3.14.10-macos-…" keys.
_uv_managed() {
    uv python list --only-installed --managed-python 2>/dev/null | awk '{ print $1 }'
    return 0
}

channel_installed() {
    _uv_parse "$1" "$2" || return 1
    command -v uv &>/dev/null || return 1
    [[ -n "$(_uv_managed)" ]]
}

channel_install() {
    _uv_parse "$1" "$2" || return 1
    _uv_require || return 1
    _uv_version "$2" || return 1
    if [[ -n "${UV_VERSION}" ]]; then _uv_pinned; return; fi
    _uv_run uv python install || return 1
}

channel_upgrade() {
    _uv_parse "$1" "$2" || return 1
    _uv_require || return 1
    _uv_version "$2" || return 1
    if [[ -n "${UV_VERSION}" ]]; then _uv_pinned; return; fi
    _uv_run uv python upgrade || return 1
}

# channel_uninstall NAME SPEC — uninstall every uv-managed interpreter; uv itself stays.
channel_uninstall() {
    local key rc=0
    _uv_parse "$1" "$2" || return 1
    _uv_require || return 1
    while IFS= read -r key; do
        [[ -n "${key}" ]] || continue
        _uv_run uv python uninstall "${key}" || rc=1
    done <<<"$(_uv_managed)"
    return "${rc}"
}

# channel_check NAME SPEC — print the newest uv-managed Python version, or version= when that one is installed.
channel_check() {
    local key
    _uv_parse "$1" "$2" || return 1
    command -v uv &>/dev/null || return 1
    _uv_version "$2" || return 1
    if [[ -n "${UV_VERSION}" ]]; then
        key="$(_uv_managed | grep -F -- "-${UV_VERSION}-" | sed -n 1p)"
    else
        key="$(_uv_managed | sed -n 1p)"
    fi
    [[ -n "${key}" ]] || return 1
    key="${key#*-}"
    printf '%s\n' "${key%%-*}"
}
