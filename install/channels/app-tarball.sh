#!/usr/bin/env bash
# app-tarball channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed). Debian GUI only.
# One GUI app shipped as a vendor tarball, no apt/dpkg/Snap involvement: download it, unpack it into
# ~/Applications/<dir>, link ~/.local/bin/<row name> to its binary and write
# ~/.local/share/applications/<row name>.desktop. Every option is in install/channels/README.md.
#
# spec: "<https url>;title=<name>;dir=<dir>;bin=<path>;release=<version>;amd64=<value>;arm64=<value>;sha256-amd64=<hex>;
#        sha256-arm64=<hex>[;options]"
#   The url is the tarball itself, a versioned one: "{release}" in it becomes release=, "{arch}" the amd64=/arm64=
#   value of this machine's dpkg architecture (the value may be empty: JetBrains names the amd64 tarball without a
#   suffix). The download is verified against the sha256-<arch>= pin before anything is unpacked, and a mismatch is
#   refused (there is no override). Nothing "latest" is fetched: a newer release arrives only after
#   `run-manifest.sh --gui --bump` rewrote release= and the checksums in the manifest (_app_tarball_bump).
#     "https://dl.pstmn.io/download/version/{release}/{arch};title=Postman;dir=Postman;bin=Postman;release=12.42.3;
#      amd64=linux64;arm64=linux_arm64;sha256-amd64=...;sha256-arm64=...;icon=..."
#   --bump needs release-feed=<https url> (a JSON document) and release-key=<jq path> (the newest release in it, e.g.
#   ".version"); for each architecture it asks the vendor's "<tarball url>.sha256" file for the checksum and, when
#   there is none, downloads the tarball and hashes it. Needs jq.
#   strip=<n> unpacks the tarball into ~/Applications/<dir> dropping n leading path components; without it the
#   tarball's own top-level directory must be <dir> and is unpacked into ~/Applications.
#   desktop=<path> installs the vendor's .desktop file (path inside <dir>) with its Exec= pointing at the binary;
#   without it the channel writes one from title= and icon=<path inside <dir>>. note=<text> is a warning printed
#   after a successful install (not after an upgrade).
#
# Postman's own docs recommend Snap and publish no checksum for the tarball; its versioned
# https://dl.pstmn.io/download/version/<release>/<arch> urls are what make a pin possible (the checksum is the one
# --bump computed from that download).
# https://learning.postman.com/docs/getting-started/installation/install-app
# JetBrains Toolbox has NO apt/dpkg or Snap path (the only Snap under that name was an unofficial, non-functional
# third-party repackaging: do not reintroduce it) and no silent-install flag on Linux, so this replicates the manual
# tar.gz + first-launch flow; Toolbox sets up its own autostart entry, icon and jetbrains:// URI handler on its first
# real launch. Uninstall leaves ~/.local/share/JetBrains (Toolbox's own data plus the IDEs it manages) alone: the app
# created that at runtime, not this channel. https://www.jetbrains.com/help/toolbox-app/installation.html

# shellcheck source=_download.sh
source "$(dirname "${BASH_SOURCE[0]}")/_download.sh"

# A relative path under ~/Applications/<dir>: segments of [A-Za-z0-9_-] joined by "." or "/", so no "..", no
# leading "/" or ".".
AT_PATH_ERE='^[A-Za-z0-9_-]+([./][A-Za-z0-9_-]+)*$'

# _at_opt SPEC KEY ERE [required] — print the value of option KEY after validating it against ERE; print nothing
# when the option is absent, or fail with an error when it is absent and "required" is given.
_at_opt() {
    local value
    if ! value="$(spec_opt "$1" "$2")" || [[ -z "${value}" ]]; then
        if [[ "${4:-}" == required ]]; then
            error "${AT_NAME}: the spec has no $2= option." >&2
            return 1
        fi
        return 0
    fi
    _dl_valid "$2" "${value}" "$3" || return 1
    printf '%s\n' "${value}"
}

