#!/usr/bin/env bash
# app-tarball channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed). Debian GUI only.
# One GUI app shipped as a vendor tarball, no apt/dpkg/Snap involvement: download it, unpack it into
# ~/Applications/<dir>, link ~/.local/bin/<row name> to its binary and write
# ~/.local/share/applications/<row name>.desktop. Every option is in install/channels/README.md.
#
# spec: "<https url>;title=<name>;dir=<dir>;bin=<path>;amd64=<value>;arm64=<value>[;options]"
#   Without feed= the url is the tarball itself and {arch} in it becomes the amd64=/arm64= value of this
#   machine's dpkg architecture (no checksum is published, so trust is HTTPS transport only):
#     "https://dl.pstmn.io/download/latest/{arch};title=Postman;dir=Postman;bin=Postman;icon=...;amd64=linux64;..."
#   With feed=<jq path> the url is a JSON release feed: the path ({arch} replaced by the amd64=/arm64= value) must
#   hold .link (the tarball) and .checksumLink (a sha256 file), and the tarball is verified before it is unpacked.
#   Both links come from the same unauthenticated JSON, so the checksum only catches corruption and truncation,
#   not tampering: HTTPS-only trust, like the vendor-script channel.
#     "https://data.services.jetbrains.com/products/releases?...;feed=.TBA[0].downloads.{arch};...;amd64=linux;..."
#   strip=<n> unpacks the tarball into ~/Applications/<dir> dropping n leading path components; without it the
#   tarball's own top-level directory must be <dir> and is unpacked into ~/Applications.
#   desktop=<path> installs the vendor's .desktop file (path inside <dir>) with its Exec= pointing at the binary;
#   without it the channel writes one from title= and icon=<path inside <dir>>. note=<text> is a warning printed
#   after a successful install (not after an upgrade).
#
# Postman's own docs recommend Snap and publish no checksum for the tarball.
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
    AT_FEED="$(_at_opt "$2" feed '^[.][][A-Za-z0-9_.{}]+$')" || return 1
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

# _at_install SPEC — fetch, verify (when the feed gives a checksum) and install the current release (also the
# upgrade: the old install is replaced only after a verified download).
_at_install() {
    local value label json path url sum_url="" tmpdir tarball sumfile want stamp
    value="$(_dl_arch_value "${AT_NAME}" "$1")" || return 1
    if [[ -n "${AT_FEED}" ]]; then label="feed key"; else label="{arch} value"; fi
    _dl_valid "${label}" "${value}" '^[A-Za-z0-9_]+$' || return 1
    _dl_prereqs ca-certificates curl || return 1

    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        if [[ -n "${AT_FEED}" ]]; then
            cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL "${AT_URL}" || return 1
            cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "<tarball>" "<link from the feed>" || return 1
        else
            cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "<tarball>" "${AT_URL//\{arch\}/${value}}" || return 1
        fi
        _dl_extract "<tarball>" "${AT_EXTRACT_TO}" "${AT_STRIP}" || return 1
        cli_run ln -sf "${AT_DIR}/${AT_BIN}" "${HOME}/.local/bin/${AT_NAME}" || return 1
        return 0
    fi

    if [[ -n "${AT_FEED}" ]]; then
        if ! command -v jq &>/dev/null; then
            error "jq is required to read the ${AT_TITLE} release feed but is not installed."
            return 1
        fi
        if ! json="$(_dl_https "${AT_URL}")"; then
            error "Could not fetch ${AT_TITLE} release info."
            return 1
        fi
        path="${AT_FEED//\{arch\}/${value}}"
        url="$(jq -r "${path}.link" <<<"${json}")"
        sum_url="$(jq -r "${path}.checksumLink" <<<"${json}")"
        if [[ -z "${url}" || "${url}" == null || -z "${sum_url}" || "${sum_url}" == null ]]; then
            error "Could not resolve ${AT_TITLE} download URL."
            return 1
        fi
    else
        url="${AT_URL//\{arch\}/${value}}"
    fi
    # The vendor's stamp for this download: a feed names a versioned link, so the link is the stamp; a plain "latest"
    # url is asked with a HEAD request. An upgrade that finds it unchanged since the last install skips the download.
    if [[ -n "${AT_FEED}" ]]; then stamp="${url}"; else stamp="$(_dl_remote_stamp "${url}")" || stamp=""; fi
    if [[ "${2:-}" == upgrade && -x "${AT_DIR}/${AT_BIN}" ]] && _dl_stamp_unchanged "${AT_NAME}" "${stamp}"; then
        return 0
    fi

    tmpdir="$(mktemp -d)" || return 1
    tarball="${tmpdir}/app.tar.gz"
    sumfile="${tmpdir}/app.tar.gz.sha256"
    if ! _dl_https "${url}" "${tarball}" || { [[ -n "${sum_url}" ]] && ! _dl_https "${sum_url}" "${sumfile}"; }; then
        rm -rf "${tmpdir}"
        error "Failed to download ${AT_TITLE}."
        return 1
    fi
    if [[ -n "${sum_url}" ]]; then
        want="$(awk '{print $1}' "${sumfile}" | tr 'A-F' 'a-f')"
        _dl_verify "${tarball}" "${want}" "${AT_TITLE}" || { rm -rf "${tmpdir}"; return 1; }
    fi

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
    _dl_stamp_set "${AT_NAME}" "${stamp}"
    if [[ -n "${AT_NOTE}" && "${2:-}" == install ]]; then warning "${AT_NOTE}"; fi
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
# records none. Neither the tarball nor the release feed gives a version to compare, so --upgrade shows the file's
# before and after.
channel_check() {
    local v
    channel_installed "$1" "$2" || return 1
    v="$(_at_version)"
    printf '%s (%s)\n' "${v:-installed}" "${AT_DIR}"
}
