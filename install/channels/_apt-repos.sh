#!/usr/bin/env bash
# Vendor apt repository helper for apt.sh (sourced, never executed, not a channel): the repo definitions, their
# fingerprint-pinned keys, the source and pin files, and their removal. It relies on _download.sh (_dl_https,
# _dl_deb_arch), run-manifest.sh (cli_run) and apt.sh (_apt_parse's APT_REPO, _apt_dpkg_installed, _apt_is_gone,
# and the _APT_STALE flag it sets).

# Vendor apt repositories: _apt_repo_load ID sets AR_LABEL, AR_LIST, AR_KEY_URL, AR_FPR, AR_KEYRING, AR_LINE,
# AR_PIN (the apt preferences file some repos need, else empty), AR_ARMORED (1: the key file is installed as
# downloaded, armored, instead of dearmored) and AR_USERS (the packages that use the repo: it stays while one of
# them that the current row does not remove is installed). The fingerprint is the pinned primary
# key of the vendor's key file, compared exactly by key_pin_matches — an apt trust anchor is equivalent to
# root code execution for every later apt install, so a key is never trusted unverified. Re-verify against
# the vendor's own documentation when a key rotation trips the mismatch check (--refresh-keys re-fetches):
#   google     https://docs.cloud.google.com/sdk/docs/install-sdk (Debian/Ubuntu tab); the fingerprint is
#              the Artifact Registry Repository Signer
#   1password  https://support.1password.com/install-linux/; the deb822 source keeps the path the 1password package
#              itself writes (1password.sources) and its keyring path, so the package and this channel share the
#              same files; the 1password.list an older version of this channel wrote is removed (AR_LEGACY)
#   google-chrome  https://www.google.com/linuxrepositories/ lists the signing key fingerprint (EB4C 1BFD …); the
#              source and keyring keep the paths and the https://dl.google.com/linux/chrome-stable/deb/ url the
#              google-chrome-stable package itself writes (google-chrome.sources, /usr/share/keyrings/google-chrome.gpg),
#              so the package and this channel share the same files. The package's postinst (checked in the .deb) only
#              installs that scoped keyring and source (its daily cron job re-adds nothing once they exist and does not
#              touch /etc/apt/trusted.gpg.d), so there is no unscoped Google key to neutralise
#   helium     https://github.com/imputnet/helium-linux#signature (imputnet's apt repo, no snap build)
#   mozilla    https://support.mozilla.org/en-US/kb/install-firefox-linux; Ubuntu ships a transitional
#              "firefox" stub that redirects to the Snap, the pin makes apt prefer Mozilla's real deb
#   ngrok      https://ngrok.com/download/linux; its page gives the one suite "bookworm main" for every
#              Linux, not the host's codename
#   vscode     https://code.visualstudio.com/docs/setup/linux
#   claude     https://code.claude.com/docs/en/desktop-linux; the armored key keeps the path the claude-desktop
#              package itself installs and registers, so its own source and key are the same files, not a second copy
#   docker     https://docs.docker.com/engine/install/ubuntu/ (and /debian/); one key signs both repos. Ubuntu and
#              its derivatives (UBUNTU_CODENAME set) use the "ubuntu" repo and that codename, any other
#              Debian-family distro the "debian" one; the deb822 source and the armored key keep the paths
#              Docker documents (docker.sources, /etc/apt/keyrings/docker.asc)
# "@ARCH@" in AR_LINE stands for the machine's dpkg architecture (1Password publishes amd64 and arm64
# under separate paths). The directories are overridable so the tests can run against a sandbox
# (CLI_APT_SOURCES_DIR, CLI_APT_KEYRINGS_DIR, CLI_APT_PREFS_DIR, and CLI_OS_RELEASE for the os-release file).

