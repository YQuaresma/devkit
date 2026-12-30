#!/usr/bin/env bash
# github-release channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<owner/repo>;tag=<tag>;amd64=<asset>;arm64=<asset>;sha256-amd64=<hex>;sha256-arm64=<hex>[;extract=<member>]".
# "{tag}" in an asset name is the release tag, "{version}" the tag without a leading "v" (gitleaks_{version}_linux_x64.tar.gz
# for tag v8.30.1). The release is pinned: --install and --upgrade fetch exactly <tag> and refuse a file whose sha256 is
# not the pinned one (there is no override); `run-manifest.sh --cli --bump` moves the pins (_github_release_bump). In
# extract=, "{asset}" is the asset name without its .tar.gz/.tgz (a tarball that keeps everything in one directory).
# The binary lands in ~/.local/bin/<NAME>; no sudo.

# shellcheck source=_download.sh
source "$(dirname "${BASH_SOURCE[0]}")/_download.sh"

# _ghr_parse NAME SPEC — set GHR_NAME, GHR_REPO, GHR_EXTRACT and GHR_DEST from the row.
_ghr_parse() {
    GHR_NAME="$1"
    _dl_valid "tool name" "${GHR_NAME}" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
    GHR_REPO="$(spec_main "$2")"
    _dl_valid "repository" "${GHR_REPO}" '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || return 1
    GHR_EXTRACT=""
    if GHR_EXTRACT="$(spec_opt "$2" extract)"; then
        _dl_valid "extract member" "${GHR_EXTRACT}" '^[A-Za-z0-9._{][A-Za-z0-9._/+{}-]*$' || return 1
        if [[ "${GHR_EXTRACT}" == *..* ]]; then
            error "Invalid extract member: ${GHR_EXTRACT}" >&2
            return 1
        fi
    fi
    GHR_DEST="${HOME}/.local/bin/${GHR_NAME}"
}

# _ghr_asset SPEC TAG [ARCH] — print the asset name for ARCH (amd64 or arm64; default: this machine's).
_ghr_asset() {
    local arch="${3:-}" asset
    if [[ -z "${arch}" ]]; then arch="$(_dl_arch)" || return 1; fi
    asset="$(spec_opt "$1" "${arch}")" || {
        error "No ${arch} asset in the spec" >&2
        return 1
    }
    asset="${asset//\{tag\}/$2}"
    asset="${asset//\{version\}/${2#v}}"
    _dl_valid "asset name" "${asset}" '^[A-Za-z0-9][A-Za-z0-9._+-]*$' || return 1
    printf '%s\n' "${asset}"
}

# _ghr_version — first line of the installed binary's --version (best effort, may be empty).
_ghr_version() {
    local out
    out="$("${GHR_DEST}" --version 2>/dev/null)" || true
    printf '%s\n' "${out%%$'\n'*}"
}

# _ghr_extract ARCHIVE OUT — write the member GHR_EXTRACT of the tarball to OUT. The member must be
# listed in the archive (as is or with a leading "./"); otherwise show what the archive holds.
_ghr_extract() {
    local archive="$1" out="$2" listing entry found=""
    listing="$(tar -tzf "${archive}")" || {
        error "Not a readable tar.gz: ${archive}" >&2
        return 1
    }
    while IFS= read -r entry; do
        if [[ "${entry}" == "${GHR_EXTRACT}" || "${entry}" == "./${GHR_EXTRACT}" ]]; then
            found="${entry}"
            break
        fi
    done <<<"${listing}"
    if [[ -z "${found}" ]]; then
        error "${GHR_EXTRACT} is not at the root of the archive. It contains:" >&2
        printf '%s\n' "${listing}" | while IFS= read -r entry; do printf '  %s\n' "${entry}" >&2; done
        return 1
    fi
    tar -xzOf "${archive}" "${found}" >"${out}" || return 1
}

# _ghr_pins SPEC — set GHR_TAG and GHR_SHA (the pinned sha256 of this machine's asset); fail without the pins.
_ghr_pins() {
    local arch
    GHR_TAG="$(_dl_pin "$1" tag "release tag" "${DL_RE_TAG}")" || return 1
    arch="$(_dl_arch)" || return 1
    GHR_SHA="$(_dl_pin "$1" "sha256-${arch}" "sha256 of the ${arch} asset" "${DL_RE_SHA256}")" || return 1
}

