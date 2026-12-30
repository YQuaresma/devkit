#!/usr/bin/env bash
# Shared download, verify and unpack helpers for the github-release, download-zip, apt (downloaded .deb) and
# app-tarball channels. Sourced by those channel files (never executed); not a channel
# itself (the leading "_" keeps it out of any channel-name list). Needs error/info from functions.sh and
# spec_opt/cli_run from run-manifest.sh. Errors go to stderr so they survive $(...).

# _dl_valid LABEL VALUE ERE — return 1 with an error unless VALUE matches the POSIX ERE.
_dl_valid() {
    if [[ "$2" =~ $3 ]]; then return 0; fi
    error "Invalid $1: $(printf '%q' "$2")" >&2
    return 1
}

# _dl_arch — print amd64 or arm64 for this machine; fail on anything else.
_dl_arch() {
    local machine
    machine="$(uname -m)" || return 1
    case "${machine}" in
        x86_64) printf 'amd64\n' ;;
        aarch64 | arm64) printf 'arm64\n' ;;
        *)
            error "Unsupported architecture: ${machine}" >&2
            return 1
            ;;
    esac
}

# _dl_latest_tag OWNER/REPO — print the tag of the latest release.
_dl_latest_tag() {
    local tag
    tag="$(gh api "repos/$1/releases/latest" --jq .tag_name)" || {
        error "Could not resolve the latest release of $1" >&2
        return 1
    }
    _dl_valid "release tag" "${tag}" '^[A-Za-z0-9][A-Za-z0-9._+-]*$' || return 1
    printf '%s\n' "${tag}"
}

# _dl_url OWNER/REPO TAG ASSET — the release download URL.
_dl_url() { printf 'https://github.com/%s/releases/download/%s/%s\n' "$1" "$2" "$3"; }

# _dl_digest OWNER/REPO TAG ASSET — print the sha256 (hex) the release API reports for ASSET of release TAG (the
# tag's own release, never "latest", so a release published meanwhile cannot change the answer); fail when the asset
# has no digest. Used by --bump to fill the pin; installs verify against the pin in the manifest.
_dl_digest() {
    local digest
    _dl_valid "release tag" "$2" '^[A-Za-z0-9][A-Za-z0-9._+-]*$' || return 1
    _dl_valid "asset name" "$3" '^[A-Za-z0-9][A-Za-z0-9._+-]*$' || return 1
    digest="$(gh api "repos/$1/releases/tags/$2" --jq ".assets[] | select(.name == \"$3\") | .digest")" || {
        error "Could not read the assets of release $2 of $1" >&2
        return 1
    }
    if [[ ! "${digest}" =~ ^sha256:[0-9a-fA-F]{64}$ ]]; then
        error "No sha256 digest published for $3 in $1 $2" >&2
        return 1
    fi
    printf '%s\n' "${digest#sha256:}" | tr 'A-F' 'a-f'
}

# _dl_pin SPEC KEY LABEL ERE — print the value of the pin KEY of SPEC; fail with an error naming LABEL when the
# option is missing or does not match ERE. Every pinned channel refuses to download without its pins.
_dl_pin() {
    local value
    value="$(spec_opt "$1" "$2")" || value=""
    if [[ -z "${value}" ]]; then
        error "The spec has no pinned $3 ($2=); run run-manifest.sh --cli --bump to fill it in" >&2
        return 1
    fi
    _dl_valid "$3" "${value}" "$4" || return 1
    printf '%s\n' "${value}"
}

# Patterns of the pinned values (used by the channels that source this file).
# shellcheck disable=SC2034
DL_RE_SHA256='^[0-9a-f]{64}$'
# shellcheck disable=SC2034
DL_RE_TAG='^[A-Za-z0-9][A-Za-z0-9._+-]*$'

# _dl_sha256 FILE — print the sha256 (hex) of FILE with whichever tool the userland has.
_dl_sha256() {
    local out
    if command -v sha256sum >/dev/null 2>&1; then
        out="$(sha256sum "$1")" || return 1
    elif command -v shasum >/dev/null 2>&1; then
        out="$(shasum -a 256 "$1")" || return 1
    else
        error "Neither sha256sum nor shasum is available" >&2
        return 1
    fi
    printf '%s\n' "${out%% *}" | tr 'A-F' 'a-f'
}

# _dl_verify FILE WANT LABEL — succeed when the sha256 of FILE equals WANT (hex); otherwise print the mismatch
# (LABEL names what was downloaded) and fail. The one place every channel compares a checksum.
_dl_verify() {
    local got
    got="$(_dl_sha256 "$1")" || return 1
    if [[ "${got}" != "$2" ]]; then
        error "$3 checksum mismatch — refusing to install." >&2
        error "Expected $2" >&2
        error "Actual   ${got}" >&2
        return 1
    fi
}

# _dl_fetch OWNER/REPO TAG ASSET OUT WANT — download the asset of release TAG to OUT and verify it against the
# sha256 WANT pinned in the manifest; a mismatch is refused, there is no override. The caller removes OUT on failure.
_dl_fetch() {
    local repo="$1" tag="$2" asset="$3" out="$4" want="$5" url
    url="$(_dl_url "${repo}" "${tag}" "${asset}")"
    cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "${out}" "${url}" || {
        error "Download failed: ${url}" >&2
        return 1
    }
    _dl_verify "${out}" "${want}" "${asset}" || return 1
}