# _apt_docker_os OS-RELEASE-FILE — print "<ubuntu|debian> <codename>" for Docker's apt repo (the codename is
# empty when the file has none).
_apt_docker_os() {
    # shellcheck disable=SC1090
    ( . "$1" || exit 1
      if [[ "${ID:-}" == "ubuntu" || -n "${UBUNTU_CODENAME:-}" ]]; then
          printf 'ubuntu %s\n' "${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
      else
          printf 'debian %s\n' "${VERSION_CODENAME:-}"
      fi ) 2>/dev/null
}

_apt_repo_load() {
    local src="${CLI_APT_SOURCES_DIR:-/etc/apt/sources.list.d}" keys="${CLI_APT_KEYRINGS_DIR:-/usr/share/keyrings}"
    local prefs="${CLI_APT_PREFS_DIR:-/etc/apt/preferences.d}" dist="" code=""
    AR_PIN=""
    AR_ARMORED=0
    AR_USERS=""
    AR_LEGACY=""
    case "$1" in
        google)
            AR_LABEL="Google Cloud"
            AR_LIST="${src}/google-cloud-sdk.list"
            AR_KEY_URL="https://packages.cloud.google.com/apt/doc/apt-key.gpg"
            AR_FPR="35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
            AR_KEYRING="${keys}/cloud.google.gpg"
            AR_LINE="deb [signed-by=${AR_KEYRING}] https://packages.cloud.google.com/apt cloud-sdk main" ;;
        1password)
            AR_LABEL="1Password"
            AR_LIST="${src}/1password.sources"
            AR_LEGACY="${src}/1password.list"
            AR_KEY_URL="https://downloads.1password.com/linux/keys/1password.asc"
            AR_FPR="3FEF9748469ADBE15DA7CA80AC2D62742012EA22"
            AR_KEYRING="${keys}/1password-archive-keyring.gpg"
            AR_LINE="Types: deb"$'\n'"URIs: https://downloads.1password.com/linux/debian/@ARCH@"$'\n'"Suites: stable"$'\n'"Components: main"$'\n'"Architectures: @ARCH@"$'\n'"Signed-By: ${AR_KEYRING}" ;;
        helium)
            AR_LABEL="Helium"
            AR_LIST="${src}/helium.list"
            AR_KEY_URL="https://raw.githubusercontent.com/imputnet/helium-linux/main/pubkey.asc"
            AR_FPR="BE677C1989D35EAB2C5F26C9351601AD01D6378E"
            AR_KEYRING="${keys}/helium.gpg"
            AR_LINE="deb [arch=amd64,arm64 signed-by=${AR_KEYRING}] https://pkg.helium.computer/deb stable main" ;;
        google-chrome)
            AR_LABEL="Google Chrome"
            AR_LIST="${src}/google-chrome.sources"
            AR_KEY_URL="https://dl.google.com/linux/linux_signing_key.pub"
            AR_FPR="EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796"
            AR_KEYRING="${keys}/google-chrome.gpg"
            AR_LINE="Types: deb"$'\n'"URIs: https://dl.google.com/linux/chrome-stable/deb/"$'\n'"Suites: stable"$'\n'"Components: main"$'\n'"Architectures: amd64"$'\n'"Signed-By: ${AR_KEYRING}" ;;
        mozilla)
            AR_LABEL="Mozilla"
            AR_LIST="${src}/mozilla.list"
            AR_KEY_URL="https://packages.mozilla.org/apt/repo-signing-key.gpg"
            AR_FPR="35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3"
            AR_KEYRING="${keys}/packages.mozilla.org.gpg"
            AR_LINE="deb [signed-by=${AR_KEYRING}] https://packages.mozilla.org/apt mozilla main"
            AR_PIN="${prefs}/mozilla-firefox" ;;
        ngrok)
            AR_LABEL="ngrok"
            AR_LIST="${src}/ngrok.list"
            AR_KEY_URL="https://ngrok-agent.s3.amazonaws.com/ngrok.asc"
            AR_FPR="F0271FCF712CF2E39901F1A30E61D3BBAAEE37FE"
            AR_KEYRING="${keys}/ngrok-archive-keyring.gpg"
            AR_LINE="deb [signed-by=${AR_KEYRING}] https://ngrok-agent.s3.amazonaws.com bookworm main" ;;
        vscode)
            AR_LABEL="VS Code"
            AR_LIST="${src}/vscode.list"
            AR_KEY_URL="https://packages.microsoft.com/keys/microsoft.asc"
            AR_FPR="BC528686B50D79E339D3721CEB3E94ADBE1229CF"
            AR_KEYRING="${keys}/microsoft-archive-keyring.gpg"
            AR_LINE="deb [arch=amd64,arm64,armhf signed-by=${AR_KEYRING}] https://packages.microsoft.com/repos/code stable main" ;;
        claude)
            AR_LABEL="Claude Desktop"
            AR_LIST="${src}/claude-desktop.list"
            AR_KEY_URL="https://downloads.claude.ai/claude-desktop/key.asc"
            AR_FPR="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
            AR_KEYRING="${keys}/claude-desktop-archive-keyring.asc"
            AR_ARMORED=1
            AR_LINE="deb [arch=amd64,arm64 signed-by=${AR_KEYRING}] https://downloads.claude.ai/claude-desktop/apt/stable stable main" ;;
        docker)
            read -r dist code <<<"$(_apt_docker_os "${CLI_OS_RELEASE:-/etc/os-release}")" || true
            if [[ -z "${dist}" ]] || ! [[ "${code}" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
                error "Cannot tell which Docker apt repo this system uses: no release codename in ${CLI_OS_RELEASE:-/etc/os-release}."
                return 1
            fi
            AR_LABEL="Docker"
            AR_LIST="${src}/docker.sources"
            AR_KEY_URL="https://download.docker.com/linux/${dist}/gpg"
            AR_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
            AR_KEYRING="${CLI_APT_KEYRINGS_DIR:-/etc/apt/keyrings}/docker.asc"
            AR_ARMORED=1
            AR_USERS="docker-ce docker-desktop"
            AR_LINE="Types: deb"$'\n'"URIs: https://download.docker.com/linux/${dist}"$'\n'"Suites: ${code}"$'\n'"Components: stable"$'\n'"Architectures: @ARCH@"$'\n'"Signed-By: ${AR_KEYRING}" ;;
        *)
            error "Unknown apt repo: $(printf '%q' "$1")"
            return 1 ;;
    esac
}