# _ghr_build TAG ASSET BIN ARCHIVE — fetch, verify and place the binary in the temp file BIN,
# then move it over the destination. Temp files are removed by the caller.
_ghr_build() {
    local tag="$1" asset="$2" bin="$3" archive="$4"
    local stem="${asset%.tar.gz}"
    stem="${stem%.tgz}"
    GHR_EXTRACT="${GHR_EXTRACT//\{asset\}/${stem}}"
    case "${asset}" in
        *.tar.gz | *.tgz)
            if [[ -z "${GHR_EXTRACT}" ]]; then
                error "${asset} is a tarball; the spec needs extract=<member>" >&2
                return 1
            fi
            _dl_fetch "${GHR_REPO}" "${tag}" "${asset}" "${archive}" "${GHR_SHA}" || return 1
            _ghr_extract "${archive}" "${bin}" || return 1
            ;;
        *)
            if [[ -n "${GHR_EXTRACT}" ]]; then
                error "extract= only applies to .tar.gz assets, not ${asset}" >&2
                return 1
            fi
            _dl_fetch "${GHR_REPO}" "${tag}" "${asset}" "${bin}" "${GHR_SHA}" || return 1
            ;;
    esac
    cli_run chmod 755 "${bin}" || return 1
    cli_run mv -f "${bin}" "${GHR_DEST}" || return 1
}

# _ghr_install SPEC TAG — install release TAG; an existing binary stays untouched on any failure.
_ghr_install() {
    local spec="$1" tag="$2" asset bindir bin="" archive="" rc=1
    asset="$(_ghr_asset "${spec}" "${tag}")" || return 1
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "${GHR_DEST}" \
            "$(_dl_url "${GHR_REPO}" "${tag}" "${asset}")"
        return 0
    fi
    bindir="${GHR_DEST%/*}"
    cli_run mkdir -p "${bindir}" || return 1
    bin="$(mktemp "${bindir}/.${GHR_NAME}.XXXXXX")" || return 1
    archive="$(mktemp "${TMPDIR:-/tmp}/${GHR_NAME}.XXXXXX")" || {
        rm -f "${bin}"
        return 1
    }
    if _ghr_build "${tag}" "${asset}" "${bin}" "${archive}"; then rc=0; fi
    rm -f "${bin}" "${archive}"
    return "${rc}"
}

channel_installed() {
    _ghr_parse "$1" "$2" || return 1
    [[ -f "${GHR_DEST}" && -x "${GHR_DEST}" ]]
}

channel_install() {
    _ghr_parse "$1" "$2" || return 1
    _ghr_pins "$2" || return 1
    _ghr_install "$2" "${GHR_TAG}"
}

# channel_upgrade NAME SPEC — install the pinned release unless the binary already reports it. It never goes
# beyond the pin: a newer upstream release reaches the machine only after --bump rewrote the manifest.
channel_upgrade() {
    local version
    _ghr_parse "$1" "$2" || return 1
    _ghr_pins "$2" || return 1
    if [[ -f "${GHR_DEST}" && -x "${GHR_DEST}" ]]; then
        version="$(_ghr_version)"
        if [[ "${version}" == *"${GHR_TAG}"* || "${version}" == *"${GHR_TAG#v}"* ]]; then
            return 0
        fi
    fi
    _ghr_install "$2" "${GHR_TAG}"
}

# _github_release_bump SPEC — print SPEC with tag= set to the latest release and the sha256 of each architecture's
# asset (from that release's own asset list) in sha256-amd64= / sha256-arm64=. Fails, printing nothing, when the
# release cannot be read or an asset has no digest. The digests are GitHub's own, taken when this runs: the manifest
# diff is what gets reviewed, and installs verify against it.
_github_release_bump() {
    local spec="$1" repo tag arch asset digest
    repo="$(spec_main "${spec}")"
    _dl_valid "repository" "${repo}" '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$' || return 1
    tag="$(_dl_latest_tag "${repo}")" || return 1
    spec="$(spec_set "${spec}" tag "${tag}")"
    for arch in amd64 arm64; do
        asset="$(_ghr_asset "${spec}" "${tag}" "${arch}" 2>/dev/null)" || continue
        digest="$(_dl_digest "${repo}" "${tag}" "${asset}")" || return 1
        spec="$(spec_set "${spec}" "sha256-${arch}" "${digest}")"
    done
    printf '%s\n' "${spec}"
}

channel_uninstall() {
    _ghr_parse "$1" "$2" || return 1
    if [[ ! -e "${GHR_DEST}" && ! -L "${GHR_DEST}" ]]; then return 0; fi
    cli_run rm -f "${GHR_DEST}"
}

# channel_check NAME SPEC — print "<installed version>", plus " (latest <tag>)" when gh answers.
channel_check() {
    local version latest
    channel_installed "$1" "$2" || return 1
    version="$(_ghr_version)"
    printf '%s (%s)' "${version:-installed}" "${GHR_DEST}"
    if latest="$(_dl_latest_tag "${GHR_REPO}" 2>/dev/null)"; then
        printf ' (latest %s)' "${latest}"
    fi
    printf '\n'
}
