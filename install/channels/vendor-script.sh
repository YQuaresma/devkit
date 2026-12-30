#!/usr/bin/env bash
# vendor-script channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<https-url>;sha256=<hex>", optionally followed by ";upgrade=<command>", e.g.
#   "https://astral.sh/uv/install.sh;sha256=<hex>;upgrade=uv self update".
# sha256= pins the installer script: it is required, and a script that hashes differently is refused (there is no
# override, CLI_ASSUME_YES included). `run-manifest.sh --gui --bump` re-fetches the script and rewrites the pin
# (_vendor_script_bump), so a changed script shows up as a manifest diff.
# More options for installers that have no updater and leave files behind (zed.dev's install.sh):
#   ";reinstall"            --upgrade runs the installer again (same confirm gate) instead of a command, unless
#                           `NAME --version` already names tag= (as a whole word, a leading "v" ignored)
#   ";remove=~/a,~/b/c"     the paths under $HOME the installer leaves; --uninstall deletes exactly those
#   A script that downloads "latest" by itself is pinned through its payload instead, when the installer can be
#   pointed at a local file (zed's install.sh reads $ZED_BUNDLE_PATH):
#   ";bundle=<https url>"   the payload; "{tag}" is tag=, "{machine}" is `uname -m`. It is downloaded here and
#                           verified against sha256-amd64= / sha256-arm64= before the script sees it
#   ";bundle-env=<VAR>"     the environment variable that carries the payload's path to the script
#   ";tag=<tag>"            the pinned release of the payload (--bump moves it, with the sha256-* of the payload)
#
# Safety: the script is third-party code, pinned by hash. It is downloaded to a temp file (never piped into a
# shell), checked against the pin, its URL and sha256 are shown, and it runs only after an interactive confirm.
# Without a tty the channel refuses unless CLI_ASSUME_YES=1 (exactly that string) accepts the confirm; the hash
# check is never skipped.

# shellcheck source=_download.sh
source "$(dirname "${BASH_SOURCE[0]}")/_download.sh"

# _vendor_script_valid NAME SPEC — validate NAME and the URL; set VS_URL.
_vendor_script_valid() {
    local name="$1" spec="$2"
    local re_name='^[A-Za-z0-9][A-Za-z0-9._-]*$'
    local re_url='^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/-]*)?$'
    if ! [[ "${name}" =~ ${re_name} ]]; then
        error "vendor-script: invalid name: $(printf '%q' "${name}")"
        return 1
    fi
    VS_URL="$(spec_main "${spec}")"
    if ! [[ "${VS_URL}" =~ ${re_url} ]]; then
        error "vendor-script: the spec must be an https URL, got: $(printf '%q' "${VS_URL}")"
        return 1
    fi
}

# _vendor_script_pins SPEC — set VS_SHA (the script's pin) and, for a bundle= row, VS_BUNDLE_URL, VS_BUNDLE_ENV and
# VS_BUNDLE_SHA (this machine's); fail without a pin. VS_BUNDLE_URL stays empty for a row without bundle=.
_vendor_script_pins() {
    local spec="$1" url tag arch
    VS_BUNDLE_URL="" VS_BUNDLE_ENV="" VS_BUNDLE_SHA=""
    VS_SHA="$(_dl_pin "${spec}" sha256 "sha256 of the installer script" "${DL_RE_SHA256}")" || return 1
    url="$(spec_opt "${spec}" bundle)" || return 0
    VS_BUNDLE_ENV="$(_dl_pin "${spec}" bundle-env "bundle environment variable" '^[A-Z][A-Z0-9_]*$')" || return 1
    tag="$(_dl_pin "${spec}" tag "release tag" "${DL_RE_TAG}")" || return 1
    arch="$(_dl_arch)" || return 1
    VS_BUNDLE_SHA="$(_dl_pin "${spec}" "sha256-${arch}" "sha256 of the ${arch} bundle" "${DL_RE_SHA256}")" || return 1
    url="${url//\{tag\}/${tag}}"
    url="${url//\{machine\}/$(uname -m)}"
    _dl_valid "bundle url" "${url}" '^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/+-]+$' || return 1
    VS_BUNDLE_URL="${url}"
}

