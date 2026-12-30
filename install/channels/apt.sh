#!/usr/bin/env bash
# apt channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed). Debian only.
# spec: the package name (or several, separated by spaces: the first is the one that decides "installed"), optionally
# followed by ";" options (see install/channels/README.md):
#   "bat;bin=batcat"   link ~/.local/bin/<row name> to the binary the package installs as <bin>
#   "google-cloud-cli;repo=google"   add the Google Cloud apt source and its pinned key first
#                                    (repo= also takes 1password, helium, mozilla, ngrok, vscode, claude and docker)
#   "ghostty;optional"   warn and skip, instead of failing, when the apt archive has no such package
#   "gitkraken;deb=<https url>;arch=amd64;sha256-amd64=<hex>"   install the .deb downloaded from <url> (no apt repo; the
#                                            upgrade downloads it again); arch= limits it to one architecture;
#                                            "{arch}" in the url stands for the machine's dpkg architecture
#   "<deb row>;sha256-<arch>=<hex>"   REQUIRED with deb=: the sha256 of the pinned .deb for that dpkg architecture
#                                    (amd64, arm64). A missing hash or a mismatch refuses the install, never a prompt.
#   "<deb row>;latest=<https url>"   where `run-manifest.sh --gui --bump` finds the newest build: a url that redirects to the
#                                    versioned .deb, or a release-notes page listing versioned .deb urls (_apt_deb_bump)
#   "docker-ce docker-cli;repo=docker;group=docker"   add the user to the group after the install, remove it on uninstall
#   "docker-desktop;deb=<url>;user-service=docker-desktop"   systemctl --user enable it after the install, disable on uninstall

# shellcheck source=_download.sh
source "$(dirname "${BASH_SOURCE[0]}")/_download.sh"

# shellcheck source=_apt-repos.sh
source "$(dirname "${BASH_SOURCE[0]}")/_apt-repos.sh"

_APT_STALE=0   # 1 once a source was added: the package index must be refreshed before installing
_APT_DEB_STAMP=""   # the vendor's stamp for the deb= download an upgrade just compared, handed on to _apt_install_deb

# "{arch}" in a deb= url: replaced by the machine's dpkg architecture.
_APT_ARCH_TOKEN='{arch}'

