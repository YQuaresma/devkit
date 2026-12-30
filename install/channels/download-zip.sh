#!/usr/bin/env bash
# download-zip channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<owner/repo>;tag=<tag>;asset=<file>;sha256=<hex>;dest=<dir>" — a release zip unpacked into dest (a leading "~" is
# $HOME). The release is pinned: install and upgrade fetch exactly <tag> and refuse a zip whose sha256 is not the pinned
# one, or that holds a symlink entry or an unsafe path; `run-manifest.sh --cli --bump` moves the pins (_download_zip_bump).
# The files it creates are listed in ~/.local/state/run-manifest/<NAME>.files so uninstall removes
# exactly those; the installed release tag is kept in <NAME>.version. No sudo.

# shellcheck source=_download.sh
source "$(dirname "${BASH_SOURCE[0]}")/_download.sh"

# _dz_parse NAME SPEC — set DZ_NAME, DZ_REPO, DZ_ASSET, DZ_DEST, DZ_FILES and DZ_VERSION.
_dz_parse() {
    local dest state
    DZ_NAME="$1"
    _dl_valid "tool name" "${DZ_NAME}" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
    DZ_REPO="$(spec_main "$2")"
    _dl_valid "repository" "${DZ_REPO}" '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || return 1
    DZ_ASSET="$(spec_opt "$2" asset)" || {
        error "No asset= in the spec" >&2
        return 1
    }
    _dl_valid "asset name" "${DZ_ASSET}" '^[A-Za-z0-9][A-Za-z0-9._+-]*\.zip$' || return 1
    dest="$(spec_opt "$2" dest)" || {
        error "No dest= in the spec" >&2
        return 1
    }
    case "${dest}" in
        \~) dest="${HOME}" ;;
        \~/*) dest="${HOME}/${dest#\~/}" ;;
    esac
    _dl_valid "dest" "${dest}" '^/[A-Za-z0-9._/+ -]+$' || return 1
    if [[ "${dest}" == *..* ]]; then
        error "Invalid dest: ${dest}" >&2
        return 1
    fi
    DZ_DEST="${dest%/}"
    state="${HOME}/.local/state/run-manifest"
    DZ_STATE="${state}"
    DZ_FILES="${state}/${DZ_NAME}.files"
    DZ_VERSION="${state}/${DZ_NAME}.version"
}

# _dz_fc_cache — refresh the font cache for the destination when fc-cache exists.
_dz_fc_cache() {
    if command -v fc-cache >/dev/null 2>&1; then
        cli_run fc-cache -f "${DZ_DEST}" || return 1
    fi
}

# _dz_pins SPEC — set DZ_TAG and DZ_SHA from the spec's pins; fail without them.
_dz_pins() {
    DZ_TAG="$(_dl_pin "$1" tag "release tag" "${DL_RE_TAG}")" || return 1
    DZ_SHA="$(_dl_pin "$1" sha256 "sha256 of the zip" "${DL_RE_SHA256}")" || return 1
}

# _dz_build TAG ZIP LIST NEW — fetch and verify the zip, unpack it, record created files and the tag.
# LIST and NEW are temp files owned by the caller.
_dz_build() {
    local tag="$1" zip="$2" list="$3" new="$4" entry modes
    _dl_fetch "${DZ_REPO}" "${tag}" "${DZ_ASSET}" "${zip}" "${DZ_SHA}" || return 1
    unzip -Z1 "${zip}" >"${list}" || {
        error "Not a readable zip: ${DZ_ASSET}" >&2
        return 1
    }
    # A symlink entry could later be written through by an `unzip -o`: the zipinfo mode column of one starts with "l".
    modes="$(unzip -Z "${zip}")" || {
        error "Not a readable zip: ${DZ_ASSET}" >&2
        return 1
    }
    if grep -q '^l' <<<"${modes}"; then
        error "${DZ_ASSET} holds a symbolic link; refusing to unpack it" >&2
        return 1
    fi
    # Record what this run creates: files that are new, or that an earlier run already owned.
    while IFS= read -r entry; do
        [[ -n "${entry}" && "${entry}" != */ ]] || continue
        if [[ "${entry}" == /* || "${entry}" == ..* || "${entry}" == *"/.."* ]]; then
            error "Unsafe path in ${DZ_ASSET}: ${entry}" >&2
            return 1
        fi
        if [[ ! -e "${DZ_DEST}/${entry}" ]] || { [[ -f "${DZ_FILES}" ]] && grep -qxF "${DZ_DEST}/${entry}" "${DZ_FILES}"; }; then
            printf '%s\n' "${DZ_DEST}/${entry}" >>"${new}"
        fi
    done <"${list}"
    cli_run mkdir -p "${DZ_DEST}" "${DZ_STATE}" || return 1
    cli_run unzip -o -q "${zip}" -d "${DZ_DEST}" || return 1
    {
        if [[ -f "${DZ_FILES}" ]]; then cat "${DZ_FILES}"; fi
        cat "${new}"
    } | sort -u >"${DZ_FILES}.tmp" || return 1
    cli_run mv -f "${DZ_FILES}.tmp" "${DZ_FILES}" || return 1
    printf '%s\n' "${tag}" >"${DZ_VERSION}" || return 1
    _dz_fc_cache || return 1
}

# _dz_install TAG — install release TAG.
_dz_install() {
    local tag="$1" zip="" list="" new="" rc=1
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "${DZ_ASSET}" \
            "$(_dl_url "${DZ_REPO}" "${tag}" "${DZ_ASSET}")"
        cli_run unzip -o -q "${DZ_ASSET}" -d "${DZ_DEST}"
        _dz_fc_cache
        return 0
    fi
    zip="$(mktemp "${TMPDIR:-/tmp}/${DZ_NAME}.XXXXXX")" || return 1
    list="$(mktemp "${TMPDIR:-/tmp}/${DZ_NAME}.XXXXXX")" || { rm -f "${zip}"; return 1; }
    new="$(mktemp "${TMPDIR:-/tmp}/${DZ_NAME}.XXXXXX")" || { rm -f "${zip}" "${list}"; return 1; }
    if _dz_build "${tag}" "${zip}" "${list}" "${new}"; then rc=0; fi
    rm -f "${zip}" "${list}" "${new}" "${DZ_FILES}.tmp"
    return "${rc}"
}

channel_installed() {
    _dz_parse "$1" "$2" || return 1
    [[ -f "${DZ_FILES}" ]]
}

channel_install() {
    _dz_parse "$1" "$2" || return 1
    _dz_pins "$2" || return 1
    _dz_install "${DZ_TAG}"
}

# channel_upgrade NAME SPEC — install the pinned release unless it is the installed one; never beyond the pin.
channel_upgrade() {
    _dz_parse "$1" "$2" || return 1
    _dz_pins "$2" || return 1
    if [[ -f "${DZ_FILES}" && -f "${DZ_VERSION}" && "$(<"${DZ_VERSION}")" == "${DZ_TAG}" ]]; then
        return 0
    fi
    _dz_install "${DZ_TAG}"
}

# _download_zip_bump SPEC — print SPEC with tag= set to the latest release and sha256= to the zip's digest in that
# release's own asset list; fails, printing nothing, when either cannot be read.
_download_zip_bump() {
    local spec="$1" repo tag asset digest
    repo="$(spec_main "${spec}")"
    _dl_valid "repository" "${repo}" '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || return 1
    asset="$(spec_opt "${spec}" asset)" || {
        error "No asset= in the spec" >&2
        return 1
    }
    tag="$(_dl_latest_tag "${repo}")" || return 1
    digest="$(_dl_digest "${repo}" "${tag}" "${asset}")" || return 1
    spec="$(spec_set "${spec}" tag "${tag}")"
    spec_set "${spec}" sha256 "${digest}"
}

# channel_uninstall NAME SPEC — remove exactly the recorded files (never outside dest), then refresh fc-cache.
channel_uninstall() {
    local path
    _dz_parse "$1" "$2" || return 1
    if [[ ! -f "${DZ_FILES}" ]]; then return 0; fi
    while IFS= read -r path; do
        [[ -n "${path}" ]] || continue
        if [[ "${path}" != "${DZ_DEST}/"* || "${path}" == *..* ]]; then
            warning "Skipping ${path}: outside ${DZ_DEST}"
            continue
        fi
        cli_run rm -f "${path}" || return 1
    done <"${DZ_FILES}"
    cli_run rm -f "${DZ_FILES}" "${DZ_VERSION}" || return 1
    _dz_fc_cache || return 1
}

# channel_check NAME SPEC — print the installed release tag, plus " (latest <tag>)" when gh answers.
channel_check() {
    local version latest
    channel_installed "$1" "$2" || return 1
    version="unknown"
    if [[ -f "${DZ_VERSION}" ]]; then version="$(<"${DZ_VERSION}")"; fi
    printf '%s (%s)' "${version}" "${DZ_DEST}"
    if latest="$(_dl_latest_tag "${DZ_REPO}" 2>/dev/null)"; then
        printf ' (latest %s)' "${latest}"
    fi
    printf '\n'
}