channel_installed() {
    local PATH="${HOME}/.local/bin:${PATH}"
    command -v "$1" >/dev/null 2>&1 || [[ -x "${HOME}/.local/bin/$1" ]]
}

channel_install() {
    local name="$1" tmp bundle="" hash out assume=0
    _vendor_script_valid "${name}" "$2" || return 1
    _vendor_script_pins "$2" || return 1

    # A dry run downloads and runs nothing, so it needs no confirm and no terminal.
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        if [[ -n "${VS_BUNDLE_URL}" ]]; then
            cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${VS_BUNDLE_URL}" -o "<bundle>" || return 1
        fi
        cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${VS_URL}" -o "<temp file>" || return 1
        if [[ -n "${VS_BUNDLE_URL}" ]]; then
            cli_run env "${VS_BUNDLE_ENV}=<bundle>" sh "<temp file>" || return 1
        else
            cli_run sh "<temp file>" || return 1
        fi
        return 0
    fi

    if [[ "${CLI_ASSUME_YES:-0}" == "1" ]]; then
        assume=1
    elif [[ ! -t 0 ]]; then
        cli_say error "${name}" "" "Refusing to run the installer without a terminal to confirm it"
        warning "Re-run interactively, or set CLI_ASSUME_YES=1 to accept the pinned script at ${VS_URL}."
        return 1
    fi

    tmp="$(mktemp "${TMPDIR:-/tmp}/vendor-script.XXXXXX")" || { error "Cannot create a temp file."; return 1; }
    # Explicit rm on every exit path, not `trap ... RETURN`: a RETURN trap outlives the
    # function and re-fires (fatal under set -u) when the caller returns.
    if ! curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${VS_URL}" -o "${tmp}"; then
        rm -f "${tmp}"
        cli_say error "${name}" "" "Failed to download ${VS_URL}"
        return 1
    fi
    if ! hash="$(_dl_sha256 "${tmp}")"; then
        rm -f "${tmp}"
        cli_say error "${name}" "" "Failed to hash the downloaded script"
        return 1
    fi
    if ! _dl_verify "${tmp}" "${VS_SHA}" "${VS_URL}"; then
        rm -f "${tmp}"
        cli_say error "${name}" "" "The installer script is not the pinned one; refusing to run it (see --bump)"
        return 1
    fi
    if [[ -n "${VS_BUNDLE_URL}" ]]; then
        bundle="$(mktemp "${TMPDIR:-/tmp}/vendor-script.XXXXXX")" || { rm -f "${tmp}"; error "Cannot create a temp file."; return 1; }
        if ! curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${VS_BUNDLE_URL}" -o "${bundle}"; then
            rm -f "${tmp}" "${bundle}"
            cli_say error "${name}" "" "Failed to download ${VS_BUNDLE_URL}"
            return 1
        fi
        if ! _dl_verify "${bundle}" "${VS_BUNDLE_SHA}" "${VS_BUNDLE_URL}"; then
            rm -f "${tmp}" "${bundle}"
            cli_say error "${name}" "" "The payload is not the pinned one; refusing to install it (see --bump)"
            return 1
        fi
    fi
    # One row when CLI_ASSUME_YES=1 (nobody is deciding, so the evidence is a record); the URL and hash as separate
    # lines when you are about to answer the confirm.
    if [[ "${assume}" -eq 1 ]]; then
        cli_say warning "${name}" "" "Running ${VS_URL} (pinned sha256 ${hash}, CLI_ASSUME_YES=1)"
    else
        info "URL:    ${VS_URL}"
        info "sha256: ${hash} (the pinned one)"
        if ! confirm "Run this script with sh?"; then
            rm -f "${tmp}" ${bundle:+"${bundle}"}
            cli_say warning "${name}" "" "Declined: the installer was not run"
            return 1
        fi
    fi

    # The installer's own chatter (curl's progress meter, "Downloading ... latest") is shown only when it fails; the
    # row's line afterwards says what was installed.
    if [[ -n "${bundle}" ]]; then
        out="$(env "${VS_BUNDLE_ENV}=${bundle}" sh "${tmp}" 2>&1)" || {
            printf '%s\n' "${out}" >&2
            rm -f "${tmp}" "${bundle}"
            cli_say error "${name}" "" "The installer failed"
            return 1
        }
    elif ! out="$(sh "${tmp}" 2>&1)"; then
        printf '%s\n' "${out}" >&2
        rm -f "${tmp}"
        cli_say error "${name}" "" "The installer failed"
        return 1
    fi
    rm -f "${tmp}" ${bundle:+"${bundle}"}
}