# _dl_https URL [OUT] — fetch URL over https only (the scheme is pinned for the request and every
# redirect) into OUT, or to stdout when OUT is omitted. Fails on HTTP errors. A read-only query:
# callers report it with cli_run instead when --dry-run must not touch the network.
_dl_https() {
    if [[ -n "${2:-}" ]]; then
        curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "$2" "$1"
    else
        curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "$1"
    fi
}

# _dl_deb_arch — print the machine's dpkg architecture (amd64, arm64, ...).
_dl_deb_arch() { dpkg --print-architecture; }

# Remote stamps — so an upgrade can skip a download that cannot have changed. A stamp is a short string the vendor's
# server gives for the file at a URL (ETag, Last-Modified and size, or the versioned URL it redirects to); it is stored
# after a successful install and compared on the next upgrade. No stamp known (first run after this was added, or a
# server that gives none) means download as before.

# _dl_stamp_file NAME — where NAME's stored stamp lives (CLI_STAMP_DIR overrides it, for the tests).
_dl_stamp_file() { printf '%s/%s\n' "${CLI_STAMP_DIR:-${XDG_STATE_HOME:-${HOME}/.local/state}/devkit/stamps}" "$1"; }

# _dl_stamp_set NAME STAMP — store STAMP; an empty STAMP forgets the stored one instead.
_dl_stamp_set() {
    local file
    file="$(_dl_stamp_file "$1")"
    if [[ -z "$2" ]]; then rm -f "${file}"; return 0; fi
    mkdir -p "$(dirname "${file}")" && printf '%s\n' "$2" >"${file}"
}

# _dl_stamp_unchanged NAME STAMP — true when STAMP is not empty and equals the stored one.
_dl_stamp_unchanged() {
    local file
    file="$(_dl_stamp_file "$1")"
    [[ -n "$2" && -f "${file}" && "$(<"${file}")" == "$2" ]]
}

# _dl_remote_stamp URL — print URL's stamp, fail when the server gives none. A HEAD request first (ETag, Last-Modified,
# Content-Length of the final response); when that fails, as GitKraken's does, the versioned URL a plain GET redirects
# to. Only https is followed, like every other download here.
_dl_remote_stamp() {
    local head stamp reply e m
    if head="$(curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSIL --max-time 20 -- "$1" 2>/dev/null)"; then
        # the headers of the last response only (a redirect chain prints one block per hop); no gawk-only features
        stamp="$(tr -d '\r' <<<"${head}" | awk '/^HTTP/ { e = ""; m = ""; l = "" }
            tolower($0) ~ /^etag:/ { e = $0 } tolower($0) ~ /^last-modified:/ { m = $0 } tolower($0) ~ /^content-length:/ { l = $0 }
            END { print e "|" m "|" l }')"
        IFS='|' read -r e m _ <<<"${stamp}"
        if [[ -n "${e}${m}" ]]; then
            printf '%s\n' "${stamp}"
            return 0
        fi
    fi
    reply="$(curl --proto '=https' --proto-redir '=https' --tlsv1.2 -sS -o /dev/null --max-time 20 -w '%{http_code} %{redirect_url}' -- "$1" 2>/dev/null)" || return 1
    if [[ "${reply}" =~ ^30[1278]\ (https://[^[:space:]]+)$ ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

# _dl_arch_value NAME SPEC — print the value of the amd64=<v> / arm64=<v> option of SPEC for this machine's
# dpkg architecture; fail with an error naming NAME on any other architecture or when the option is missing.
_dl_arch_value() {
    local arch value=""
    arch="$(_dl_deb_arch)" || return 1
    case "${arch}" in
        amd64 | arm64) value="$(spec_opt "$2" "${arch}")" || value="" ;;
    esac
    if [[ -z "${value}" ]]; then
        error "$1 is only installed here for amd64 and arm64 (this machine: ${arch})." >&2
        return 1
    fi
    printf '%s\n' "${value}"
}

# _dl_prereqs PKG... — apt-install the listed packages that are missing (the download and repo-key steps
# need ca-certificates, curl and gnupg), in one call and only when something is missing.
_dl_prereqs() {
    local pkg missing=()
    for pkg in "$@"; do
        dpkg -s "${pkg}" &>/dev/null || missing+=("${pkg}")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        cli_run fix_apt_hooks || return 1
        cli_run sudo apt-get install -y "${missing[@]}" || return 1
    fi
}

# _dl_extract TARBALL DEST [STRIP] — extract a .tar.gz into DEST (created), dropping STRIP leading path
# components when given.
_dl_extract() {
    cli_run mkdir -p "$2" || return 1
    cli_run tar -xzf "$1" -C "$2" ${3:+--strip-components="$3"} || return 1
}

# _dl_app_remove NAME DIR — undo a tarball install: DIR, ~/.local/bin/NAME and the menu entry
# ~/.local/share/applications/NAME.desktop. Leaves the app's own runtime data alone.
_dl_app_remove() {
    cli_run rm -rf "$2" || return 1
    cli_run rm -f "${HOME}/.local/bin/$1" "${HOME}/.local/share/applications/$1.desktop" || return 1
}
