#!/usr/bin/env bash
# brew channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: the arguments after `brew install`, optionally followed by ";" options, e.g.
#   "git", "--cask codex", "--cask stablyai/orca/orca;tap-ref=<40 hex>".
# A package from a third-party tap (owner/tap/name) may carry tap-ref=<commit sha>: the tap's owner controls the
# formula or cask, including its download url and checksum. With it, install and upgrade first check the tap out at that
# commit (detached, `brew tap` then fetch and checkout) and run brew with HOMEBREW_NO_AUTO_UPDATE=1, because a
# `brew update` moves every tap back to its default branch. The pin holds for what this channel installs; a later
# `brew update` (a system update's brew stage) unpins the tap until the channel's next install or upgrade, so a plain
# `brew upgrade` outside this channel would use the tap's HEAD. `run-manifest.sh --cli --bump` moves tap-ref= to the tip
# of the tap repository (_brew_bump). Without tap-ref= the package follows Homebrew. Homebrew's own taps (core, cask)
# cannot be pinned this way; tap-ref= on such a package is refused.

# _brew_parse SPEC — set BREW_PKG, BREW_KIND (--cask or --formula), BREW_TAP (owner/tap for a third-party tap, else
# empty) and BREW_TAP_REF (the pinned commit, empty without tap-ref=) from SPEC.
_brew_parse() {
    local main
    main="$(spec_main "$1")"
    BREW_TAP=""
    BREW_TAP_REF="$(spec_opt "$1" tap-ref)" || BREW_TAP_REF=""
    if [[ "${main}" == "--cask "* ]]; then
        BREW_KIND="--cask"
        BREW_PKG="${main#--cask }"
    else
        BREW_KIND="--formula"
        BREW_PKG="${main}"
    fi
    # A tap formula is listed by its short name.
    BREW_SHORT="${BREW_PKG##*/}"
    if [[ "${BREW_PKG}" =~ ^([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/[A-Za-z0-9._-]+$ ]]; then BREW_TAP="${BASH_REMATCH[1]}"; fi
    if [[ "${BREW_TAP}" == [Hh]omebrew/* ]]; then BREW_TAP=""; fi
}

# _brew_pin_tap SPEC — with tap-ref=: check the third-party tap out at the pinned commit BREW_TAP_REF and stop brew
# from updating it behind our back. Without tap-ref= do nothing. Fails on an invalid tap-ref=, on one for a package
# that is not from a third-party tap, or unless the tap's HEAD is that commit afterwards.
_brew_pin_tap() {
    local dir head
    spec_opt "$1" tap-ref >/dev/null || return 0
    if [[ -z "${BREW_TAP}" ]]; then
        error "brew: tap-ref= only applies to a third-party tap, not ${BREW_PKG}"
        return 1
    fi
    if ! [[ "${BREW_TAP_REF}" =~ ^[0-9a-f]{40}$ ]]; then
        error "brew: tap-ref= for ${BREW_PKG} must be a 40-hex commit sha"
        return 1
    fi
    export HOMEBREW_NO_AUTO_UPDATE=1
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run brew tap "${BREW_TAP}" || return 1
        cli_run git -C "<${BREW_TAP} tap>" fetch --quiet origin "${BREW_TAP_REF}" || return 1
        cli_run git -C "<${BREW_TAP} tap>" checkout --quiet --detach "${BREW_TAP_REF}" || return 1
        return 0
    fi
    brew tap "${BREW_TAP}" >/dev/null || return 1
    dir="$(brew --repo "${BREW_TAP}")" || return 1
    head="$(git -C "${dir}" rev-parse HEAD 2>/dev/null)" || head=""
    if [[ "${head}" != "${BREW_TAP_REF}" ]]; then
        git -C "${dir}" fetch --quiet origin "${BREW_TAP_REF}" || return 1
        git -C "${dir}" checkout --quiet --detach "${BREW_TAP_REF}" || return 1
        head="$(git -C "${dir}" rev-parse HEAD)" || return 1
    fi
    if [[ "${head}" != "${BREW_TAP_REF}" ]]; then
        error "brew: the ${BREW_TAP} tap is at ${head}, not the pinned ${BREW_TAP_REF}"
        return 1
    fi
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
    _brew_pin_tap "$2" || return 1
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
    _brew_pin_tap "$2" || return 1
    local -a args=(upgrade)
    [[ "${BREW_KIND}" == "--cask" ]] && args+=(--cask)
    args+=("${BREW_PKG}")
    if [[ "${MANAGE_DRY_RUN}" -eq 1 ]]; then
        cli_run brew "${args[@]}"
        return
    fi
    # Only outdated packages need brew: `brew upgrade` on an up-to-date one is a slow no-op.
    local outdated
    # A pinned tap was just moved to its commit: the run's cached outdated list may predate that.
    if [[ -n "${BREW_TAP_REF}" ]]; then
        outdated="$(brew outdated "${BREW_KIND}" --quiet)" || return 1
    else
        outdated="$(_brew_cached "outdated${BREW_KIND}" brew outdated "${BREW_KIND}" --quiet)" || return 1
    fi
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

# _brew_bump SPEC — print SPEC with tap-ref= set to the tip of the third-party tap's repository
# (https://github.com/<owner>/homebrew-<tap>, `git ls-remote ... HEAD`); a Homebrew-core row has no pin and is
# returned as it is, as is a spec without tap-ref=.
_brew_bump() {
    local spec="$1" sha
    _brew_parse "${spec}"
    if [[ -z "${BREW_TAP}" || -z "${BREW_TAP_REF}" ]]; then
        printf '%s\n' "${spec}"
        return 0
    fi
    sha="$(git ls-remote -- "https://github.com/${BREW_TAP%%/*}/homebrew-${BREW_TAP##*/}" HEAD | awk 'NR == 1 { print $1 }')" || return 1
    if ! [[ "${sha}" =~ ^[0-9a-f]{40}$ ]]; then
        error "brew: could not read HEAD of the ${BREW_TAP} tap" >&2
        return 1
    fi
    spec_set "${spec}" tap-ref "${sha}"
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