# _vendor_script_current NAME SPEC — with tag=<tag>: succeed when the first line of `NAME --version` names that release
# (as a whole word, a leading "v" ignored), so a reinstall would change nothing. Fails, meaning "run the installer",
# on any doubt: no tag=, an odd tag, or a tool that does not print its version.
_vendor_script_current() {
    local tag have
    tag="$(spec_opt "$2" tag)" || return 1
    [[ "${tag}" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || return 1
    have="$("$1" --version 2>/dev/null)" || return 1
    have="${have%%$'\n'*}"
    [[ " ${have} " == *" ${tag} "* || " ${have} " == *" ${tag#v} "* ]]
}

channel_upgrade() {
    local name="$1" cmd out
    local PATH="${HOME}/.local/bin:${PATH}"
    local -a words
    _vendor_script_valid "${name}" "$2" || return 1
    cmd="$(spec_opt "$2" upgrade)" || cmd=""
    if [[ -z "${cmd}" ]]; then
        if spec_opt "$2" reinstall >/dev/null; then
            if _vendor_script_current "${name}" "$2"; then return 0; fi
            channel_install "${name}" "$2" || return 1
            return 0
        fi
        cli_say info "${name}" "" "No updater; re-run the installer from a clean state to change it"
        return 0
    fi
    if ! [[ "${cmd}" =~ ^[A-Za-z0-9._-]+(\ [A-Za-z0-9._/=-]+)*$ ]]; then
        error "vendor-script: invalid upgrade command: $(printf '%q' "${cmd}")"
        return 1
    fi
    read -r -a words <<<"${cmd}"
    if [[ "${words[0]}" != "${name}" ]]; then
        error "vendor-script: the upgrade command must start with ${name}, got: ${words[0]}"
        return 1
    fi
    # The row's own line afterwards says what changed ("old -> new" or "(latest)"), so the updater's own chatter
    # ("already on version", "Already up to date") is shown only when it fails.
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run "${words[@]}"
        return
    fi
    out="$("${words[@]}" 2>&1)" || { printf '%s\n' "${out}" >&2; return 1; }
}

# _vendor_script_paths SPEC — print the remove= paths of SPEC one per line with "~" expanded to $HOME; fail
# on a path that is not a plain ~/... path (no "..", no spaces or globs, no empty or "." segment, no trailing "/") or
# that would expand to $HOME itself: `rm -rf "$HOME//"` removes the whole home directory.
_vendor_script_paths() {
    local list path expanded
    list="$(spec_opt "$1" remove)" || return 0
    while IFS= read -r path; do
        if ! [[ "${path}" =~ ^~/[A-Za-z0-9._/-]+$ && "${path}" != *..* && "${path}" != *//* && "${path}" != */ \
            && "${path}" != */. && "${path}" != */./* ]]; then
            error "vendor-script: invalid remove= path: $(printf '%q' "${path}")" >&2
            return 1
        fi
        expanded="${HOME}/${path#\~/}"
        if [[ "${expanded}" == "${HOME}" || "${expanded}" == "${HOME}/" ]]; then
            error "vendor-script: remove= must not be the home directory: $(printf '%q' "${path}")" >&2
            return 1
        fi
        printf '%s\n' "${expanded}"
    done < <(tr ',' '\n' <<<"${list}")
}

# channel_uninstall NAME SPEC — with remove= delete exactly the paths the installer leaves (returns 10, "skipped",
# when none of them exists, e.g. a copy of the tool that came from elsewhere); without it the channel cannot undo
# the vendor's script.
channel_uninstall() {
    local path paths found=0
    if ! spec_opt "$2" remove >/dev/null; then
        cli_say warning "$1" "" "Installed by its vendor's script; the channel cannot reverse that"
        warning "Use $1's own uninstall step (see the vendor's documentation); skipping."
        return 0
    fi
    _vendor_script_valid "$1" "$2" || return 1
    paths="$(_vendor_script_paths "$2")" || return 1
    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        if [[ -e "${path}" || -L "${path}" ]]; then
            found=1
            cli_run rm -rf "${path}" || return 1
        fi
    done <<<"${paths}"
    if [[ "${found}" -eq 0 ]]; then
        cli_say warning "$1" "" "Not installed (its installer left nothing to remove)"
        return 10
    fi
}

# channel_check NAME SPEC — print the first line of `NAME --version` plus " (<resolved path>)", unless the
# version line already names a path of its own (Zed prints its libexec binary).
channel_check() {
    local out bin PATH="${HOME}/.local/bin:${PATH}"
    bin="$(command -v "$1" 2>/dev/null)" || return 1
    out="$("$1" --version 2>&1)" || return 1
    out="${out%%$'\n'*}"
    # Zed's line carries the build's 40-hex commit sha; it says nothing about the install, so drop it.
    if [[ "${out}" =~ ^(.*[^[:space:]])[[:space:]]+[0-9a-f]{40}[[:space:]]+(.*)$ ]]; then
        out="${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
    fi
    bin="$(readlink -f -- "${bin}" 2>/dev/null || printf '%s' "${bin}")"
    if [[ "${out}" == *" /"* ]]; then printf '%s\n' "${out}"; else printf '%s (%s)\n' "${out}" "${bin}"; fi
}

# _vendor_script_bump SPEC — print SPEC with sha256= set to the hash of the installer script as served now and, for a
# bundle= row (only a GitHub release url, "https://github.com/<owner>/<repo>/releases/download/{tag}/<asset>"), tag= set
# to the latest release and sha256-amd64= / sha256-arm64= to its assets' digests. The script itself is not shown: read
# it from the url before committing the new hash.
_vendor_script_bump() {
    local spec="$1" url tmp hash bundle repo tag arch machine asset digest
    local re_bundle='^https://github\.com/([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/releases/download/\{tag\}/([A-Za-z0-9._+{}-]+)$'
    url="$(spec_main "${spec}")"
    _vendor_script_valid bump "${spec}" || return 1
    tmp="$(mktemp "${TMPDIR:-/tmp}/vendor-script.XXXXXX")" || return 1
    if ! _dl_https "${url}" "${tmp}"; then
        rm -f "${tmp}"
        error "Failed to download ${url}" >&2
        return 1
    fi
    hash="$(_dl_sha256 "${tmp}")" || { rm -f "${tmp}"; return 1; }
    rm -f "${tmp}"
    spec="$(spec_set "${spec}" sha256 "${hash}")"
    if bundle="$(spec_opt "${spec}" bundle)"; then
        if ! [[ "${bundle}" =~ ${re_bundle} ]]; then
            error "vendor-script: --bump reads the bundle's digests from GitHub releases only, got: ${bundle}" >&2
            return 1
        fi
        repo="${BASH_REMATCH[1]}"
        asset="${BASH_REMATCH[2]}"
        tag="$(_dl_latest_tag "${repo}")" || return 1
        spec="$(spec_set "${spec}" tag "${tag}")"
        for arch in amd64 arm64; do
            case "${arch}" in amd64) machine=x86_64 ;; *) machine=aarch64 ;; esac
            digest="$(_dl_digest "${repo}" "${tag}" "${asset//\{machine\}/${machine}}")" || return 1
            spec="$(spec_set "${spec}" "sha256-${arch}" "${digest}")"
        done
    fi
    printf '%s\n' "${spec}"
}
