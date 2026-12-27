#!/usr/bin/env bash
# asdf channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: an asdf plugin name, e.g. "nodejs", optionally followed by ";repo=<https url>" for a plugin
# that is not in asdf's plugin registry. Installs the latest version and makes it the user's
# global one. asdf itself is its own manifest row and is never touched here.

# _asdf_parse NAME SPEC — set ASDF_PLUGIN and ASDF_REPO (may be empty) from SPEC; return 1 on an
# invalid plugin name or repo URL.
_asdf_parse() {
    local plugin_re='^[a-z][a-z0-9_-]*$' repo_re='^https://[A-Za-z0-9._/-]+$'
    ASDF_PLUGIN="$(spec_main "$2")"
    ASDF_REPO="$(spec_opt "$2" repo || true)"
    if ! [[ "${ASDF_PLUGIN}" =~ ${plugin_re} ]]; then
        error "Invalid asdf plugin name: $(printf '%q' "${ASDF_PLUGIN}")"
        return 1
    fi
    if [[ -n "${ASDF_REPO}" ]] && ! [[ "${ASDF_REPO}" =~ ${repo_re} ]]; then
        error "Invalid asdf plugin repo (https URL expected): $(printf '%q' "${ASDF_REPO}")"
        return 1
    fi
}

# _asdf_run CMD... — like cli_run, but asdf's progress chatter ("Trying to update node-build...",
# "version X is already installed") is shown only when the command fails.
_asdf_run() {
    local out
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run "$@"
        return
    fi
    out="$("$@" 2>&1)" || { printf '%s\n' "${out}" >&2; return 1; }
}

# _asdf_versions — print the installed versions of ASDF_PLUGIN, one per line (none if the plugin
# is missing). `asdf list` marks the current one with "*" and indents; both are stripped.
_asdf_versions() {
    asdf list "${ASDF_PLUGIN}" 2>/dev/null | sed -E 's/^[ *]+//; s/[ ]+$//' | grep -E '^[0-9][0-9A-Za-z._-]*$'
    return 0
}

# _asdf_set_global — the command that makes a version global for the installed asdf: the Go
# rewrite (v0.16+) has `asdf set -u`, the older bash asdf has `asdf global`.
_asdf_set_global() {
    local ver major minor
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]] && ! command -v asdf &>/dev/null; then
        cli_run asdf set -u "${ASDF_PLUGIN}" latest
        return
    fi
    ver="$(asdf --version 2>/dev/null | sed -nE 's/^[^0-9]*([0-9]+)\.([0-9]+).*/\1 \2/p' | sed -n 1p)"
    major="${ver%% *}"
    minor="${ver##* }"
    if [[ -z "${ver}" ]]; then
        error "Cannot read the version of asdf (asdf --version)."
        return 1
    fi
    if [[ "${major}" -gt 0 || "${minor}" -ge 16 ]]; then
        _asdf_run asdf set -u "${ASDF_PLUGIN}" latest
    else
        _asdf_run asdf global "${ASDF_PLUGIN}" latest
    fi
}

# _asdf_latest — add the plugin when missing (refresh it otherwise, so "latest" is current), install
# its latest version and make it global.
_asdf_latest() {
    local plugins
    plugins="$(asdf plugin list 2>/dev/null || true)"
    if ! grep -qxF "${ASDF_PLUGIN}" <<<"${plugins}"; then
        # shellcheck disable=SC2086  # ASDF_REPO is a single validated URL or empty
        _asdf_run asdf plugin add "${ASDF_PLUGIN}" ${ASDF_REPO} || return 1
    else
        _asdf_run asdf plugin update "${ASDF_PLUGIN}" || return 1
    fi
    _asdf_run asdf install "${ASDF_PLUGIN}" latest || return 1
    _asdf_set_global || return 1
}

_asdf_require() {
    command -v asdf &>/dev/null && return 0
    # A dry run on a machine whose asdf row has not run yet only reports the commands.
    [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]] && return 0
    error "asdf was not found on PATH."
    return 1
}

channel_installed() {
    _asdf_parse "$1" "$2" || return 1
    command -v asdf &>/dev/null || return 1
    [[ -n "$(_asdf_versions)" ]]
}

channel_install() {
    _asdf_parse "$1" "$2" || return 1
    _asdf_require || return 1
    _asdf_latest || return 1
}

channel_upgrade() {
    _asdf_parse "$1" "$2" || return 1
    _asdf_require || return 1
    _asdf_latest || return 1
}

# channel_uninstall NAME SPEC — uninstall every listed version of the plugin; the plugin stays.
channel_uninstall() {
    local ver rc=0
    _asdf_parse "$1" "$2" || return 1
    _asdf_require || return 1
    while IFS= read -r ver; do
        [[ -n "${ver}" ]] || continue
        cli_run asdf uninstall "${ASDF_PLUGIN}" "${ver}" || rc=1
    done <<<"$(_asdf_versions)"
    return "${rc}"
}

# channel_check NAME SPEC — print the current version, else the newest installed one.
channel_check() {
    local out
    _asdf_parse "$1" "$2" || return 1
    command -v asdf &>/dev/null || return 1
    out="$(asdf current "${ASDF_PLUGIN}" 2>/dev/null | awk -v p="${ASDF_PLUGIN}" '$1 == p && $2 ~ /^[0-9]/ { print $2; exit }')"
    if [[ -z "${out}" ]]; then
        out="$(_asdf_versions | sort -t. -k1,1n -k2,2n -k3,3n | sed -n '$p')"
    fi
    [[ -n "${out}" ]] || return 1
    printf '%s\n' "${out}"
}
