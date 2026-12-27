#!/usr/bin/env bash
# brew channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: the arguments after `brew install`, optionally followed by ";" options, e.g.
#   "git", "--cask codex", "can1357/tap/omp".

# _brew_parse SPEC — set BREW_PKG and BREW_KIND (--cask or --formula) from SPEC.
_brew_parse() {
    local main
    main="$(spec_main "$1")"
    if [[ "${main}" == "--cask "* ]]; then
        BREW_KIND="--cask"
        BREW_PKG="${main#--cask }"
    else
        BREW_KIND="--formula"
        BREW_PKG="${main}"
    fi
    # A tap formula is listed by its short name.
    BREW_SHORT="${BREW_PKG##*/}"
}

# _brew_cached KEY CMD... — print CMD's output, running it once per run: the first call stores it in
# ${CLI_CACHE_DIR} (set by run-manifest.sh), later calls (other rows, other subshells) reuse it. Every
# brew call costs ~0.6s, so per-row listing made a 19-cask upgrade crawl. No cache dir: runs CMD.
_brew_cached() {
    local key="$1" file
    shift
    if [[ -z "${CLI_CACHE_DIR:-}" ]]; then "$@"; return; fi
    file="${CLI_CACHE_DIR}/brew-${key}"
    if [[ ! -f "${file}" ]]; then
        "$@" >"${file}.tmp" || { rm -f "${file}.tmp"; return 1; }
        mv "${file}.tmp" "${file}"
    fi
    cat "${file}"
}

channel_installed() {
    _brew_parse "$2"
    # Capture first: `grep -q` exiting early SIGPIPEs brew under pipefail (status 141).
    local out
    out="$(_brew_cached "list${BREW_KIND}" brew list "${BREW_KIND}" -1)" || return 1
    grep -qxF "${BREW_SHORT}" <<<"${out}"
}

# channel_foreign NAME SPEC — optional: return 0 when the app is on this machine but not managed by brew
# (a drag-installed cask app, a formula binary from elsewhere). Needs brew's cask metadata and jq/gojq.
channel_foreign() {
    _brew_parse "$2"
    if [[ "${BREW_KIND}" != "--cask" ]]; then
        command -v "${BREW_SHORT}" &>/dev/null
        return
    fi
    local jq app json
    jq="$(command -v gojq || command -v jq)" || return 1
    json="$(brew info --cask --json=v2 "${BREW_PKG}" 2>/dev/null)" || return 1
    while IFS= read -r app; do
        if [[ -e "/Applications/${app}" || -e "${HOME}/Applications/${app}" ]]; then return 0; fi
    done < <("${jq}" -r '.casks[0].artifacts[]? | .app? // empty | .[]? | strings' <<<"${json}")
    return 1
}

channel_install() {
    _brew_parse "$2"
    if [[ "${BREW_KIND}" == "--cask" ]]; then
        cli_run brew install --cask --adopt "${BREW_PKG}" || {
            # Tell "this cask no longer exists" (renamed or removed upstream) apart from a real failure.
            brew info --cask "${BREW_PKG}" &>/dev/null \
                || error "Cask not found in Homebrew: ${BREW_PKG} (renamed or removed upstream?)"
            return 1
        }
    else
        cli_run brew install "${BREW_PKG}"
    fi
}

channel_upgrade() {
    _brew_parse "$2"
    local -a args=(upgrade)
    [[ "${BREW_KIND}" == "--cask" ]] && args+=(--cask)
    args+=("${BREW_PKG}")
    if [[ "${MANAGE_DRY_RUN}" -eq 1 ]]; then
        cli_run brew "${args[@]}"
        return
    fi
    # Only outdated packages need brew: `brew upgrade` on an up-to-date one is a slow no-op.
    local outdated
    outdated="$(_brew_cached "outdated${BREW_KIND}" brew outdated "${BREW_KIND}" --quiet)" || return 1
    grep -qxF -e "${BREW_PKG}" -e "${BREW_SHORT}" <<<"${outdated}" || return 0
    # Real upgrade: show brew's output (download progress, a sudo password prompt for pkg casks).
    info "Upgrading ${BREW_PKG}..."
    brew "${args[@]}" || return 1
    # The cached version listing is stale now.
    [[ -z "${CLI_CACHE_DIR:-}" ]] || rm -f "${CLI_CACHE_DIR}"/brew-versions*
}

channel_uninstall() {
    _brew_parse "$2"
    if [[ "${BREW_KIND}" == "--cask" ]]; then
        cli_run brew uninstall --cask "${BREW_PKG}"
    else
        cli_run brew uninstall "${BREW_PKG}"
    fi
}

# channel_check NAME SPEC — print the installed version; fail if the package is missing.
channel_check() {
    local out
    _brew_parse "$2"
    out="$(_brew_cached "versions${BREW_KIND}" brew list "${BREW_KIND}" --versions)" || return 1
    out="$(awk -v n="${BREW_SHORT}" '$1 == n { print; exit }' <<<"${out}")"
    [[ -n "${out}" ]] || return 1
    out="${out#* }"
    # A cask version can carry a build id after a comma ("4.4212.0,cbfe3c5…"); show the version only.
    printf '%s\n' "${out%%,*}"
}
