#!/usr/bin/env bash
# npm channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: an explicit npm package name, optionally pinned, e.g. "azurite" or "azurite@3.38.0".
# With @<version>, --install and --upgrade install exactly it and `run-manifest.sh --cli --bump` moves it to the registry's
# newest (_npm_bump). Without it they follow the newest release on the registry.
# On Linux the global prefix is fixed to ~/.local, so globals survive asdf node version bumps.

# _npm_parse NAME SPEC — set NPM_PKG (the package name) and NPM_VERSION (the pinned version, empty when the spec has
# none) from SPEC; return 1 unless the name is a plain package name (optionally @scope/name): lowercase letters,
# digits, ".", "-", "_", no URL or path, and the version, when given, is a plain semver.
_npm_parse() {
    local name_re='^(@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*$'
    local version_re='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$' main
    main="$(spec_main "$2")"
    NPM_PKG="${main}"
    NPM_VERSION=""
    if [[ "${main}" =~ ^(.+[^@])@([^@]+)$ ]]; then
        NPM_PKG="${BASH_REMATCH[1]}"
        NPM_VERSION="${BASH_REMATCH[2]}"
    fi
    if [[ "${#NPM_PKG}" -gt 214 ]] || ! [[ "${NPM_PKG}" =~ ${name_re} ]]; then
        error "Invalid npm package name: $(printf '%q' "${NPM_PKG}")"
        return 1
    fi
    if [[ -n "${NPM_VERSION}" ]] && ! [[ "${NPM_VERSION}" =~ ${version_re} ]]; then
        error "Invalid npm package version: $(printf '%q' "${NPM_VERSION}")"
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
    error "npm was not found. Install nodejs through asdf first (run-manifest.sh --cli --only nodejs) and make sure ${shims} exists."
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
    cli_run npm install -g "${NPM_PKG}${NPM_VERSION:+@${NPM_VERSION}}" || return 1
}

# channel_upgrade NAME SPEC — install the pinned version, or without one the registry's newest (npm install -g also
# moves down or up to it), unless that version is the installed one.
channel_upgrade() {
    _npm_parse "$1" "$2" || return 1
    _npm_prepare || return 1
    local target="${NPM_VERSION}"
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 0 ]]; then
        if [[ -z "${target}" ]]; then
            target="$(npm view "${NPM_PKG}" version)" || { error "npm: could not read the newest version of ${NPM_PKG}"; return 1; }
        fi
        [[ "$(channel_check "$1" "$2" 2>/dev/null)" != "${target}" ]] || return 0
    fi
    cli_run npm install -g "${NPM_PKG}@${target:-latest}" || return 1
}

# _npm_bump SPEC — print SPEC with the version of the newest release on the registry (`npm view <name> version`).
# A spec without a version is returned as it is.
_npm_bump() {
    local version
    _npm_parse bump "$1" || return 1
    [[ -n "${NPM_VERSION}" ]] || { printf '%s\n' "$1"; return 0; }
    command -v npm >/dev/null 2>&1 || { _npm_prepare || return 1; }
    version="$(npm view "${NPM_PKG}" version)" || {
        error "npm: could not read the newest version of ${NPM_PKG}" >&2
        return 1
    }
    if ! [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
        error "npm: unexpected version for ${NPM_PKG}: $(printf '%q' "${version}")" >&2
        return 1
    fi
    printf '%s@%s%s\n' "${NPM_PKG}" "${version}" "${1#"$(spec_main "$1")"}"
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