# _apt_key_check FILE — true when FILE holds exactly APT_REPO's pinned primary key; otherwise say what it holds.
_apt_key_check() {
    key_pin_matches "$1" "${AR_FPR}" && return 0
    error "GPG key fingerprint mismatch for ${AR_LIST} — refusing to trust it."
    error "Expected exactly one primary key, ${AR_FPR}. Got (primary fingerprints):"
    gpg --show-keys --with-colons "$1" \
        | awk -F: '/^pub:/ { p=1; next } /^fpr:/ { if (p) { print "  " $10; p=0 } }'
    return 1
}

# _apt_add_repo — add the vendor apt source APT_REPO and its signing key, fail closed on a fingerprint
# mismatch. Idempotent: an existing source and key are left alone unless --refresh-keys (CLI_REFRESH_KEYS=1)
# asks to fetch, verify and rewrite them again. Sets _APT_STALE=1 when it writes anything.
_apt_add_repo() {
    local keydir key keyfile line
    # _apt_parse loaded APT_REPO's definition (the AR_* variables).
    _apt_drop_legacy || return 1
    if [[ -f "${AR_LIST}" && -f "${AR_KEYRING}" && "${CLI_REFRESH_KEYS:-0}" -ne 1 ]]; then
        _apt_add_pin || return 1
        return 0
    fi
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        info "Would add the ${AR_LABEL} apt source (${AR_LIST}) and its pinned key (${AR_KEYRING})"
        _APT_STALE=1
        return 0
    fi

    line="${AR_LINE//@ARCH@/$(_dl_deb_arch)}"
    # A private 0700 directory holds both the download and the dearmored key, so no path in a shared /tmp is
    # predictable. Explicit cleanup on every exit path, never `trap ... RETURN`.
    keydir="$(mktemp -d)" || return 1
    key="${keydir}/key"
    if ! _dl_https "${AR_KEY_URL}" "${key}"; then
        error "Could not download the ${AR_LABEL} apt key."
        rm -rf "${keydir}"
        return 1
    fi
    # Check the download before anything parses it further, dearmor as the unprivileged user (an armored repo, Docker,
    # keeps the download as it is), and check the fingerprint again on the exact file that is installed.
    keyfile="${key}"
    _apt_key_check "${key}" || { rm -rf "${keydir}"; return 1; }
    if [[ "${AR_ARMORED}" -ne 1 ]]; then
        keyfile="${keydir}/key.gpg"
        if ! gpg --dearmor < "${key}" > "${keyfile}"; then
            rm -rf "${keydir}"
            return 1
        fi
        _apt_key_check "${keyfile}" || { rm -rf "${keydir}"; return 1; }
    fi
    if ! cli_run sudo install -m 0755 -d "$(dirname "${AR_KEYRING}")" \
        || ! cli_run sudo install -m 0644 "${keyfile}" "${AR_KEYRING}"; then
        rm -rf "${keydir}"
        return 1
    fi
    rm -rf "${keydir}"
    printf '%s\n' "${line}" | cli_run sudo tee "${AR_LIST}" > /dev/null || return 1
    _APT_STALE=1
    _apt_add_pin || return 1
}