# _at_parse NAME SPEC — set the AT_* variables; return 1 on an invalid or missing value.
_at_parse() {
    AT_NAME="$1"
    _dl_valid "tool name" "${AT_NAME}" '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
    AT_URL="$(spec_main "$2")"
    _dl_valid "download URL" "${AT_URL}" '^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/{}?=&%+-]*$' || return 1
    AT_TITLE="$(_at_opt "$2" title '^[A-Za-z0-9][A-Za-z0-9 ._-]*$' required)" || return 1
    AT_APP="$(_at_opt "$2" dir '^[A-Za-z0-9][A-Za-z0-9._-]*$' required)" || return 1
    AT_BIN="$(_at_opt "$2" bin "${AT_PATH_ERE}" required)" || return 1
    AT_STRIP="$(_at_opt "$2" strip '^[1-9][0-9]*$')" || return 1
    AT_RELEASE="$(_at_opt "$2" release '^[A-Za-z0-9][A-Za-z0-9._+-]*$' required)" || return 1
    AT_DESKTOP="$(_at_opt "$2" desktop "${AT_PATH_ERE}")" || return 1
    AT_ICON="$(_at_opt "$2" icon "${AT_PATH_ERE}")" || return 1
    AT_NOTE="$(_at_opt "$2" note '^[^[:cntrl:]]+$')" || return 1
    AT_VERSION="$(_at_opt "$2" version "${AT_PATH_ERE}")" || return 1
    if [[ -z "${AT_DESKTOP}" && -z "${AT_ICON}" ]]; then
        error "${AT_NAME}: the spec needs desktop= or icon=." >&2
        return 1
    fi
    AT_DIR="${HOME}/Applications/${AT_APP}"
    # Without strip= the tarball carries its own top-level <dir>, so it unpacks into the parent.
    if [[ -n "${AT_STRIP}" ]]; then AT_EXTRACT_TO="${AT_DIR}"; else AT_EXTRACT_TO="${HOME}/Applications"; fi
}

# _at_write_desktop — write the menu entry: the vendor's .desktop with Exec= pointed at the installed binary, or a
# generated one.
_at_write_desktop() {
    local file="${HOME}/.local/share/applications/${AT_NAME}.desktop"
    if [[ -n "${AT_DESKTOP}" ]]; then
        sed "s|^Exec=${AT_BIN##*/}|Exec=${AT_DIR}/${AT_BIN}|" "${AT_DIR}/${AT_DESKTOP}" > "${file}"
        return
    fi
    cat > "${file}" <<EOF
[Desktop Entry]
Type=Application
Name=${AT_TITLE}
Exec=${AT_DIR}/${AT_BIN} %U
Icon=${AT_DIR}/${AT_ICON}
Categories=Development;
Terminal=false
StartupWMClass=${AT_TITLE}
EOF
}

# _at_arch_value SPEC — print the amd64=/arm64= value of SPEC for this machine's dpkg architecture (possibly empty;
# the option must be there); fail with an error on any other architecture or when the option is missing.
_at_arch_value() {
    local arch value
    arch="$(_dl_deb_arch)" || return 1
    case "${arch}" in
        amd64 | arm64) ;;
        *)
            error "${AT_NAME} is only installed here for amd64 and arm64 (this machine: ${arch})." >&2
            return 1
            ;;
    esac
    if ! value="$(spec_opt "$1" "${arch}")"; then
        error "${AT_NAME}: the spec has no ${arch}= option." >&2
        return 1
    fi
    _dl_valid "{arch} value" "${value}" '^[A-Za-z0-9_-]*$' || return 1
    printf '%s\n' "${value}"
}

# _at_url VALUE — the tarball url: AT_URL with {release} and {arch} filled in.
_at_url() {
    local url="${AT_URL//\{release\}/${AT_RELEASE}}"
    printf '%s\n' "${url//\{arch\}/$1}"
}

# _at_install SPEC ACTION — fetch the pinned release, verify its sha256 pin and install it (also the upgrade: the old
# install is replaced only after a verified download).
_at_install() {
    local value url want tmpdir tarball
    value="$(_at_arch_value "$1")" || return 1
    url="$(_at_url "${value}")"
    _dl_valid "download URL" "${url}" '^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/%+-]+$' || return 1
    want="$(_dl_pin "$1" "sha256-$(_dl_deb_arch)" "sha256 of the $(_dl_deb_arch) tarball" "${DL_RE_SHA256}")" || return 1
    _dl_prereqs ca-certificates curl || return 1

    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "<tarball>" "${url}" || return 1
        _dl_extract "<tarball>" "${AT_EXTRACT_TO}" "${AT_STRIP}" || return 1
        cli_run ln -sf "${AT_DIR}/${AT_BIN}" "${HOME}/.local/bin/${AT_NAME}" || return 1
        return 0
    fi

    # The pinned url is the download's stamp: an upgrade that finds it already installed skips the download.
    if [[ "${2:-}" == upgrade && -x "${AT_DIR}/${AT_BIN}" ]] && _dl_stamp_unchanged "${AT_NAME}" "${url}"; then
        return 0
    fi

    tmpdir="$(mktemp -d)" || return 1
    tarball="${tmpdir}/app.tar.gz"
    if ! _dl_https "${url}" "${tarball}"; then
        rm -rf "${tmpdir}"
        error "Failed to download ${AT_TITLE}."
        return 1
    fi
    _dl_verify "${tarball}" "${want}" "${AT_TITLE}" || { rm -rf "${tmpdir}"; return 1; }

    mkdir -p "${HOME}/.local/bin" "${HOME}/.local/share/applications" || { rm -rf "${tmpdir}"; return 1; }
    # Only now, with a verified download in hand, drop any stale or older install.
    rm -rf "${AT_DIR}"
    if ! _dl_extract "${tarball}" "${AT_EXTRACT_TO}" "${AT_STRIP}"; then
        rm -rf "${tmpdir}" "${AT_DIR}"
        error "Failed to extract ${AT_TITLE}."
        return 1
    fi
    rm -rf "${tmpdir}"

    if ! ln -sf "${AT_DIR}/${AT_BIN}" "${HOME}/.local/bin/${AT_NAME}" || ! _at_write_desktop; then
        rm -rf "${AT_DIR}" "${HOME}/.local/share/applications/${AT_NAME}.desktop"
        error "Failed to finish installing ${AT_TITLE}."
        return 1
    fi
    _dl_stamp_set "${AT_NAME}" "${url}"
    if [[ -n "${AT_NOTE}" && "${2:-}" == install ]]; then warning "${AT_NOTE}"; fi
}

