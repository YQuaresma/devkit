#!/usr/bin/env bash
# vendor-script channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<https-url>" optionally followed by ";upgrade=<command>", e.g.
#   "https://omp.sh/install;upgrade=omp update", "https://astral.sh/uv/install.sh;upgrade=uv self update".
# Two more options for installers that have no updater and leave files behind (zed.dev's install.sh):
#   ";reinstall"            --upgrade runs the installer again (same confirm gate) instead of a command
#   ";latest=<https url>"   with reinstall: --upgrade skips the installer when the url's JSON {"version":"X"} names
#                           the version `NAME --version` prints ("{machine}" in the url is `uname -m`)
#   ";remove=~/a,~/b/c"     the paths under $HOME the installer leaves; --uninstall deletes exactly those
#
# Both vendor installers put the binary in ~/.local/bin: omp (see update_omp() in sys-update.sh,
# which this replaces) and uv (docs.astral.sh/uv/reference/installer: "installed in the user
# executable directory", i.e. $XDG_BIN_HOME or ~/.local/bin on Linux). ~/.cargo/bin is not assumed.
#
# Safety: the script is third-party code fetched at HEAD. It is downloaded to a temp file (never
# piped into a shell), its URL and sha256 are shown, and it runs only after an interactive
# confirm. Without a tty the channel refuses unless CLI_ASSUME_YES=1 (exactly that string).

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

channel_installed() {
    local PATH="${HOME}/.local/bin:${PATH}"
    command -v "$1" >/dev/null 2>&1 || [[ -x "${HOME}/.local/bin/$1" ]]
}

channel_install() {
    local name="$1" tmp hash out assume=0
    _vendor_script_valid "${name}" "$2" || return 1

    # A dry run downloads and runs nothing, so it needs no confirm and no terminal.
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${VS_URL}" -o "<temp file>" || return 1
        cli_run sh "<temp file>" || return 1
        return 0
    fi

    if [[ "${CLI_ASSUME_YES:-0}" == "1" ]]; then
        assume=1
    elif [[ ! -t 0 ]]; then
        cli_say error "${name}" "" "Refusing to run the installer without a terminal to confirm it"
        warning "Re-run interactively, or set CLI_ASSUME_YES=1 to accept the unreviewed script at ${VS_URL}."
        return 1
    fi

    if [[ "${assume}" -eq 0 ]]; then cli_say warning "${name}" "" "${VS_URL} is third-party code fetched at HEAD"; fi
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
    # One row when CLI_ASSUME_YES=1 (nobody is deciding, so the evidence is a record); the URL and hash as separate
    # lines when you are about to answer the confirm.
    if [[ "${assume}" -eq 1 ]]; then
        cli_say warning "${name}" "" "Running unreviewed ${VS_URL} (sha256 ${hash}, CLI_ASSUME_YES=1)"
    else
        info "URL:    ${VS_URL}"
        info "sha256: ${hash}"
        if ! confirm "Run this script with sh?"; then
            rm -f "${tmp}"
            cli_say warning "${name}" "" "Declined: the installer was not run"
            return 1
        fi
    fi

    # The installer's own chatter (curl's progress meter, "Downloading ... latest") is shown only when it fails; the
    # row's line afterwards says what was installed.
    if ! out="$(sh "${tmp}" 2>&1)"; then
        printf '%s\n' "${out}" >&2
        rm -f "${tmp}"
        cli_say error "${name}" "" "The installer failed"
        return 1
    fi
    rm -f "${tmp}"
}

# _vendor_script_current NAME SPEC — with latest=<https url>: succeed when that url's JSON {"version":"X"} names the
# version NAME --version already prints (as a whole word), so a reinstall would change nothing. Fails, meaning "run
# the installer", when there is no latest= option or on any doubt: no answer from the url, an odd version string,
# or a tool that does not print it.
_vendor_script_current() {
    local url json latest have
    url="$(spec_opt "$2" latest)" || return 1
    url="${url//\{machine\}/$(uname -m)}"
    if ! [[ "${url}" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/?\&=%-]*)?$ ]]; then
        warning "vendor-script: ignoring an invalid latest= url: $(printf '%q' "${url}")"
        return 1
    fi
    json="$(curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --max-time 20 "${url}" 2>/dev/null)" || return 1
    latest="$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' <<<"${json}" | sed -n 1p)"
    [[ "${latest}" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]] || return 1
    have="$("$1" --version 2>/dev/null)" || return 1
    have="${have%%$'\n'*}"
    [[ " ${have} " == *" ${latest} "* ]]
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
# on a path that is not a plain ~/... path (no "..", no spaces or globs).
_vendor_script_paths() {
    local list path
    list="$(spec_opt "$1" remove)" || return 0
    while IFS= read -r path; do
        if ! [[ "${path}" =~ ^~/[A-Za-z0-9._/-]+$ && "${path}" != *..* ]]; then
            error "vendor-script: invalid remove= path: $(printf '%q' "${path}")"
            return 1
        fi
        printf '%s\n' "${HOME}/${path#\~/}"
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