# _apt_add_pin — write the repo's apt preferences file when it needs one and has none yet.
_apt_add_pin() {
    [[ -n "${AR_PIN}" && ! -e "${AR_PIN}" ]] || return 0
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        info "Would write the apt pin ${AR_PIN}"
        _APT_STALE=1
        return 0
    fi
    printf 'Package: firefox*\nPin: origin packages.mozilla.org\nPin-Priority: 1000\n' \
        | cli_run sudo tee "${AR_PIN}" > /dev/null || return 1
    _APT_STALE=1
}

# _apt_drop_legacy — remove the source file an older version of this channel wrote for APT_REPO (AR_LEGACY): once the
# repo is defined in AR_LIST too, apt warns about every target being configured twice. Sets _APT_STALE=1 when it removed one.
_apt_drop_legacy() {
    [[ -n "${AR_LEGACY}" && -e "${AR_LEGACY}" ]] || return 0
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        info "Would remove the obsolete ${AR_LEGACY}"
    else
        cli_run sudo rm -f "${AR_LEGACY}" || return 1
    fi
    _APT_STALE=1
}

# _apt_remove_repo — remove the vendor apt source, key and pin of APT_REPO, then refresh the index when
# a definition actually went away. A repo shared by several rows (Docker: Engine and Desktop) stays while a
# package of AR_USERS that this row does not remove is still installed.
_apt_remove_repo() {
    local had=0 f user
    for user in ${AR_USERS}; do
        if ! _apt_is_gone "${user}" && _apt_dpkg_installed "${user}"; then
            info "Keeping the ${AR_LABEL} apt source: ${user} is still installed."
            return 0
        fi
    done
    for f in "${AR_LIST}" ${AR_LEGACY:+"${AR_LEGACY}"} "${AR_KEYRING}" ${AR_PIN:+"${AR_PIN}"}; do
        if [[ -e "${f}" ]]; then had=1; fi
    done
    cli_run sudo rm -f "${AR_LIST}" ${AR_LEGACY:+"${AR_LEGACY}"} "${AR_KEYRING}" ${AR_PIN:+"${AR_PIN}"} || return 1
    if [[ "${had}" -eq 1 ]]; then
        cli_run sudo apt-get update || return 1
    fi
}