# _apt_parse NAME SPEC — set APT_PKGS (all packages), APT_PKG (the first), APT_BIN, APT_REPO, APT_DEB, APT_ARCH,
# APT_GROUP, APT_SERVICE, APT_LATEST, APT_SHA_AMD64, APT_SHA_ARM64 and APT_OPTIONAL from SPEC; return 1 on an invalid value. A spec comes from
# a pulled manifest, so every value that reaches a path or a command is checked.
_apt_parse() {
    local name="$1" spec="$2" main pkg deb_check
    local pkg_re='^[a-z0-9][a-z0-9+.-]*$' bin_re='^[A-Za-z0-9][A-Za-z0-9._+-]*$'
    local deb_re='^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/+-]*\.deb$' arch_re='^[a-z0-9]+$'
    local group_re='^[a-z_][a-z0-9_-]*$' service_re='^[A-Za-z0-9][A-Za-z0-9@:._-]*$' sha_re='^[0-9a-f]{64}$'
    local latest_re='^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/+-]*$'
    main="$(spec_main "${spec}")"
    APT_PKGS=()
    read -r -a APT_PKGS <<<"${main}" || true
    APT_PKG="${APT_PKGS[0]:-}"
    APT_BIN="$(spec_opt "${spec}" bin)" || APT_BIN=""
    APT_REPO="$(spec_opt "${spec}" repo)" || APT_REPO=""
    APT_DEB="$(spec_opt "${spec}" deb)" || APT_DEB=""
    APT_ARCH="$(spec_opt "${spec}" arch)" || APT_ARCH=""
    APT_GROUP="$(spec_opt "${spec}" group)" || APT_GROUP=""
    APT_SERVICE="$(spec_opt "${spec}" user-service)" || APT_SERVICE=""
    APT_LATEST="$(spec_opt "${spec}" latest)" || APT_LATEST=""
    APT_SHA_AMD64="$(spec_opt "${spec}" sha256-amd64)" || APT_SHA_AMD64=""
    APT_SHA_ARM64="$(spec_opt "${spec}" sha256-arm64)" || APT_SHA_ARM64=""
    APT_OPTIONAL=0
    if spec_opt "${spec}" optional >/dev/null; then APT_OPTIONAL=1; fi
    if [[ ${#APT_PKGS[@]} -eq 0 ]]; then
        error "Invalid apt package name: $(printf '%q' "${main}")"
        return 1
    fi
    for pkg in "${APT_PKGS[@]}"; do
        if ! [[ "${pkg}" =~ ${pkg_re} ]]; then
            error "Invalid apt package name: $(printf '%q' "${pkg}")"
            return 1
        fi
    done
    if [[ -n "${APT_BIN}" ]] && ! { [[ "${APT_BIN}" =~ ${bin_re} ]] && [[ "${name}" =~ ${bin_re} ]]; }; then
        error "Invalid bin= option for ${name}: $(printf '%q' "${APT_BIN}")"
        return 1
    fi
    # A bump only rewrites deb= and its hashes, and runs on any host (often macOS): the repo needs the Debian
    # release from /etc/os-release, so it is not loaded then.
    if [[ -n "${APT_REPO}" && "${_APT_BUMPING:-0}" -ne 1 ]]; then
        _apt_repo_load "${APT_REPO}" || return 1
    fi
    deb_check="${APT_DEB//"${_APT_ARCH_TOKEN}"/arch}"
    if [[ -n "${APT_DEB}" ]] && ! [[ "${deb_check}" =~ ${deb_re} && "${deb_check}" != *..* ]]; then
        error "deb= must be an https URL of a .deb file for ${name}: $(printf '%q' "${APT_DEB}")"
        return 1
    fi
    if [[ -n "${APT_ARCH}" ]] && ! { [[ "${APT_ARCH}" =~ ${arch_re} ]] && [[ -n "${APT_DEB}" ]]; }; then
        error "Invalid arch= option for ${name}: $(printf '%q' "${APT_ARCH}") (only with deb=)"
        return 1
    fi
    if [[ -n "${APT_DEB}" && -z "${APT_SHA_AMD64}${APT_SHA_ARM64}" ]]; then
        error "deb= needs a pinned sha256-<arch>= for ${name}: a .deb runs as root and apt does not verify a local file"
        return 1
    fi
    if [[ -z "${APT_DEB}" && -n "${APT_SHA_AMD64}${APT_SHA_ARM64}${APT_LATEST}" ]]; then
        error "sha256-<arch>= and latest= only go with deb= (${name})"
        return 1
    fi
    if [[ -n "${APT_SHA_AMD64}" && ! "${APT_SHA_AMD64}" =~ ${sha_re} ]] || [[ -n "${APT_SHA_ARM64}" && ! "${APT_SHA_ARM64}" =~ ${sha_re} ]]; then
        error "Invalid sha256-<arch>= option for ${name}: expected 64 lowercase hex digits"
        return 1
    fi
    if [[ -n "${APT_LATEST}" ]] && ! [[ "${APT_LATEST}" =~ ${latest_re} && "${APT_LATEST}" != *..* ]]; then
        error "latest= must be an https URL for ${name}: $(printf '%q' "${APT_LATEST}")"
        return 1
    fi
    if [[ -n "${APT_GROUP}" ]] && ! [[ "${APT_GROUP}" =~ ${group_re} ]]; then
        error "Invalid group= option for ${name}: $(printf '%q' "${APT_GROUP}")"
        return 1
    fi
    if [[ -n "${APT_SERVICE}" ]] && ! [[ "${APT_SERVICE}" =~ ${service_re} ]]; then
        error "Invalid user-service= option for ${name}: $(printf '%q' "${APT_SERVICE}")"
        return 1
    fi
}

# _apt_dpkg_installed PKG — true only for a fully installed package (`dpkg -s` also succeeds for a
# removed package whose configuration files remain, which `apt-get remove` leaves behind).
_apt_dpkg_installed() {
    local out
    out="$(dpkg -s "$1" 2>/dev/null)" || return 1
    grep -qx 'Status: install ok installed' <<<"${out}"
}

# _apt_is_installed — true when APT_PKG is installed. For repo=mozilla it must be Mozilla's real Firefox deb:
# Ubuntu's transitional "firefox" stub (which just installs the Snap) also provides /usr/bin/firefox and
# fakes a `1:` epoch to out-rank real repos; Mozilla's real packages never have one, so the epoch tells
# them apart and the row converges on Mozilla's build.
_apt_is_installed() {
    local v
    _apt_dpkg_installed "${APT_PKG}" || return 1
    if [[ "${APT_REPO}" == mozilla ]]; then
        # shellcheck disable=SC2016  # dpkg-query's own field syntax, not a shell expansion
        v="$(dpkg-query -W -f='${Version}' "${APT_PKG}" 2>/dev/null)" || v=""
        [[ -n "${v}" && "${v}" != 1:* ]]
    fi
}

# _apt_has_candidate — true when the package index has an installable version of APT_PKG.
_apt_has_candidate() { apt-cache policy "${APT_PKG}" 2>/dev/null | grep -Eq 'Candidate: [^(]'; }

# _apt_refresh_index — `apt-get update`, once per run (new releases only show up after a refresh). The marker
# lives in the run's scratch dir; without one (a channel sourced on its own) it refreshes every time.
_apt_refresh_index() {
    local marker=""
    if [[ -n "${CLI_CACHE_DIR:-}" ]]; then marker="${CLI_CACHE_DIR}/apt-index-refreshed"; fi
    if [[ -n "${marker}" && -e "${marker}" ]]; then return 0; fi
    cli_run sudo apt-get update || return 1
    if [[ -n "${marker}" ]]; then : >"${marker}"; fi
}

# _apt_is_gone PKG — true when this row removes PKG, or (dry run) an earlier row of the run would have.
_apt_is_gone() {
    local pkg
    for pkg in "${APT_PKGS[@]}"; do
        if [[ "${pkg}" == "$1" ]]; then return 0; fi
    done
    [[ "${MANAGE_DRY_RUN:-0}" -eq 1 && -n "${CLI_CACHE_DIR:-}" && -f "${CLI_CACHE_DIR}/apt-dry-removed" ]] \
        && grep -qxF -- "$1" "${CLI_CACHE_DIR}/apt-dry-removed"
}

# _apt_check_arch NAME — fail unless this machine matches the arch= option (when given).
_apt_check_arch() {
    local arch
    [[ -n "${APT_ARCH}" ]] || return 0
    arch="$(_dl_deb_arch)" || return 1
    if [[ "${arch}" != "${APT_ARCH}" ]]; then
        cli_say error "$1" "" "Only installed here for ${APT_ARCH} (this machine: ${arch})"
        return 1
    fi
}

# _apt_sha ARCH — the pinned sha256 for the dpkg architecture ARCH (empty when the row pins none for it).
_apt_sha() {
    case "$1" in
        amd64) printf '%s\n' "${APT_SHA_AMD64}" ;;
        arm64) printf '%s\n' "${APT_SHA_ARM64}" ;;
    esac
}

# _apt_verify_deb NAME FILE — fail unless FILE has the sha256 the row pins for this machine's architecture. A row
# without a hash for it, or a mismatch (usually a newer vendor build: bump the pin with `run-manifest.sh --gui --bump` and
# review the manifest diff), is refused outright: apt does not check signatures on a local .deb whose maintainer
# scripts run as root, so there is no override and no prompt.
_apt_verify_deb() {
    local want got arch
    arch="$(_dl_deb_arch)" || return 1
    want="$(_apt_sha "${arch}")"
    if [[ -z "${want}" ]]; then
        cli_say error "$1" "" "No pinned sha256 for ${arch} - refusing to install an unverified .deb as root"
        return 1
    fi
    got="$(_dl_sha256 "$2")" || return 1
    if [[ "${got}" != "${want}" ]]; then
        cli_say error "$1" "" "Checksum mismatch - refusing to install"
        error "Expected ${want}"
        error "Actual   ${got}"
        return 1
    fi
    # No line of its own: the summary row reports it ("(latest, checksum verified)"). run-manifest.sh hands the note
    # over through a file because this runs in a subshell.
    if [[ -n "${CLI_CACHE_DIR:-}" ]]; then printf 'checksum verified\n' >"${CLI_CACHE_DIR}/note-$1"; fi
}

# _apt_deb_url — the deb= URL with the architecture token replaced by this machine's dpkg architecture.
_apt_deb_url() {
    local url="${APT_DEB}" arch
    if [[ "${url}" == *"${_APT_ARCH_TOKEN}"* ]]; then
        arch="$(_dl_deb_arch)" || return 1
        url="${url//"${_APT_ARCH_TOKEN}"/${arch}}"
    fi
    printf '%s\n' "${url}"
}

# _apt_deb_pattern URL — print an extended regex matching URL with every all-digit path segment (a vendor build
# number) replaced by "[0-9]+", for finding the newest versioned url in a release-notes page.
_apt_deb_pattern() {
    local url="$1" rest seg out="" host
    rest="${url#https://}"
    host="${rest%%/*}"
    rest="${rest#*/}"
    out="https://$(printf '%s' "${host}" | sed 's/[.+]/\\&/g')"
    while :; do
        seg="${rest%%/*}"
        if [[ "${seg}" =~ ^[0-9]+$ ]]; then out+="/[0-9]+"; else out+="/$(printf '%s' "${seg}" | sed 's/[.+]/\\&/g')"; fi
        [[ "${rest}" == */* ]] || break
        rest="${rest#*/}"
    done
    printf '%s\n' "${out}"
}

# _apt_deb_find_latest — print the newest versioned .deb url for the row (the deb= template, APT_LATEST): the url
# APT_LATEST redirects to when that is a .deb, else the first url in the page APT_LATEST that matches the template.
_apt_deb_find_latest() {
    local eff page tmp url pattern arch deb_re='^https://[A-Za-z0-9.-]+/[A-Za-z0-9._~/+-]*\.deb$'
    eff="$(curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -r 0-0 -o /dev/null -w '%{url_effective}' "${APT_LATEST}")" || eff=""
    if [[ "${eff}" =~ ${deb_re} && "${eff}" != *..* ]]; then
        printf '%s\n' "${eff}"
        return 0
    fi
    tmp="$(mktemp -d)" || return 1
    page="${tmp}/page"
    if ! _dl_https "${APT_LATEST}" "${page}"; then
        rm -rf "${tmp}"
        return 1
    fi
    arch="amd64"
    pattern="$(_apt_deb_pattern "${APT_DEB//"${_APT_ARCH_TOKEN}"/${arch}}")"
    url="$(grep -oE "${pattern}" "${page}" | head -n 1)" || url=""
    rm -rf "${tmp}"
    [[ -n "${url}" ]] || return 1
    if [[ "${APT_DEB}" == *"${_APT_ARCH_TOKEN}"* ]]; then url="${url//${arch}/${_APT_ARCH_TOKEN}}"; fi
    printf '%s\n' "${url}"
}

# _apt_deb_sum URL — the sha256 of the .deb at URL: the vendor's checksums.txt next to it when it lists the file,
# else the hash of the downloaded file.
_apt_deb_sum() {
    local url="$1" tmp sum file="${1##*/}"
    tmp="$(mktemp -d)" || return 1
    sum=""
    if _dl_https "${url%/*}/checksums.txt" "${tmp}/sums" 2>/dev/null; then
        sum="$(awk -v f="${file}" '{ n=$2; sub(/^\*/, "", n); if (n == f && $1 ~ /^[0-9A-Fa-f]{64}$/) { print tolower($1); exit } }' "${tmp}/sums")" || sum=""
    fi
    if [[ -z "${sum}" ]]; then
        if _dl_https "${url}" "${tmp}/deb"; then sum="$(_dl_sha256 "${tmp}/deb")" || sum=""; fi
    fi
    rm -rf "${tmp}"
    [[ "${sum}" =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "${sum}"
}

# _apt_deb_bump SPEC — print SPEC with deb= and every sha256-<arch>= moved to the newest upstream build (found
# through latest=); exit 0, or nonzero when the row has no latest= or the lookup fails. run-manifest.sh --gui --bump writes
# the result back to the manifest, so every upgrade is a reviewable diff.
_apt_deb_bump() {
    local spec="$1" new_url arch part sum out="" sep="" url_a
    local -a parts
    local _APT_BUMPING=1
    _apt_parse bump "${spec}" || return 1
    if [[ -z "${APT_DEB}" || -z "${APT_LATEST}" ]]; then
        error "bump: the row needs deb= and latest="
        return 1
    fi
    new_url="$(_apt_deb_find_latest)" || { error "bump: could not find the newest build at ${APT_LATEST}"; return 1; }
    IFS=';' read -r -a parts <<<"${spec}"
    for part in "${parts[@]}"; do
        case "${part}" in
            deb=*) part="deb=${new_url}" ;;
            sha256-amd64=*|sha256-arm64=*)
                arch="${part#sha256-}"; arch="${arch%%=*}"
                url_a="${new_url//"${_APT_ARCH_TOKEN}"/${arch}}"
                sum="$(_apt_deb_sum "${url_a}")" || { error "bump: no sha256 for ${url_a}"; return 1; }
                part="sha256-${arch}=${sum}" ;;
        esac
        out+="${sep}${part}"
        sep=";"
    done
    printf '%s\n' "${out}"
}

# _apt_install_deb NAME [APT-OPTION...] — download the .deb of deb= over https and install that file with apt, then
# remember the vendor's stamp for it (_APT_DEB_STAMP when the upgrade already asked, else asked here) so the next
# upgrade can skip an unchanged download. The upgrade passes -qq: an already-current .deb otherwise prints apt's
# package-list and dependency chatter.
_apt_install_deb() {
    local tmpdir deb url rc=0 name="$1" stamp="${_APT_DEB_STAMP:-}"
    shift
    _APT_DEB_STAMP=""
    url="$(_apt_deb_url)" || return 1
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        cli_run curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL -o "<deb>" "${url}" || return 1
        cli_run sudo apt-get install -y "$@" "<deb>" || return 1
        return 0
    fi
    # Fail before any download when the row pins no hash for this machine (the hash is checked again on the file).
    if [[ -z "$(_apt_sha "$(_dl_deb_arch)")" ]]; then
        cli_say error "${name}" "" "No pinned sha256 for this architecture - refusing to install an unverified .deb as root"
        return 1
    fi
    if [[ -z "${stamp}" ]]; then stamp="$(_dl_remote_stamp "${url}")" || stamp=""; fi
    # A private 0700 directory, not a fixed /tmp path: a local user could swap a predictable file's contents
    # before `sudo apt-get install` reads it. Explicit cleanup on every exit path, never `trap ... RETURN`.
    tmpdir="$(mktemp -d)" || return 1
    deb="${tmpdir}/${url##*/}"
    if ! _dl_https "${url}" "${deb}"; then
        rm -rf "${tmpdir}"
        cli_say error "${name}" "" "Failed to download ${url##*/}"
        return 1
    fi
    if ! _apt_verify_deb "${name}" "${deb}"; then
        rm -rf "${tmpdir}"
        return 1
    fi
    cli_run sudo apt-get install -y "$@" "${deb}" || rc=1
    rm -rf "${tmpdir}"
    if [[ "${rc}" -eq 0 ]]; then _dl_stamp_set "${name}" "${stamp}"; fi
    return "${rc}"
}

# _apt_link_bin NAME BIN — link ~/.local/bin/NAME to the binary `command -v BIN` finds.
_apt_link_bin() {
    local name="$1" bin="$2" link="${HOME}/.local/bin/$1" target
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then
        info "Would link ${link} to ${bin}"
        return 0
    fi
    target="$(command -v "${bin}")" || target=""
    if [[ "${target}" != /* || "${target}" == "${link}" ]]; then
        cli_say error "${name}" "" "Cannot link: ${bin} was not found on PATH after the install"
        return 1
    fi
    if [[ -L "${link}" ]]; then
        [[ "$(readlink "${link}")" == "${target}" ]] && return 0
    elif [[ -e "${link}" ]]; then
        cli_say error "${name}" "" "Not replacing ${link}: it exists and is not a symlink"
        return 1
    fi
    cli_run mkdir -p "${HOME}/.local/bin" || return 1
    cli_run ln -sfn "${target}" "${link}" || return 1
}

# _apt_unlink_bin NAME BIN EXPECTED — remove ~/.local/bin/NAME only if it points at EXPECTED (where
# _apt_link_bin put it) or at /usr/bin/BIN.
_apt_unlink_bin() {
    local name="$1" bin="$2" expected="$3" link="${HOME}/.local/bin/$1" dest
    [[ -L "${link}" ]] || return 0
    dest="$(readlink "${link}")"
    if [[ "${dest}" == "/usr/bin/${bin}" || ( -n "${expected}" && "${dest}" == "${expected}" ) ]]; then
        cli_run rm -f "${link}" || return 1
    else
        cli_say warning "${name}" "" "Leaving ${link}: it points to ${dest}, not to the package binary"
    fi
}

# _apt_user — the login user the group= option acts on ($USER, else `id -un`), validated.
_apt_user() {
    local user="${USER:-}"
    if [[ -z "${user}" ]]; then user="$(id -un)" || return 1; fi
    if ! [[ "${user}" =~ ${REGEX_USER} ]]; then
        error "Invalid user name for the group= option: $(printf '%q' "${user}")" >&2
        return 1
    fi
    printf '%s\n' "${user}"
}

# _apt_group_add — group=: add the user to the group (it takes effect at the next login).
_apt_group_add() {
    local user
    [[ -n "${APT_GROUP}" ]] || return 0
    user="$(_apt_user)" || return 1
    cli_run sudo usermod -aG "${APT_GROUP}" "${user}" || return 1
    warning "Membership of the ${APT_GROUP} group requires logout/login to take effect."
}

# _apt_group_remove — group=: drop the user from the group; tolerant when the user is not a member.
_apt_group_remove() {
    local user
    [[ -n "${APT_GROUP}" ]] || return 0
    user="$(_apt_user)" || return 1
    cli_run sudo gpasswd -d "${user}" "${APT_GROUP}" 2>/dev/null || true
}

# _apt_service enable|disable — user-service=: the package's user unit; best effort, like the vendor's own steps.
_apt_service() {
    [[ -n "${APT_SERVICE}" ]] || return 0
    cli_run systemctl --user "$1" "${APT_SERVICE}" 2>/dev/null || true
}

channel_installed() {
    _apt_parse "$1" "$2" || return 1
    _apt_is_installed
}

channel_install() {
    _apt_parse "$1" "$2" || return 1
    _APT_STALE=0
    if [[ -n "${APT_DEB}" ]]; then
        _apt_check_arch "$1" || return 1
    fi
    cli_run fix_apt_hooks || return 1
    if [[ -n "${APT_REPO}" ]]; then
        _dl_prereqs ca-certificates curl gnupg || return 1
        _apt_add_repo || return 1
    elif [[ -n "${APT_DEB}" ]]; then
        _dl_prereqs ca-certificates curl || return 1
    fi
    if [[ -n "${APT_DEB}" ]]; then
        # The .deb's own dependencies may come from the repo just added.
        if [[ "${_APT_STALE}" -eq 1 ]]; then
            cli_run sudo apt-get update || return 1
        fi
        _apt_install_deb "$1" || return 1
    else
        # Refresh the index only when a source was just added or the package has no candidate yet.
        if [[ "${_APT_STALE}" -eq 1 ]] || ! _apt_has_candidate; then
            cli_run sudo apt-get update || return 1
        fi
        # Only recent archives carry some packages (Ghostty: Ubuntu 26.04+); say so instead of failing
        # with a bare apt error. 10 = skipped, not a failure (install/channels/README.md).
        if [[ "${APT_OPTIONAL}" -eq 1 && "${MANAGE_DRY_RUN:-0}" -eq 0 ]] && ! _apt_has_candidate; then
            cli_say warning "$1" "" "Not available from this system's apt archive - skipping"
            return 10
        fi
        # Mozilla's pin only steers candidate selection; replacing Ubuntu's transitional stub (its fake
        # `1:` epoch out-ranks every real build) is a downgrade, which apt refuses without a flag.
        if [[ "${APT_REPO}" == mozilla ]]; then
            cli_run sudo apt-get install -y --allow-downgrades "${APT_PKGS[@]}" || return 1
        else
            cli_run sudo apt-get install -y "${APT_PKGS[@]}" || return 1
        fi
    fi
    if [[ -n "${APT_BIN}" ]]; then
        _apt_link_bin "$1" "${APT_BIN}" || return 1
    fi
    _apt_group_add || return 1
    _apt_service enable
}

# channel_refresh NAME SPEC — with --refresh-keys on an installed row: fetch, verify and rewrite the vendor
# repo definition and key (after the vendor rotated its signing key). Rows without repo= have nothing to do.
channel_refresh() {
    _apt_parse "$1" "$2" || return 1
    [[ -n "${APT_REPO}" ]] || return 0
    _APT_STALE=0
    cli_run fix_apt_hooks || return 1
    _dl_prereqs ca-certificates curl gnupg || return 1
    _apt_add_repo || return 1
    if [[ "${_APT_STALE}" -eq 1 ]]; then
        cli_run sudo apt-get update || return 1
    fi
}

# -qq: an up-to-date package otherwise prints apt's package-list and dependency chatter before the row line.
channel_upgrade() {
    _apt_parse "$1" "$2" || return 1
    if [[ -n "${APT_REPO}" ]]; then _apt_drop_legacy || return 1; fi
    if [[ -n "${APT_DEB}" ]]; then
        # No repo carries the package, so apt alone never sees a new release: download the current .deb again.
        _apt_check_arch "$1" || return 1
        cli_run fix_apt_hooks || return 1
        _dl_prereqs ca-certificates curl || return 1
        # Nothing new at the vendor's URL since the last install: skip the (large) download.
        if [[ "${MANAGE_DRY_RUN:-0}" -ne 1 ]]; then
            _APT_DEB_STAMP="$(_dl_remote_stamp "$(_apt_deb_url)")" || _APT_DEB_STAMP=""
            if _dl_stamp_unchanged "$1" "${_APT_DEB_STAMP}"; then _APT_DEB_STAMP=""; return 0; fi
        fi
        if [[ -n "${APT_REPO}" ]]; then
            _apt_refresh_index || return 1
        fi
        _apt_install_deb "$1" -qq || return 1
        return 0
    fi
    _apt_refresh_index || return 1
    cli_run sudo apt-get install -y -qq --only-upgrade "${APT_PKGS[@]}" || return 1
}

channel_uninstall() {
    local expected="" rc=0 pkg present=()
    _apt_parse "$1" "$2" || return 1
    if [[ -n "${APT_BIN}" ]]; then
        expected="$(command -v "${APT_BIN}")" || expected=""
    fi
    # dpkg, not `command -v`: only a package apt installed may be removed with apt. Never purge:
    # the app's configuration stays.
    for pkg in "${APT_PKGS[@]}"; do
        if _apt_dpkg_installed "${pkg}"; then present+=("${pkg}"); fi
    done
    if [[ ${#present[@]} -gt 0 ]]; then
        cli_run sudo apt-get remove -y "${present[@]}" || rc=1
        # A dry run removes nothing, so remember what it would have: a later row's repo check needs it.
        if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 && -n "${CLI_CACHE_DIR:-}" ]]; then
            printf '%s\n' "${present[@]}" >>"${CLI_CACHE_DIR}/apt-dry-removed"
        fi
    else
        cli_say warning "$1" "" "Not installed: ${APT_PKGS[*]}"
    fi
    if [[ "${rc}" -eq 0 && -n "${APT_BIN}" ]]; then
        _apt_unlink_bin "$1" "${APT_BIN}" "${expected}" || rc=1
    fi
    if [[ "${rc}" -eq 0 && ${#present[@]} -gt 0 ]]; then
        _apt_group_remove || rc=1
        _apt_service disable
    fi
    # The repo files go either way, so a failed package removal does not leave a stale source behind.
    if [[ -n "${APT_REPO}" ]]; then
        _apt_remove_repo || rc=1
    fi
    if [[ -n "${APT_DEB}" ]]; then cli_run rm -f "$(_dl_stamp_file "$1")" || rc=1; fi
    return "${rc}"
}

# channel_check NAME SPEC — print the dpkg version; fail if the package is not installed.
channel_check() {
    local out
    _apt_parse "$1" "$2" || return 1
    _apt_is_installed || return 1
    out="$(dpkg -s "${APT_PKG}" | awk '/^Version:/ { print $2; exit }')" || return 1
    [[ -n "${out}" ]] || return 1
    printf '%s\n' "${out}"
}