# _app_tarball_bump SPEC — print SPEC with release= set to the newest release the feed names (release-feed= url, the
# release-key= jq path in its JSON) and sha256-amd64= / sha256-arm64= to the checksums of that release's tarballs:
# the vendor's "<url>.sha256" file when it has one, else the hash of the downloaded tarball.
_app_tarball_bump() {
    local spec="$1" feed key json release arch value url sum tmp
    _at_parse bump "${spec}" || return 1
    feed="$(spec_opt "${spec}" release-feed)" && key="$(spec_opt "${spec}" release-key)" || {
        error "${AT_NAME}: --bump needs release-feed=<url> and release-key=<jq path> in the spec" >&2
        return 1
    }
    _dl_valid "release-feed" "${feed}" '^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/{}?=&%+-]*$' || return 1
    _dl_valid "release-key" "${key}" '^[.][][A-Za-z0-9_.]+$' || return 1
    command -v jq >/dev/null 2>&1 || { error "${AT_NAME}: jq is required for --bump" >&2; return 1; }
    json="$(_dl_https "${feed}")" || { error "${AT_NAME}: could not fetch ${feed}" >&2; return 1; }
    release="$(jq -r "${key} // empty" <<<"${json}")" || return 1
    _dl_valid "release" "${release}" '^[A-Za-z0-9][A-Za-z0-9._+-]*$' || return 1
    AT_RELEASE="${release}"
    spec="$(spec_set "${spec}" release "${release}")"
    for arch in amd64 arm64; do
        value="$(spec_opt "${spec}" "${arch}")" || continue
        url="$(_at_url "${value}")"
        _dl_valid "download URL" "${url}" '^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/%+-]+$' || return 1
        sum="$(_dl_https "${url}.sha256" 2>/dev/null | awk 'NR == 1 { print tolower($1) }')" || sum=""
        if ! [[ "${sum}" =~ ${DL_RE_SHA256} ]]; then
            tmp="$(mktemp "${TMPDIR:-/tmp}/${AT_NAME}.XXXXXX")" || return 1
            if ! _dl_https "${url}" "${tmp}"; then
                rm -f "${tmp}"
                error "${AT_NAME}: failed to download ${url}" >&2
                return 1
            fi
            sum="$(_dl_sha256 "${tmp}")" || { rm -f "${tmp}"; return 1; }
            rm -f "${tmp}"
        fi
        spec="$(spec_set "${spec}" "sha256-${arch}" "${sum}")"
    done
    printf '%s\n' "${spec}"
}

channel_installed() {
    _at_parse "$1" "$2" || return 1
    [[ -x "${AT_DIR}/${AT_BIN}" ]]
}

channel_install() {
    _at_parse "$1" "$2" || return 1
    _at_install "$2" install
}

channel_upgrade() {
    _at_parse "$1" "$2" || return 1
    _at_install "$2" upgrade
}

channel_uninstall() {
    _at_parse "$1" "$2" || return 1
    _dl_app_remove "${AT_NAME}" "${AT_DIR}" || return 1
    cli_run rm -f "$(_dl_stamp_file "${AT_NAME}")"
}

# _at_version — the installed version from the file the version= option names (inside <dir>): the first "version"
# key of a .json file (minified or not), else the first line. Empty when the option is absent, the file missing, or
# the value is not a plain version string.
_at_version() {
    local file="${AT_DIR}/${AT_VERSION}" v
    [[ -n "${AT_VERSION}" && -f "${file}" ]] || return 0
    if [[ "${file}" == *.json ]]; then
        v="$(grep -o '"version"[[:space:]]*:[[:space:]]*"[^"]*"' "${file}" | sed -n '1s/.*:[[:space:]]*"\(.*\)"$/\1/p')"
    else
        v="$(sed -n 1p "${file}")"
    fi
    if [[ "${v}" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]*$ ]]; then printf '%s\n' "${v}"; fi
}

# channel_check NAME SPEC — the installed version (version= option) and where it lives; "installed" when the app
# records none. --upgrade shows the file's before and after.
channel_check() {
    local v
    channel_installed "$1" "$2" || return 1
    v="$(_at_version)"
    printf '%s (%s)\n' "${v:-installed}" "${AT_DIR}"
}
