#!/usr/bin/env bash
# Tests for install/channels/{apt,npm,asdf,uv}.sh (apt incl. the vendor repos with pinned keys, the downloaded .deb and
# the optional packages), sourced the way run-manifest.sh sources them, against stubbed
# sudo/apt-cache/dpkg/npm/asdf/uv/uname/curl/gpg. The four channels define the same function
# names, so each test loads exactly one of them (use_channel).
# Run: bash tests/test-manifest-apt-npm-asdf.sh [name-substring...]
# MANAGE_DRY_RUN is read by cli_run, not by this file.
# shellcheck disable=SC2034,SC2016,SC2329
# shellcheck source=lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=../bin/functions.sh
source "${BIN_DIR}/functions.sh"

RUN_CLI="${REPO_ROOT}/install/run-manifest.sh"
load_function "${RUN_CLI}" spec_main
load_function "${RUN_CLI}" spec_opt
load_function "${RUN_CLI}" spec_set
load_function "${RUN_CLI}" cli_run
load_function "${RUN_CLI}" cli_say

# use_channel NAME — source install/channels/NAME.sh with the apt directories inside the sandbox.
use_channel() {
    unset ASDF_DATA_DIR
    export CLI_APT_SOURCES_DIR="${TEST_TMP}/etc/sources.list.d"
    export CLI_APT_KEYRINGS_DIR="${TEST_TMP}/usr/keyrings"
    export CLI_APT_PREFS_DIR="${TEST_TMP}/etc/preferences.d"
    unset CLI_CACHE_DIR
    CLI_REFRESH_KEYS=0
    MANAGE_DRY_RUN=0
    # shellcheck disable=SC1090
    source "${REPO_ROOT}/install/channels/$1.sh"
}

# mutating NAME — the calls to stub NAME that are not read-only queries (asdf).
mutating() { calls "$1" | grep -Ev '^(--version|plugin list|list|current|latest)' || true; }

# dpkg_stub [VERSION] — a dpkg that reports every package installed (at VERSION, default 1.2.3-4) and answers
# --print-architecture with $DEB_ARCH (default amd64).
dpkg_stub() {
    stub dpkg "
if [[ \"\$1\" == --print-architecture ]]; then echo \"\${DEB_ARCH:-amd64}\"; exit 0; fi
printf 'Package: x\\nStatus: install ok installed\\nVersion: ${1:-1.2.3-4}\\n'"
}

# -------------------------------------------------------------------------- apt

apt_fixture() {
    use_channel apt
    stub sudo 'exit 0'
    stub apt-cache 'echo "  Candidate: 1.0-1"'
    dpkg_stub
}

t_apt_install_is_sudo_apt_get_install_without_an_index_update_when_a_candidate_exists() {
    apt_fixture
    run channel_install tmux "tmux"
    assert_status 0
    assert_eq "apt-get install -y tmux" "$(calls sudo)"
}

t_apt_install_updates_the_index_first_when_the_package_has_no_candidate() {
    apt_fixture
    stub apt-cache 'echo "  Candidate: (none)"'
    run channel_install tmux "tmux"
    assert_status 0
    assert_eq $'apt-get update\napt-get install -y tmux' "$(calls sudo)"
}

t_apt_install_fixes_the_apt_hooks_before_anything_else() {
    apt_fixture
    fix_apt_hooks() { echo fix_apt_hooks >> "${TEST_TMP}/order"; }
    sudo() { echo "sudo $*" >> "${TEST_TMP}/order"; }
    run channel_install tmux "tmux"
    assert_status 0
    assert_eq $'fix_apt_hooks\nsudo apt-get install -y tmux' "$(cat "${TEST_TMP}/order")"
}

t_apt_upgrade_refreshes_the_index_then_only_upgrades() {
    apt_fixture
    run channel_upgrade tmux "tmux"
    assert_status 0
    assert_eq $'apt-get update\napt-get install -y -qq --only-upgrade tmux' "$(calls sudo)"
}

t_apt_upgrade_refreshes_the_index_once_per_run() {
    apt_fixture
    export CLI_CACHE_DIR="${TEST_TMP}/cache"; mkdir -p "${CLI_CACHE_DIR}"
    run channel_upgrade tmux "tmux"
    run channel_upgrade git "git"
    assert_status 0
    assert_eq $'apt-get update\napt-get install -y -qq --only-upgrade tmux\napt-get install -y -qq --only-upgrade git' "$(calls sudo)"
}

t_apt_uninstall_removes_without_purge() {
    apt_fixture
    run channel_uninstall tmux "tmux"
    assert_status 0
    assert_eq "apt-get remove -y tmux" "$(calls sudo)"
}

t_apt_installed_needs_a_fully_installed_package_and_check_prints_the_dpkg_version() {
    apt_fixture
    channel_installed tmux "tmux" || fail "an installed package must report installed"
    run channel_check tmux "tmux"
    assert_status 0
    assert_eq "1.2.3-4" "${OUT}"
    # a removed package whose config files remain is not installed
    stub dpkg 'printf "Package: x\nStatus: deinstall ok config-files\nVersion: 1.2.3-4\n"'
    ! channel_installed tmux "tmux" || fail "config-files only must not count as installed"
    run channel_check tmux "tmux"
    assert_status 1
    stub dpkg 'exit 1'
    ! channel_installed tmux "tmux" || fail "an unknown package must not report installed"
    assert_eq "" "$(channel_installed tmux tmux 2>&1)" "installed must print nothing"
}

t_apt_dry_run_changes_and_calls_nothing() {
    apt_fixture
    stub curl 'exit 0'; stub gpg 'exit 0'; stub batcat 'exit 0'
    MANAGE_DRY_RUN=1
    local op
    for op in install upgrade uninstall; do
        run "channel_${op}" bat "bat;bin=batcat;repo=google"
        assert_status 0
    done
    run channel_install bat "bat;bin=batcat;repo=google"
    assert_out_has "Would run: sudo apt-get install -y bat"
    assert_not_called sudo
    assert_not_called curl
    assert_not_called gpg
    assert_missing "${HOME}/.local"
    assert_missing "${CLI_APT_SOURCES_DIR}"
    assert_missing "${CLI_APT_KEYRINGS_DIR}"
}

t_apt_bin_option_links_the_row_name_to_the_installed_binary() {
    apt_fixture
    stub batcat 'exit 0'
    run channel_install bat "bat;bin=batcat"
    assert_status 0
    assert_eq "apt-get install -y bat" "$(calls sudo)"
    assert_symlink "${HOME}/.local/bin/bat" "${STUB_DIR}/batcat"
    run channel_install bat "bat;bin=batcat"     # idempotent
    assert_status 0
}

t_apt_bin_option_never_replaces_a_regular_file() {
    apt_fixture
    stub batcat 'exit 0'
    mkdir -p "${HOME}/.local/bin"
    echo mine > "${HOME}/.local/bin/bat"
    run channel_install bat "bat;bin=batcat"
    assert_status 1
    assert_out_has "is not a symlink"
    assert_file_is "${HOME}/.local/bin/bat" "mine"
}

t_apt_bin_option_fails_when_the_binary_is_missing_after_install() {
    apt_fixture
    PATH="${STUB_DIR}:/usr/bin:/bin"
    run channel_install bat "bat;bin=nonexistent-binary"
    assert_status 1
    assert_out_has "was not found"
}

t_apt_uninstall_removes_the_bin_link_only_when_it_points_where_the_channel_put_it() {
    apt_fixture
    stub batcat 'exit 0'
    mkdir -p "${HOME}/.local/bin"
    ln -s "${STUB_DIR}/batcat" "${HOME}/.local/bin/bat"
    run channel_uninstall bat "bat;bin=batcat"
    assert_status 0
    assert_eq "apt-get remove -y bat" "$(calls sudo)"
    assert_missing "${HOME}/.local/bin/bat"

    ln -s /somewhere/else "${HOME}/.local/bin/bat"
    run channel_uninstall bat "bat;bin=batcat"
    assert_status 0
    assert_symlink "${HOME}/.local/bin/bat" /somewhere/else
}

t_apt_rejects_a_hostile_package_bin_or_repo() {
    apt_fixture
    local spec
    for spec in 'Bad Pkg' '-oAPT::x=1' 'pkg/../x' 'pkg;bin=../x' 'pkg;bin=a b' 'pkg;repo=evil' '$(id)'; do
        run channel_install name "${spec}"
        assert_status 1
        run channel_uninstall name "${spec}"
        assert_status 1
    done
    run channel_install 'bad/name' "pkg;bin=batcat"
    assert_status 1
    assert_not_called sudo
}

t_apt_commands_that_fail_make_the_channel_fail() {
    apt_fixture
    stub sudo 'exit 100'
    run channel_install tmux "tmux"
    assert_status 1
    run channel_upgrade tmux "tmux"
    assert_status 1
    run channel_uninstall tmux "tmux"
    assert_status 1
}

# google_fixture — a sudo that writes under the sandbox and logs every step to one ordered file.
google_fixture() {
    use_channel apt
    GOOGLE_FPR=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
    : > "${TEST_TMP}/order"
    printf 'pub:-:2048:1:C0BA5CE6DC6315A3:1::::-:::scSC::::::23::0:\nfpr:::::::::%s:\n' "${GOOGLE_FPR}" > "${TEST_TMP}/gpg.out"
    dpkg_stub
    stub sudo '
echo "sudo $*" >> "$TEST_TMP/order"
[[ -n "${FAIL_SUDO:-}" && "$1 $2" == "${FAIL_SUDO}"* ]] && exit 100
case "$1" in
    tee) cat > "${@: -1}" ;;
    install) if [[ "$2" == -m && "$4" == -d ]]; then mkdir -p "$5"; else cp "$4" "$5"; fi ;;
    rm) shift; /bin/rm "$@" ;;
esac
exit 0'
    stub curl 'echo "curl $*" >> "$TEST_TMP/order"; out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; echo KEYDATA > "$out"'
    stub gpg 'echo "gpg $*" >> "$TEST_TMP/order"; if [[ "$*" == *--dearmor* ]]; then cat; else cat "$TEST_TMP/gpg.out"; fi'
    stub apt-cache 'echo "  Candidate: 1.0-1"'
    mkdir -p "${CLI_APT_SOURCES_DIR}"   # exists on a real system
    GLIST="${CLI_APT_SOURCES_DIR}/google-cloud-sdk.list"
    GKEYRING="${CLI_APT_KEYRINGS_DIR}/cloud.google.gpg"
}

# order_of PATTERN — line number in the order log of the first line containing PATTERN.
order_of() {
    local n
    n="$(grep -nF -m1 -- "$1" "${TEST_TMP}/order" | cut -d: -f1)"
    [[ -n "${n}" ]] || fail "not in the order log: $1"$'\n'"$(cat "${TEST_TMP}/order")"
    printf '%s\n' "${n}"
}

t_apt_repo_google_adds_the_pinned_key_and_source_before_the_index_update_and_install() {
    google_fixture
    fix_apt_hooks() { echo fix_apt_hooks >> "${TEST_TMP}/order"; }
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 0
    assert_file_is "${GKEYRING}" KEYDATA
    assert_file_is "${GLIST}" "deb [signed-by=${GKEYRING}] https://packages.cloud.google.com/apt cloud-sdk main"
    local hooks curl pin dearmor key list update install
    hooks="$(order_of fix_apt_hooks)"
    curl="$(order_of "curl --proto =https --proto-redir =https --tlsv1.2 -fsSL -o")"
    pin="$(order_of "gpg --show-keys")"
    dearmor="$(order_of "gpg --dearmor")"
    key="$(order_of "sudo install -m 0644")"
    list="$(order_of "sudo tee ${GLIST}")"
    update="$(order_of "sudo apt-get update")"
    install="$(order_of "sudo apt-get install -y google-cloud-cli")"
    (( hooks < curl && curl < pin && pin < dearmor && dearmor < key && key < list && list < update && update < install )) \
        || fail "wrong order: $(cat "${TEST_TMP}/order")"
    [[ "$(cat "${TEST_TMP}/order")" == *"https://packages.cloud.google.com/apt/doc/apt-key.gpg"* ]] \
        || fail "key not fetched from Google"
}

# key_file_stubs — sudo and gpg stubs that record the file `gpg --show-keys` checked last and the one `sudo install`
# was given (with the mode of its directory at that moment); `gpg --dearmor` writes marker bytes so the two differ.
key_file_stubs() {
    stub sudo '
echo "sudo $*" >> "$TEST_TMP/order"
case "$1" in
    tee) cat > "${@: -1}" ;;
    install) if [[ "$2" == -m && "$4" == -d ]]; then mkdir -p "$5"; else
        echo "$4" >> "$TEST_TMP/installed-src"
        { stat -c %a "$(dirname "$4")" 2>/dev/null || stat -f %Lp "$(dirname "$4")"; } >> "$TEST_TMP/installed-dirmode"
        cp "$4" "$5"; fi ;;
esac
exit 0'
    stub gpg '
if [[ "$*" == *--dearmor* ]]; then cat; echo DEARMORED; exit 0; fi
f="${@: -1}"
echo "$f" > "$TEST_TMP/checked-last"
if [[ -n "${GPG_BAD_DEARMORED:-}" && "$(cat "$f")" == *DEARMORED* ]]; then printf "pub:-:2048:1:AAAA:1::::-:::scSC::::::23::0:\nfpr:::::::::DEADBEEF:\n"; else cat "$TEST_TMP/gpg.out"; fi'
}

t_apt_repo_key_files_live_in_a_private_mktemp_directory_and_the_checked_file_is_the_installed_one() {
    google_fixture
    key_file_stubs
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 0
    local src dir
    src="$(cat "${TEST_TMP}/installed-src")"
    dir="$(dirname "${src}")"
    assert_eq "${src}" "$(cat "${TEST_TMP}/checked-last")" "the fingerprint is checked on the exact file that is installed"
    assert_eq 700 "$(cat "${TEST_TMP}/installed-dirmode")" "a private directory, not a shared /tmp path"
    assert_missing "${dir}" "the key directory is removed afterwards"
    assert_file_is "${GKEYRING}" $'KEYDATA\nDEARMORED'
    # a second run gets another, unpredictable directory
    rm -f "${GKEYRING}" "${GLIST}" "${TEST_TMP}/installed-src"
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    [[ "$(dirname "$(cat "${TEST_TMP}/installed-src")")" != "${dir}" ]] || fail "the key directory name repeated: ${dir}"
}

t_apt_repo_refuses_a_dearmored_file_whose_fingerprint_differs_even_when_the_download_matched() {
    google_fixture
    key_file_stubs
    export GPG_BAD_DEARMORED=1
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 1
    assert_out_has "fingerprint mismatch"
    assert_missing "${GKEYRING}"
    assert_missing "${GLIST}"
    assert_missing "${TEST_TMP}/installed-src"
    [[ "$(cat "${TEST_TMP}/order")" != *"apt-get"* ]] || fail "apt-get must not run"
}

t_apt_repo_google_chrome_uses_the_package_own_paths_and_google_s_pinned_signing_key() {
    google_fixture
    gpg_says EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796
    run channel_install google-chrome-stable "google-chrome-stable;repo=google-chrome"
    assert_status 0
    assert_file_is "${CLI_APT_KEYRINGS_DIR}/google-chrome.gpg" KEYDATA
    assert_file_is "${CLI_APT_SOURCES_DIR}/google-chrome.sources" "Types: deb
URIs: https://dl.google.com/linux/chrome-stable/deb/
Suites: stable
Components: main
Architectures: amd64
Signed-By: ${CLI_APT_KEYRINGS_DIR}/google-chrome.gpg"
    [[ "$(cat "${TEST_TMP}/order")" == *"https://dl.google.com/linux/linux_signing_key.pub"* ]] || fail "key not fetched from Google"
    gpg_says 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
    rm -f "${CLI_APT_SOURCES_DIR}/google-chrome.sources" "${CLI_APT_KEYRINGS_DIR}/google-chrome.gpg"
    run channel_install google-chrome-stable "google-chrome-stable;repo=google-chrome"
    assert_status 1
    assert_out_has "fingerprint mismatch"
    assert_missing "${CLI_APT_SOURCES_DIR}/google-chrome.sources"
}

t_apt_repo_google_with_a_different_key_installs_nothing() {
    google_fixture
    printf 'pub:-:2048:1:AAAA:1::::-:::scSC::::::23::0:\nfpr:::::::::DEADBEEF:\n' > "${TEST_TMP}/gpg.out"
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 1
    assert_out_has "fingerprint mismatch"
    assert_missing "${GLIST}"
    assert_missing "${GKEYRING}"
    assert_not_called apt-cache
    [[ "$(cat "${TEST_TMP}/order")" != *"apt-get"* ]] || fail "apt-get must not run after a key mismatch"
    [[ "$(cat "${TEST_TMP}/order")" != *"--dearmor"* ]] || fail "an untrusted key must never be dearmored"
}

t_apt_repo_google_with_an_extra_key_in_the_download_is_refused() {
    google_fixture
    printf 'pub:-:2048:1:BBBB:1::::-:::scSC::::::23::0:\nfpr:::::::::EVIL:\n' >> "${TEST_TMP}/gpg.out"
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 1
    assert_missing "${GKEYRING}"
}

t_apt_repo_google_failed_download_installs_nothing() {
    google_fixture
    stub curl 'exit 22'
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 1
    assert_missing "${GLIST}"
    assert_not_called gpg
}

t_apt_repo_google_existing_source_is_not_fetched_again() {
    google_fixture
    mkdir -p "$(dirname "${GLIST}")" "$(dirname "${GKEYRING}")"
    echo mine > "${GLIST}"; echo mine > "${GKEYRING}"
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 0
    assert_not_called curl
    assert_file_is "${GLIST}" mine
    [[ "$(cat "${TEST_TMP}/order")" != *"apt-get update"* ]] || fail "no index update needed"
}

t_apt_repo_google_uninstall_removes_package_source_and_key() {
    google_fixture
    mkdir -p "$(dirname "${GLIST}")" "$(dirname "${GKEYRING}")"
    echo x > "${GLIST}"; echo x > "${GKEYRING}"
    run channel_uninstall google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 0
    assert_missing "${GLIST}"
    assert_missing "${GKEYRING}"
    local remove update
    remove="$(order_of "sudo apt-get remove -y google-cloud-cli")"
    update="$(order_of "sudo apt-get update")"
    (( remove < update )) || fail "the index refresh must follow the removal"
    [[ "$(cat "${TEST_TMP}/order")" != *purge* ]] || fail "never purge"
}

t_apt_repo_google_uninstall_dry_run_keeps_source_and_key() {
    google_fixture
    mkdir -p "$(dirname "${GLIST}")" "$(dirname "${GKEYRING}")"
    echo x > "${GLIST}"; echo x > "${GKEYRING}"
    MANAGE_DRY_RUN=1
    run channel_uninstall google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 0
    assert_exists "${GLIST}"
    assert_exists "${GKEYRING}"
    assert_eq "" "$(cat "${TEST_TMP}/order")" "nothing may run"
}

# -------------------------------------------------------------------------- apt: vendor repos, .deb, optional

# KEYLINE — "id|package|list file|keyring file|fingerprint|key url|source line" of every vendor repo except Google
# (@KR@ is the keyring path), written out here on purpose: these pins are what the channel must keep.
VENDOR_REPOS='claude|claude-desktop|claude-desktop.list|claude-desktop-archive-keyring.asc|31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE|https://downloads.claude.ai/claude-desktop/key.asc|deb [arch=amd64,arm64 signed-by=@KR@] https://downloads.claude.ai/claude-desktop/apt/stable stable main
1password|1password|1password.sources|1password-archive-keyring.gpg|3FEF9748469ADBE15DA7CA80AC2D62742012EA22|https://downloads.1password.com/linux/keys/1password.asc|Types: deb\nURIs: https://downloads.1password.com/linux/debian/amd64\nSuites: stable\nComponents: main\nArchitectures: amd64\nSigned-By: @KR@
google-chrome|google-chrome-stable|google-chrome.sources|google-chrome.gpg|EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796|https://dl.google.com/linux/linux_signing_key.pub|Types: deb\nURIs: https://dl.google.com/linux/chrome-stable/deb/\nSuites: stable\nComponents: main\nArchitectures: amd64\nSigned-By: @KR@
helium|helium-bin|helium.list|helium.gpg|BE677C1989D35EAB2C5F26C9351601AD01D6378E|https://raw.githubusercontent.com/imputnet/helium-linux/main/pubkey.asc|deb [arch=amd64,arm64 signed-by=@KR@] https://pkg.helium.computer/deb stable main
mozilla|firefox|mozilla.list|packages.mozilla.org.gpg|35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3|https://packages.mozilla.org/apt/repo-signing-key.gpg|deb [signed-by=@KR@] https://packages.mozilla.org/apt mozilla main
ngrok|ngrok|ngrok.list|ngrok-archive-keyring.gpg|F0271FCF712CF2E39901F1A30E61D3BBAAEE37FE|https://ngrok-agent.s3.amazonaws.com/ngrok.asc|deb [signed-by=@KR@] https://ngrok-agent.s3.amazonaws.com bookworm main
vscode|code|vscode.list|microsoft-archive-keyring.gpg|BC528686B50D79E339D3721CEB3E94ADBE1229CF|https://packages.microsoft.com/keys/microsoft.asc|deb [arch=amd64,arm64,armhf signed-by=@KR@] https://packages.microsoft.com/repos/code stable main'

# gpg_says FPR — make the stubbed gpg report one primary key with that fingerprint.
gpg_says() { printf 'pub:-:2048:1:AAAA:1::::-:::scSC::::::23::0:\nfpr:::::::::%s:\n' "$1" > "${TEST_TMP}/gpg.out"; }

t_apt_every_vendor_repo_is_added_with_its_pinned_key_and_source_line_before_the_index_update_and_install() {
    google_fixture
    local id pkg list keyring fpr url line update install flag
    while IFS='|' read -r id pkg list keyring fpr url line; do
        : > "${TEST_TMP}/order"
        gpg_says "${fpr}"
        run channel_install "${pkg}" "${pkg};repo=${id}"
        assert_status 0
        assert_file_is "${CLI_APT_KEYRINGS_DIR}/${keyring}" KEYDATA
        assert_file_is "${CLI_APT_SOURCES_DIR}/${list}" "$(printf '%b' "${line//@KR@/${CLI_APT_KEYRINGS_DIR}/${keyring}}")"
        [[ "$(cat "${TEST_TMP}/order")" == *"--proto =https --proto-redir =https --tlsv1.2 -fsSL -o"*"${url}"* ]] \
            || fail "${id}: key not fetched from ${url} over pinned https: $(cat "${TEST_TMP}/order")"
        update="$(order_of "sudo apt-get update")"
        flag=""
        if [[ "${id}" == mozilla ]]; then flag="--allow-downgrades "; fi
        install="$(order_of "sudo apt-get install -y ${flag}${pkg}")"
        (( update < install )) || fail "${id}: the index update must precede the install"
    done <<<"${VENDOR_REPOS}"
}

t_apt_a_vendor_key_with_another_fingerprint_is_refused_for_every_repo_and_nothing_is_written() {
    google_fixture
    local id pkg list keyring fpr url line
    while IFS='|' read -r id pkg list keyring fpr url line; do
        : > "${TEST_TMP}/order"
        gpg_says DEADBEEF
        run channel_install "${pkg}" "${pkg};repo=${id}"
        assert_status 1
        assert_out_has "GPG key fingerprint mismatch"
        assert_out_has "DEADBEEF"
        assert_missing "${CLI_APT_KEYRINGS_DIR}/${keyring}"
        assert_missing "${CLI_APT_SOURCES_DIR}/${list}"
        [[ "$(cat "${TEST_TMP}/order")" != *"apt-get update"* && "$(cat "${TEST_TMP}/order")" != *"--dearmor"* ]] \
            || fail "${id}: an untrusted key must never be dearmored or lead to an apt call"
    done <<<"${VENDOR_REPOS}"
}

t_apt_the_1password_source_follows_the_machine_architecture() {
    google_fixture
    gpg_says 3FEF9748469ADBE15DA7CA80AC2D62742012EA22
    export DEB_ARCH=arm64
    run channel_install 1password "1password;repo=1password"
    assert_status 0
    assert_file_is "${CLI_APT_SOURCES_DIR}/1password.sources" "$(printf 'Types: deb\nURIs: https://downloads.1password.com/linux/debian/arm64\nSuites: stable\nComponents: main\nArchitectures: arm64\nSigned-By: %s' "${CLI_APT_KEYRINGS_DIR}/1password-archive-keyring.gpg")"
}

# The 1password.list an older version of this channel wrote duplicates the 1password.sources the package itself
# writes (apt warns about every target twice), so install, upgrade and uninstall all remove it.
t_apt_the_legacy_1password_list_is_removed_on_install_upgrade_and_uninstall() {
    google_fixture
    gpg_says 3FEF9748469ADBE15DA7CA80AC2D62742012EA22
    local legacy="${CLI_APT_SOURCES_DIR}/1password.list"
    mkdir -p "${CLI_APT_SOURCES_DIR}"
    echo old > "${legacy}"
    run channel_install 1password "1password;repo=1password"
    assert_status 0
    assert_missing "${legacy}"
    assert_exists "${CLI_APT_SOURCES_DIR}/1password.sources"
    echo old > "${legacy}"
    run channel_upgrade 1password "1password;repo=1password"
    assert_status 0
    assert_missing "${legacy}"
    assert_exists "${CLI_APT_SOURCES_DIR}/1password.sources"
    echo old > "${legacy}"
    run channel_uninstall 1password "1password;repo=1password"
    assert_missing "${legacy}"
    assert_missing "${CLI_APT_SOURCES_DIR}/1password.sources"
}

t_apt_an_existing_vendor_repo_is_left_alone_unless_the_keys_are_refreshed() {
    google_fixture
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo mine > "${CLI_APT_SOURCES_DIR}/ngrok.list"; echo mine > "${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg"
    run channel_install ngrok "ngrok;repo=ngrok"
    assert_status 0
    assert_not_called curl
    assert_file_is "${CLI_APT_SOURCES_DIR}/ngrok.list" mine

    # --refresh-keys: fetch and verify the key again and rewrite both files
    CLI_REFRESH_KEYS=1
    gpg_says F0271FCF712CF2E39901F1A30E61D3BBAAEE37FE
    run channel_install ngrok "ngrok;repo=ngrok"
    assert_status 0
    assert_file_is "${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg" KEYDATA
    assert_file_is "${CLI_APT_SOURCES_DIR}/ngrok.list" "deb [signed-by=${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg] https://ngrok-agent.s3.amazonaws.com bookworm main"
    echo mine > "${CLI_APT_SOURCES_DIR}/ngrok.list"
    gpg_says WRONGFPR
    run channel_install ngrok "ngrok;repo=ngrok"
    assert_status 1
    assert_out_has "GPG key fingerprint mismatch"
    assert_file_is "${CLI_APT_SOURCES_DIR}/ngrok.list" mine
}

t_apt_channel_refresh_rewrites_the_repo_of_an_installed_row_and_ignores_rows_without_one() {
    google_fixture
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo stale > "${CLI_APT_SOURCES_DIR}/ngrok.list"; echo stale > "${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg"
    CLI_REFRESH_KEYS=1
    gpg_says F0271FCF712CF2E39901F1A30E61D3BBAAEE37FE
    run channel_refresh ngrok "ngrok;repo=ngrok"
    assert_status 0
    assert_file_is "${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg" KEYDATA
    assert_eq $'apt-get update' "$(calls sudo | grep apt-get)" "the index is refreshed, nothing is installed"
    : > "${TEST_TMP}/calls-sudo"
    run channel_refresh tmux "tmux"
    assert_status 0
    assert_not_called sudo
}

t_apt_mozilla_writes_its_pin_once_and_replaces_ubuntus_stub_with_downgrades_allowed() {
    google_fixture
    mkdir -p "${CLI_APT_PREFS_DIR}"
    gpg_says 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
    run channel_install firefox "firefox;repo=mozilla"
    assert_status 0
    assert_file_is "${CLI_APT_PREFS_DIR}/mozilla-firefox" $'Package: firefox*\nPin: origin packages.mozilla.org\nPin-Priority: 1000'
    assert_eq $'apt-get update\napt-get install -y --allow-downgrades firefox' "$(calls sudo | grep apt-get)"
    echo mine > "${CLI_APT_PREFS_DIR}/mozilla-firefox"
    run channel_install firefox "firefox;repo=mozilla"
    assert_file_is "${CLI_APT_PREFS_DIR}/mozilla-firefox" mine
}

t_apt_firefox_from_ubuntus_snap_stub_does_not_count_as_installed() {
    apt_fixture
    local spec="firefox;repo=mozilla"
    stub dpkg-query 'printf "1:1.0snap1"'
    ! channel_installed firefox "${spec}" || fail "the epoch-1 transitional stub is not Mozilla's build"
    stub dpkg-query 'printf ""'
    ! channel_installed firefox "${spec}" || fail "no version, not installed"
    stub dpkg-query 'printf "128.0.3"'
    channel_installed firefox "${spec}" || fail "a real Mozilla version must count"
    run channel_check firefox "${spec}"
    assert_status 0
    # a plain apt row has no such check: the stub's version is just a version
    stub dpkg-query 'printf "1:1.0snap1"'
    channel_installed firefox "firefox" || fail "only repo=mozilla looks at the epoch"
}

t_apt_an_optional_package_without_a_candidate_is_skipped_with_status_10_and_a_message() {
    apt_fixture
    stub apt-cache 'echo "ghostty:"; echo "  Installed: (none)"; echo "  Candidate: (none)"'
    run channel_install ghostty "ghostty;optional"
    assert_status 10
    assert_out_row ghostty "Not available from this system's apt archive - skipping"
    assert_eq "apt-get update" "$(calls sudo)" "the index is refreshed before judging, nothing is installed"
    stub apt-cache 'echo "ghostty:"; echo "  Candidate: 1.2.3-1"'
    : > "${TEST_TMP}/calls-sudo"
    run channel_install ghostty "ghostty;optional"
    assert_status 0
    assert_eq "apt-get install -y ghostty" "$(calls sudo)"
    stub apt-cache 'echo "  Candidate: (none)"'
    run channel_install ghostty "ghostty"
    [[ "${STATUS}" -ne 10 ]] || fail "without the option a missing candidate is left to apt"
}

t_apt_repo_and_deb_installs_ensure_the_prerequisites_in_one_call_and_only_when_missing() {
    google_fixture
    gpg_says 35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
    stub dpkg 'if [[ "$1" == --print-architecture ]]; then echo amd64; exit 0; fi; [[ "$2" == curl ]] && exit 1; exit 0'     # only curl missing
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_status 0
    assert_eq "apt-get install -y curl" "$(calls sudo | sed -n 1p)"
    rm -f "${GLIST}" "${GKEYRING}"; : > "${TEST_TMP}/calls-sudo"
    stub dpkg 'if [[ "$1" == --print-architecture ]]; then echo amd64; exit 0; fi; exit 1'
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    assert_eq "apt-get install -y ca-certificates curl gnupg" "$(calls sudo | sed -n 1p)"
    rm -f "${GLIST}" "${GKEYRING}"; : > "${TEST_TMP}/calls-sudo"
    dpkg_stub
    run channel_install google-cloud-cli "google-cloud-cli;repo=google"
    [[ "$(calls sudo)" != *ca-certificates* && "$(calls sudo)" != *"install -y curl"* ]] || fail "nothing was missing: $(calls sudo)"
    # a plain package needs no download prerequisites
    stub dpkg 'exit 1'
    : > "${TEST_TMP}/calls-sudo"
    run channel_install tmux "tmux"
    assert_eq "apt-get install -y tmux" "$(calls sudo)"
}

t_apt_uninstall_removes_the_package_then_the_repo_files_and_pin_then_refreshes_the_index_for_every_repo() {
    google_fixture
    mkdir -p "${CLI_APT_KEYRINGS_DIR}" "${CLI_APT_PREFS_DIR}"
    local id pkg list keyring fpr url line want
    while IFS='|' read -r id pkg list keyring fpr url line; do
        : > "${TEST_TMP}/calls-sudo"
        echo x > "${CLI_APT_SOURCES_DIR}/${list}"; echo x > "${CLI_APT_KEYRINGS_DIR}/${keyring}"
        want="rm -f ${CLI_APT_SOURCES_DIR}/${list} ${CLI_APT_KEYRINGS_DIR}/${keyring}"
        if [[ "${id}" == 1password ]]; then want="rm -f ${CLI_APT_SOURCES_DIR}/${list} ${CLI_APT_SOURCES_DIR}/1password.list ${CLI_APT_KEYRINGS_DIR}/${keyring}"; fi
        if [[ "${id}" == mozilla ]]; then echo x > "${CLI_APT_PREFS_DIR}/mozilla-firefox"; want+=" ${CLI_APT_PREFS_DIR}/mozilla-firefox"; fi
        run channel_uninstall "${pkg}" "${pkg};repo=${id}"
        assert_status 0
        assert_eq $'apt-get remove -y '"${pkg}"$'\n'"${want}"$'\napt-get update' "$(calls sudo)" "${id}: calls"
        assert_missing "${CLI_APT_SOURCES_DIR}/${list}"
        assert_missing "${CLI_APT_KEYRINGS_DIR}/${keyring}"
    done <<<"${VENDOR_REPOS}"
    assert_missing "${CLI_APT_PREFS_DIR}/mozilla-firefox"
}

t_apt_uninstall_drops_the_repo_files_even_when_the_package_removal_fails() {
    google_fixture
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo x > "${CLI_APT_SOURCES_DIR}/ngrok.list"; echo x > "${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg"
    stub sudo '[[ "$1 $2" == "apt-get remove" ]] && exit 100; [[ "$1" == rm ]] && { shift; /bin/rm "$@"; }; exit 0'
    run channel_uninstall ngrok "ngrok;repo=ngrok"
    assert_status 1
    assert_missing "${CLI_APT_SOURCES_DIR}/ngrok.list"
    assert_missing "${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg"
}

t_apt_uninstall_of_a_package_apt_did_not_install_only_removes_the_repo_files_and_updates_only_if_any_existed() {
    google_fixture
    stub dpkg 'exit 1'
    stub ngrok 'exit 0'            # a manual install on PATH
    run channel_uninstall ngrok "ngrok;repo=ngrok"
    assert_status 0
    assert_out_row ngrok "Not installed: ngrok"
    assert_eq "rm -f ${CLI_APT_SOURCES_DIR}/ngrok.list ${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg" "$(calls sudo)" "no remove, no update when no repo file existed"
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo x > "${CLI_APT_SOURCES_DIR}/ngrok.list"
    : > "${TEST_TMP}/calls-sudo"
    run channel_uninstall ngrok "ngrok;repo=ngrok"
    assert_eq $'rm -f '"${CLI_APT_SOURCES_DIR}/ngrok.list ${CLI_APT_KEYRINGS_DIR}/ngrok-archive-keyring.gpg"$'\napt-get update' "$(calls sudo)"
}

# deb_fixture — a stub curl that "downloads" a .deb, and a sudo that records the file apt was given.
DEB_URL="https://release.gitkraken.dev/gkd/production/normal/linux/x64/12.8.0/abc123/gitkraken-amd64.deb"

# sha_of_text TEXT — the sha256 of a file holding TEXT and a newline (what the stubbed downloads write with echo).
sha_of_text() { printf '%s\n' "$1" > "${TEST_TMP}/sha-ref"; _dl_sha256 "${TEST_TMP}/sha-ref"; }

deb_fixture() {
    apt_fixture
    DEB_SPEC="gitkraken;deb=${DEB_URL};arch=amd64;sha256-amd64=$(sha_of_text DEB)"
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done; echo DEB > "$out"'
    stub sudo 'if [[ "$1 $2" == "apt-get install" ]]; then deb="${@: -1}"; echo "$deb" > "$TEST_TMP/deb-path"; [[ -f "$deb" ]] && cp "$deb" "$TEST_TMP/deb-copy"; fi; exit 0'
}

t_apt_deb_is_downloaded_over_pinned_https_installed_as_a_file_and_cleaned_up() {
    deb_fixture
    run channel_install gitkraken "${DEB_SPEC}"
    assert_status 0
    local path; path="$(<"${TEST_TMP}/deb-path")"
    [[ "${path}" == */gitkraken-amd64.deb ]] || fail "unexpected install target: ${path}"
    assert_file_is "${TEST_TMP}/deb-copy" DEB
    assert_missing "$(dirname "${path}")"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"${DEB_URL}"* ]] \
        || fail "wrong download: $(calls curl)"
}

t_apt_deb_row_without_a_pinned_sha256_is_refused_before_any_download_or_sudo() {
    deb_fixture
    local spec
    for spec in "gitkraken;deb=${DEB_URL};arch=amd64" "gitkraken;deb=${DEB_URL};arch=amd64;sha256-env=GK_SHA" "gitkraken;deb=${DEB_URL};arch=amd64;sha256-amd64=" ; do
        GK_SHA="$(sha_of_text DEB)" run channel_install gitkraken "${spec}"
        assert_status 1
        assert_out_has "needs a pinned sha256"
        GK_SHA="$(sha_of_text DEB)" run channel_upgrade gitkraken "${spec}"
        assert_status 1
    done
    # a hash for the other architecture does not cover this machine
    run channel_install gitkraken "gitkraken;deb=${DEB_URL};sha256-arm64=$(sha_of_text DEB)"
    assert_status 1
    assert_out_has "No pinned sha256 for this architecture"
    assert_not_called curl
    assert_not_called sudo
}

t_apt_deb_sha256_mismatch_is_refused_without_any_prompt_or_override() {
    deb_fixture
    local other
    other="$(sha_of_text OTHER)"
    confirm() { echo asked > "${TEST_TMP}/confirm-called"; return 0; }
    export CLI_ASSUME_YES=1
    run channel_install gitkraken "gitkraken;deb=${DEB_URL};arch=amd64;sha256-amd64=${other}"
    assert_status 1
    assert_out_row gitkraken "Checksum mismatch"
    assert_out_has "Expected ${other}"
    assert_out_has "Actual   $(sha_of_text DEB)"
    assert_missing "${TEST_TMP}/confirm-called"
    assert_not_called sudo
    run channel_upgrade gitkraken "gitkraken;deb=${DEB_URL};arch=amd64;sha256-amd64=${other}"
    assert_status 1
    assert_missing "${TEST_TMP}/confirm-called"
    assert_not_called sudo
}

t_apt_deb_with_the_pinned_sha256_installs_and_uppercase_or_short_pins_are_invalid() {
    deb_fixture
    export CLI_CACHE_DIR="${TEST_TMP}/cache"; mkdir -p "${CLI_CACHE_DIR}"
    run channel_install gitkraken "${DEB_SPEC}"
    assert_status 0
    assert_file_is "${CLI_CACHE_DIR}/note-gitkraken" "checksum verified"
    local bad
    for bad in "$(sha_of_text DEB | tr 'a-f' 'A-F')" abc123 "$(sha_of_text DEB)0"; do
        run channel_install gitkraken "gitkraken;deb=${DEB_URL};arch=amd64;sha256-amd64=${bad}"
        assert_status 1
        assert_out_has "Invalid sha256"
    done
}

t_apt_bump_follows_the_redirect_of_latest_and_rewrites_url_and_hash_only() {
    deb_fixture
    local new="https://release.gitkraken.dev/gkd/production/normal/linux/x64/12.9.0/def456/gitkraken-amd64.deb"
    stub curl 'out=""; w=0; while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift ;; -w) w=1 ;; esac; shift; done
if [[ "$w" == 1 ]]; then printf "%s" "'"${new}"'"; exit 0; fi
echo NEWDEB > "$out"'
    local spec="${DEB_SPEC};latest=https://release.gitkraken.com/linux/gitkraken-amd64.deb"
    run _apt_deb_bump "${spec}"
    assert_status 0
    assert_eq "gitkraken;deb=${new};arch=amd64;sha256-amd64=$(sha_of_text NEWDEB);latest=https://release.gitkraken.com/linux/gitkraken-amd64.deb" "${OUT}"
    assert_not_called sudo
    run _apt_deb_bump "${DEB_SPEC}"
    assert_status 1
    assert_out_has "needs deb= and latest="
}

t_apt_bump_scrapes_the_newest_versioned_url_from_a_page_and_takes_hashes_from_checksums_txt() {
    deb_fixture
    stub curl 'out=""; url=""; w=0; while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift ;; -w) w=1 ;; https://*) url="$1" ;; esac; shift; done
if [[ "$w" == 1 ]]; then printf "%s" "$url"; exit 0; fi
case "$url" in
    */release-notes/) printf "<a href=\"https://d.example/linux/main/amd64/250000/x-amd64.deb?utm=1\">new</a> <a href=\"https://d.example/linux/main/amd64/249122/x-amd64.deb\">old</a>" > "$out" ;;
    */250000/checksums.txt) printf "%s *x-amd64.deb\n%s *x-arm64.deb\n" '"$(sha_of_text A)"' '"$(sha_of_text B)"' > "$out" ;;
    *) exit 22 ;;
esac'
    local spec old
    old="$(sha_of_text OLD)"
    spec="x;deb=https://d.example/linux/main/{arch}/249122/x-{arch}.deb;sha256-amd64=${old};sha256-arm64=${old};latest=https://d.example/release-notes/"
    run _apt_deb_bump "${spec}"
    assert_status 0
    assert_eq "x;deb=https://d.example/linux/main/{arch}/250000/x-{arch}.deb;sha256-amd64=$(sha_of_text A);sha256-arm64=$(sha_of_text B);latest=https://d.example/release-notes/" "${OUT}"
    # a repo= row (docker-desktop) bumps on any host: the repo needs /etc/os-release and is not loaded for a bump
    run _apt_deb_bump "x;repo=docker;${spec#x;}"
    assert_status 0
    assert_out_has "x;repo=docker;deb=https://d.example/linux/main/{arch}/250000/x-{arch}.deb"
    stub curl 'exit 22'
    run _apt_deb_bump "${spec}"
    assert_status 1
}

t_apt_deb_with_an_arch_limit_refuses_other_architectures_before_any_download_or_sudo() {
    deb_fixture
    export DEB_ARCH=arm64
    run channel_install gitkraken "${DEB_SPEC}"
    assert_status 1
    assert_out_row gitkraken "Only installed here for amd64 (this machine: arm64)"
    run channel_upgrade gitkraken "${DEB_SPEC}"
    assert_status 1
    # an already installed package still counts as installed on another architecture (the limit only guards downloads)
    channel_installed gitkraken "${DEB_SPEC}" || fail "an installed amd64-only package must report installed on arm64"
    assert_not_called curl
    assert_not_called sudo
}

t_apt_deb_reports_a_failed_download_or_a_failed_install_and_removes_the_download() {
    deb_fixture
    stub curl 'exit 22'
    run channel_install gitkraken "${DEB_SPEC}"
    assert_status 1
    assert_out_row gitkraken "Failed to download"
    assert_not_called sudo
    deb_fixture
    stub sudo 'echo "$4" > "$TEST_TMP/deb-path"; exit 100'
    run channel_install gitkraken "${DEB_SPEC}"
    assert_status 1
    assert_missing "$(dirname "$(<"${TEST_TMP}/deb-path")")"
}

t_apt_deb_upgrade_downloads_the_current_package_again_without_an_index_update() {
    deb_fixture
    run channel_upgrade gitkraken "${DEB_SPEC}"
    assert_status 0
    assert_eq "DEB" "$(<"${TEST_TMP}/deb-copy")"
    [[ "$(<"${TEST_TMP}/deb-path")" == */gitkraken-amd64.deb ]] || fail "not installed from the download"
    [[ "$(calls sudo)" == *"apt-get install -y -qq "*gitkraken-amd64.deb ]] || fail "the re-download upgrade must run apt quietly: $(calls sudo)"
}

t_apt_deb_dry_run_downloads_and_installs_nothing() {
    deb_fixture
    MANAGE_DRY_RUN=1
    run channel_install gitkraken "${DEB_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl --proto =https"
    assert_out_has "Would run: sudo apt-get install -y <deb>"
    assert_not_called curl
    assert_not_called sudo
}

t_apt_rejects_a_hostile_deb_url_arch_group_service_or_checksum_variable() {
    deb_fixture
    local spec
    for spec in 'x;deb=http://example.org/x.deb' 'x;deb=https://example.org/x.tar.gz' 'x;deb=https://example.org/../x.deb' 'x;deb=https://example.org/a b.deb' \
        'x;deb=https://example.org/{arch}/../x.deb' 'x;deb=https://example.org/{evil}.deb' \
        'x;arch=amd64' 'x;deb=https://example.org/x.deb;arch=am d64' \
        'x;group=Bad' 'x;group=-x' 'x;group=a b' 'x;user-service=a b' 'x;user-service=../x' \
        'x;sha256-amd64=aaaa' 'x;deb=https://example.org/x.deb' 'x;deb=https://example.org/x.deb;sha256-amd64=XYZ' \
        'x;deb=https://example.org/x.deb;sha256-amd64=ZZ;latest=http://example.org/x' 'x;deb=https://example.org/x.deb;latest=http://example.org/x'; do
        run channel_install x "${spec}"
        assert_status 1
        run channel_uninstall x "${spec}"
        assert_status 1
    done
    assert_not_called curl
    assert_not_called sudo
}

# -------------------------------------------------------------------------- apt: Docker (repo=docker, several packages, group, user unit)

# docker_fixture — google_fixture plus an Ubuntu os-release, the pinned Docker key in the stubbed gpg, a user and systemctl.
# The Docker apt source and key keep the paths Docker documents, so an install made before the manifest rows
# existed (docker.sources, /etc/apt/keyrings/docker.asc) is recognised.
docker_fixture() {
    google_fixture
    DOCKER_FPR=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
    printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "${TEST_TMP}/os-release"
    export CLI_OS_RELEASE="${TEST_TMP}/os-release" USER=tester
    gpg_says "${DOCKER_FPR}"
    stub systemctl 'echo "systemctl $*" >> "$TEST_TMP/order"'
    fix_apt_hooks() { echo fix_apt_hooks >> "${TEST_TMP}/order"; }
    DLIST="${CLI_APT_SOURCES_DIR}/docker.sources"
    DKEY="${CLI_APT_KEYRINGS_DIR}/docker.asc"
    ENGINE_PKGS="docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
    ENGINE_SPEC="${ENGINE_PKGS};repo=docker;group=docker"
    # the stubbed curl writes KEYDATA for every download, the .deb included
    DESKTOP_SHA="$(sha_of_text KEYDATA)"
    DESKTOP_SPEC="docker-desktop;repo=docker;deb=https://desktop.docker.com/linux/main/{arch}/249122/docker-desktop-{arch}.deb;sha256-amd64=${DESKTOP_SHA};sha256-arm64=${DESKTOP_SHA};user-service=docker-desktop"
}

# dpkg_pkgs PKG... — a dpkg that reports exactly these packages installed (and answers --print-architecture).
dpkg_pkgs() {
    local p
    mkdir -p "${TEST_TMP}/dpkgs"
    rm -f "${TEST_TMP}/dpkgs"/*
    for p in "$@"; do echo "1.${#p}" > "${TEST_TMP}/dpkgs/${p}"; done
    stub dpkg '
if [[ "$1" == --print-architecture ]]; then echo "${DEB_ARCH:-amd64}"; exit 0; fi
[[ "$1" == -s && -e "$TEST_TMP/dpkgs/$2" ]] || exit 1
printf "Package: %s\nStatus: install ok installed\nVersion: %s\n" "$2" "$(<"$TEST_TMP/dpkgs/$2")"'
}

t_apt_docker_picks_the_ubuntu_or_the_debian_repo_and_the_release_codename() {
    use_channel apt
    printf 'ID=ubuntu\nVERSION_CODENAME=jammy\n' > "${TEST_TMP}/os1"
    printf 'ID=linuxmint\nID_LIKE="ubuntu debian"\nUBUNTU_CODENAME=jammy\nVERSION_CODENAME=wilma\n' > "${TEST_TMP}/os2"
    printf 'ID=debian\nVERSION_CODENAME=bookworm\n' > "${TEST_TMP}/os3"
    printf 'ID=raspbian\nID_LIKE=debian\n' > "${TEST_TMP}/os4"
    assert_eq "ubuntu jammy" "$(_apt_docker_os "${TEST_TMP}/os1")"
    assert_eq "ubuntu jammy" "$(_apt_docker_os "${TEST_TMP}/os2")" "an Ubuntu derivative uses the ubuntu repo and Ubuntu's codename"
    assert_eq "debian bookworm" "$(_apt_docker_os "${TEST_TMP}/os3")"
    assert_eq "debian " "$(_apt_docker_os "${TEST_TMP}/os4")" "a Debian-family distro uses the debian repo"
}

t_apt_repo_docker_adds_the_pinned_armored_key_and_deb822_source_before_the_index_update_install_and_group() {
    docker_fixture
    export DEB_ARCH=arm64
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 0
    assert_file_is "${DKEY}" KEYDATA
    assert_file_is "${DLIST}" "Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: jammy
Components: stable
Architectures: arm64
Signed-By: ${DKEY}"
    local order hooks curl pin key list update install group
    order="$(cat "${TEST_TMP}/order")"
    [[ "${order}" == *"--proto =https --proto-redir =https --tlsv1.2 -fsSL -o"*"https://download.docker.com/linux/ubuntu/gpg"* ]] || fail "key fetch: ${order}"
    [[ "${order}" != *"sudo curl"* ]] || fail "curl must never run as root"
    [[ "${order}" != *"--dearmor"* ]] || fail "Docker's key is installed armored, as Docker documents"
    [[ "${order}" == *"sudo install -m 0755 -d ${CLI_APT_KEYRINGS_DIR}"* ]] || fail "keyring dir not created: ${order}"
    hooks="$(order_of fix_apt_hooks)"
    curl="$(order_of "curl --proto")"
    pin="$(order_of "gpg --show-keys")"
    key="$(order_of "sudo install -m 0644")"
    list="$(order_of "sudo tee ${DLIST}")"
    update="$(order_of "sudo apt-get update")"
    install="$(order_of "sudo apt-get install -y ${ENGINE_PKGS}")"
    group="$(order_of "sudo usermod -aG docker tester")"
    (( hooks < curl && curl < pin && pin < key && key < list && list < update && update < install && install < group )) \
        || fail "wrong order: ${order}"
    assert_out_has "requires logout/login"
}

t_apt_repo_docker_on_plain_debian_uses_the_debian_repo_and_its_codename() {
    docker_fixture
    printf 'ID=debian\nVERSION_CODENAME=bookworm\n' > "${CLI_OS_RELEASE}"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 0
    [[ "$(cat "${TEST_TMP}/order")" == *"https://download.docker.com/linux/debian/gpg"* ]] || fail "wrong key url"
    assert_file_is "${DLIST}" "Types: deb
URIs: https://download.docker.com/linux/debian
Suites: bookworm
Components: stable
Architectures: amd64
Signed-By: ${DKEY}"
}

t_apt_repo_docker_refuses_another_key_or_an_extra_key_and_installs_nothing() {
    docker_fixture
    gpg_says DEADBEEF
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
    assert_out_has "GPG key fingerprint mismatch"
    assert_out_has "DEADBEEF"
    assert_missing "${DKEY}"
    assert_missing "${DLIST}"
    gpg_says "${DOCKER_FPR}"
    printf 'pub:-:255:22:BBBB:1:::-:::scESC::::::23::0:\nfpr:::::::::EVIL:\n' >> "${TEST_TMP}/gpg.out"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
    assert_missing "${DKEY}"
    [[ "$(cat "${TEST_TMP}/order")" != *"apt-get"* && "$(cat "${TEST_TMP}/order")" != *usermod* ]] \
        || fail "nothing may be installed after a key mismatch: $(cat "${TEST_TMP}/order")"
}

t_apt_the_pinned_docker_fingerprint_is_a_full_40_digit_key_id_written_in_the_channel() {
    docker_fixture
    [[ "${DOCKER_FPR}" =~ ^[0-9A-F]{40}$ ]] || fail "not a full fingerprint: ${DOCKER_FPR}"
    grep -qF "AR_FPR=\"${DOCKER_FPR}\"" "${REPO_ROOT}/install/channels/_apt-repos.sh" || fail "_apt-repos.sh does not pin ${DOCKER_FPR}"
}

t_apt_repo_docker_without_a_release_codename_is_refused_before_anything_runs() {
    docker_fixture
    printf 'ID=debian\n' > "${CLI_OS_RELEASE}"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
    assert_out_has "Cannot tell which Docker apt repo"
    assert_not_called sudo
    assert_not_called curl
    printf 'ID=debian\nVERSION_CODENAME="../x"\n' > "${CLI_OS_RELEASE}"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
    assert_not_called sudo
}

t_apt_repo_docker_existing_source_is_not_fetched_again_and_still_gets_its_packages() {
    docker_fixture
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo mine > "${DLIST}"; echo mine > "${DKEY}"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 0
    assert_not_called curl
    assert_file_is "${DLIST}" mine
    [[ "$(cat "${TEST_TMP}/order")" != *"apt-get update"* ]] || fail "no index update needed"
    assert_eq $'apt-get install -y '"${ENGINE_PKGS}"$'\nusermod -aG docker tester' "$(calls sudo)"
}

t_apt_a_failed_package_install_adds_no_group_and_a_failed_group_add_fails_the_row() {
    docker_fixture
    export FAIL_SUDO="apt-get install"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
    [[ "$(cat "${TEST_TMP}/order")" != *usermod* ]] || fail "no group change after a failed install"
    export FAIL_SUDO="usermod"
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
}

t_apt_group_option_needs_a_valid_user_name() {
    docker_fixture
    USER="bad user" run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 1
    assert_out_has "Invalid user name"
    [[ "$(cat "${TEST_TMP}/order")" != *usermod* ]] || fail "usermod must not run for an invalid user"
}

t_apt_several_packages_install_upgrade_and_report_through_the_first_one() {
    apt_fixture
    local spec="pkg-a pkg-b pkg-c"
    run channel_install multi "${spec}"
    assert_status 0
    run channel_upgrade multi "${spec}"
    assert_status 0
    assert_eq $'apt-get install -y pkg-a pkg-b pkg-c\napt-get update\napt-get install -y -qq --only-upgrade pkg-a pkg-b pkg-c' "$(calls sudo)"
    dpkg_pkgs pkg-a
    channel_installed multi "${spec}" || fail "the first package decides installed"
    run channel_check multi "${spec}"
    assert_eq "1.5" "${OUT}"
    dpkg_pkgs pkg-b pkg-c
    ! channel_installed multi "${spec}" || fail "without the first package the row is not installed"
}

t_apt_uninstall_of_several_packages_removes_those_that_are_installed_in_one_call_never_purge() {
    docker_fixture
    dpkg_pkgs docker-ce docker-ce-cli containerd.io docker-compose-plugin
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo x > "${DLIST}"; echo x > "${DKEY}"
    run channel_uninstall docker-engine "${ENGINE_SPEC}"
    assert_status 0
    assert_eq $'apt-get remove -y docker-ce docker-ce-cli containerd.io docker-compose-plugin\ngpasswd -d tester docker\nrm -f '"${DLIST} ${DKEY}"$'\napt-get update' "$(calls sudo)"
    assert_missing "${DLIST}"
    assert_missing "${DKEY}"
    [[ "$(cat "${TEST_TMP}/order")" != *purge* ]] || fail "never purge"
}

t_apt_uninstall_survives_a_user_that_is_not_in_the_group_and_keeps_the_group_when_the_removal_fails() {
    docker_fixture
    dpkg_pkgs docker-ce
    export FAIL_SUDO="gpasswd"
    run channel_uninstall docker-engine "${ENGINE_SPEC}"
    assert_status 0
    export FAIL_SUDO="apt-get remove"
    : > "${TEST_TMP}/order"
    run channel_uninstall docker-engine "${ENGINE_SPEC}"
    assert_status 1
    [[ "$(cat "${TEST_TMP}/order")" != *gpasswd* ]] || fail "the group stays while the package removal failed"
}

t_apt_uninstall_without_the_package_leaves_the_group_alone() {
    docker_fixture
    dpkg_pkgs
    run channel_uninstall docker-engine "${ENGINE_SPEC}"
    assert_status 0
    assert_out_has "Not installed: docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
    [[ "$(cat "${TEST_TMP}/order")" != *gpasswd* ]] || fail "gpasswd without a removed package"
}

t_apt_deb_with_a_repo_adds_the_source_first_substitutes_the_arch_and_enables_the_user_unit() {
    docker_fixture
    run channel_install docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    assert_file_is "${DKEY}" KEYDATA
    assert_exists "${DLIST}"
    local order update dl install path
    order="$(cat "${TEST_TMP}/order")"
    [[ "${order}" == *"https://desktop.docker.com/linux/main/amd64/249122/docker-desktop-amd64.deb"* ]] || fail "wrong download: ${order}"
    [[ "${order}" == *"--proto =https --proto-redir =https --tlsv1.2"* ]] || fail "download not pinned to https"
    update="$(order_of "sudo apt-get update")"
    dl="$(order_of "docker-desktop-amd64.deb")"
    install="$(grep -nE 'sudo apt-get install -y .*/docker-desktop-amd64\.deb$' "${TEST_TMP}/order" | cut -d: -f1)"
    [[ -n "${install}" ]] || fail "the .deb was not handed to apt as a file: ${order}"
    (( update < dl && dl < install )) || fail "the repo index must be refreshed before the .deb is installed: ${order}"
    path="$(sed -n 's/^sudo apt-get install -y \(.*\.deb\)$/\1/p' "${TEST_TMP}/order")"
    assert_missing "$(dirname "${path}")"
    assert_eq "--user enable docker-desktop" "$(calls systemctl)"
}

t_apt_deb_arch_placeholder_follows_the_machine_architecture() {
    docker_fixture
    export DEB_ARCH=arm64
    run channel_install docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    [[ "$(cat "${TEST_TMP}/order")" == *"https://desktop.docker.com/linux/main/arm64/249122/docker-desktop-arm64.deb"* ]] || fail "wrong download: $(cat "${TEST_TMP}/order")"
    grep -qE 'sudo apt-get install -y .*/docker-desktop-arm64\.deb$' "${TEST_TMP}/order" || fail "wrong file installed"
}

t_apt_deb_checksum_is_verified_before_apt_sees_the_file_and_a_mismatch_has_no_override() {
    docker_fixture
    export CLI_CACHE_DIR="${TEST_TMP}/cache"; mkdir -p "${CLI_CACHE_DIR}"
    run channel_install docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    assert_file_is "${CLI_CACHE_DIR}/note-docker-desktop" "checksum verified"
    assert_out_lacks "Checksum verified"
    assert_out_lacks "unverified"
    grep -qE 'sudo apt-get install -y .*\.deb$' "${TEST_TMP}/order" || fail "not installed"

    : > "${TEST_TMP}/order"; : > "${TEST_TMP}/calls-systemctl"
    local wrong="${DESKTOP_SPEC//${DESKTOP_SHA}/$(sha_of_text WRONG)}"
    confirm() { echo asked > "${TEST_TMP}/confirm-called"; return 0; }
    CLI_ASSUME_YES=1 run channel_install docker-desktop "${wrong}"
    assert_status 1
    assert_out_row docker-desktop "Checksum mismatch"
    assert_out_has "Expected $(sha_of_text WRONG)"
    assert_missing "${TEST_TMP}/confirm-called"
    ! grep -qE 'sudo apt-get install -y .*\.deb$' "${TEST_TMP}/order" || fail "a .deb with a wrong checksum must never reach apt"
    assert_eq "" "$(calls systemctl)" "no user unit after a refused install"
}

t_apt_deb_with_a_repo_upgrade_refreshes_the_index_once_then_downloads_again() {
    docker_fixture
    CLI_CACHE_DIR="${TEST_TMP}/cache"; mkdir -p "${CLI_CACHE_DIR}"
    run channel_upgrade docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    local update install
    update="$(order_of "sudo apt-get update")"
    install="$(order_of "sudo apt-get install")"
    (( update < install )) || fail "wrong order: $(cat "${TEST_TMP}/order")"
    run channel_upgrade docker-desktop "${DESKTOP_SPEC}"
    assert_eq 1 "$(grep -c 'sudo apt-get update' "${TEST_TMP}/order")" "one index refresh per run"
}

# The vendor's ETag decides whether an upgrade downloads the .deb again: unchanged since the last install skips the
# download, the index refresh and apt; a new ETag (or none known) downloads and installs.
t_apt_deb_upgrade_skips_the_download_while_the_vendors_stamp_is_unchanged() {
    docker_fixture
    stub curl 'echo "curl $*" >> "$TEST_TMP/order"
if [[ "$*" == *-fsSIL* ]]; then printf "HTTP/2 200\r\netag: \"%s\"\r\ncontent-length: 5\r\n\r\n" "$(cat "$TEST_TMP/etag")"; exit 0; fi
out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; echo KEYDATA > "$out"'
    echo v1 > "${TEST_TMP}/etag"
    run channel_install docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    : > "${TEST_TMP}/order"
    run channel_upgrade docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    ! grep -qE ' -o |apt-get (update|install)' "${TEST_TMP}/order" || fail "an unchanged .deb was fetched or installed: $(cat "${TEST_TMP}/order")"
    echo v2 > "${TEST_TMP}/etag"; : > "${TEST_TMP}/order"
    run channel_upgrade docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    grep -q 'sudo apt-get install' "${TEST_TMP}/order" || fail "a new stamp must download and install: $(cat "${TEST_TMP}/order")"
    : > "${TEST_TMP}/order"
    run channel_upgrade docker-desktop "${DESKTOP_SPEC}"
    ! grep -q 'sudo apt-get install' "${TEST_TMP}/order" || fail "the new stamp was not remembered"
    run channel_uninstall docker-desktop "${DESKTOP_SPEC}"
    [[ ! -e "$(_dl_stamp_file docker-desktop)" ]] || fail "uninstall must forget the stamp"
}

t_apt_deb_with_a_repo_uninstall_removes_the_package_disables_the_user_unit_then_the_source() {
    docker_fixture
    dpkg_pkgs docker-desktop
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo x > "${DLIST}"; echo x > "${DKEY}"
    run channel_uninstall docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    assert_eq $'apt-get remove -y docker-desktop\nrm -f '"${DLIST} ${DKEY}"$'\napt-get update' "$(calls sudo)"
    assert_eq "--user disable docker-desktop" "$(calls systemctl)"
    assert_missing "${DLIST}"
}

t_apt_a_shared_repo_stays_while_another_row_of_it_is_still_installed() {
    docker_fixture
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo x > "${DLIST}"; echo x > "${DKEY}"
    dpkg_pkgs docker-ce docker-desktop
    run channel_uninstall docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    assert_out_has "Keeping the Docker apt source: docker-ce is still installed."
    assert_exists "${DLIST}"
    assert_exists "${DKEY}"
    assert_eq "apt-get remove -y docker-desktop" "$(calls sudo)" "no repo removal and no index refresh"
    dpkg_pkgs docker-desktop
    : > "${TEST_TMP}/calls-sudo"
    run channel_uninstall docker-engine "${ENGINE_SPEC}"
    assert_status 0
    assert_out_has "Keeping the Docker apt source: docker-desktop is still installed."
    assert_exists "${DLIST}"
    assert_eq "" "$(calls sudo)"
}

t_apt_docker_dry_run_reports_every_step_and_changes_nothing() {
    docker_fixture
    MANAGE_DRY_RUN=1
    run channel_install docker-engine "${ENGINE_SPEC}"
    assert_status 0
    assert_out_has "Would add the Docker apt source"
    assert_out_has "Would run: sudo apt-get install -y ${ENGINE_PKGS}"
    assert_out_has "Would run: sudo usermod -aG docker tester"
    run channel_install docker-desktop "${DESKTOP_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl --proto =https --proto-redir =https --tlsv1.2 -fsSL -o <deb> https://desktop.docker.com/linux/main/amd64/249122/docker-desktop-amd64.deb"
    assert_out_has "Would run: systemctl --user enable docker-desktop"
    dpkg_pkgs docker-ce docker-desktop
    mkdir -p "${CLI_APT_KEYRINGS_DIR}"
    echo x > "${DLIST}"; echo x > "${DKEY}"
    CLI_CACHE_DIR="${TEST_TMP}/cache"; mkdir -p "${CLI_CACHE_DIR}"
    run channel_uninstall docker-desktop "${DESKTOP_SPEC}"
    assert_out_has "Would run: sudo apt-get remove -y docker-desktop"
    assert_out_has "Would run: systemctl --user disable docker-desktop"
    assert_out_has "Keeping the Docker apt source"
    run channel_uninstall docker-engine "${ENGINE_SPEC}"
    assert_out_has "Would run: sudo apt-get remove -y docker-ce"
    assert_out_has "Would run: sudo gpasswd -d tester docker"
    assert_out_has "Would run: sudo rm -f ${DLIST} ${DKEY}"
    assert_exists "${DLIST}"
    assert_exists "${DKEY}"
    assert_not_called sudo
    assert_not_called curl
    assert_not_called gpg
    assert_not_called systemctl
}

t_apt_a_deb_may_be_combined_with_a_repo() {
    docker_fixture
    _apt_parse x "x;deb=https://example.org/{arch}/x-{arch}.deb;repo=google;sha256-amd64=$(sha_of_text A)" || fail "repo= and deb= must combine"
    assert_eq "https://example.org/{arch}/x-{arch}.deb" "${APT_DEB}"
    assert_eq google "${APT_REPO}"
}

# -------------------------------------------------------------------------- npm

npm_fixture() {
    use_channel npm
    stub uname 'echo Linux'
    stub npm 'echo "prefix=${NPM_CONFIG_PREFIX:-}" >> "$TEST_TMP/npm-env"; exit 0'
}

t_npm_install_update_uninstall_use_global_commands_with_the_local_prefix_on_linux() {
    npm_fixture
    run channel_install claude-code "@anthropic-ai/claude-code@2.1.358"
    assert_status 0
    run channel_upgrade claude-code "@anthropic-ai/claude-code@2.1.358"
    assert_status 0
    run channel_uninstall claude-code "@anthropic-ai/claude-code@2.1.358"
    assert_status 0
    # the upgrade first asks npm which version is installed (ls), and installs the pinned one (never `npm update`)
    assert_eq $'install -g @anthropic-ai/claude-code@2.1.358\nls -g --depth=0 --json\ninstall -g @anthropic-ai/claude-code@2.1.358\nuninstall -g @anthropic-ai/claude-code' "$(calls npm)"
    assert_eq "$(printf 'prefix=%s\n' "${HOME}/.local" "${HOME}/.local" "${HOME}/.local" "${HOME}/.local")" "$(cat "${TEST_TMP}/npm-env")"
}

t_npm_installs_the_pinned_version_or_else_the_newest() {
    npm_fixture
    run channel_install azurite "azurite;locate=az"
    assert_status 0
    assert_eq "install -g azurite" "$(calls npm)"
    : >"${TEST_TMP}/calls-npm"
    run channel_install azurite "azurite@3.38.0;locate=az"
    assert_status 0
    assert_eq "install -g azurite@3.38.0" "$(calls npm)"
    # removing a row never needs its pin
    run channel_uninstall azurite "azurite"
    assert_status 0
}

t_npm_upgrade_does_nothing_on_the_pinned_version_and_moves_any_other_version_to_the_pin() {
    npm_fixture
    stub npm 'case "$*" in "ls -g --depth=0 --json") printf "{\n \"dependencies\": {\n  \"azurite\": {\n   \"version\": \"%s\"\n  }\n }\n}\n" "$INSTALLED" ;; esac; exit 0'
    INSTALLED=3.38.0 run channel_upgrade azurite "azurite@3.38.0"
    assert_status 0
    assert_eq "ls -g --depth=0 --json" "$(calls npm)"
    : >"${TEST_TMP}/calls-npm"
    INSTALLED=3.99.0 run channel_upgrade azurite "azurite@3.38.0"
    assert_status 0
    assert_eq $'ls -g --depth=0 --json\ninstall -g azurite@3.38.0' "$(calls npm)"
}

t_npm_unpinned_upgrade_installs_only_a_newer_release() {
    npm_fixture
    stub npm 'case "$*" in "view azurite version") echo 3.99.0 ;; "ls -g --depth=0 --json") printf "{\n \"dependencies\": {\n  \"azurite\": {\n   \"version\": \"%s\"\n  }\n }\n}\n" "$INSTALLED" ;; esac; exit 0'
    INSTALLED=3.99.0 run channel_upgrade azurite "azurite"
    assert_status 0
    assert_eq $'view azurite version\nls -g --depth=0 --json' "$(calls npm)"
    : >"${TEST_TMP}/calls-npm"
    INSTALLED=3.38.0 run channel_upgrade azurite "azurite"
    assert_status 0
    assert_eq "install -g azurite@3.99.0" "$(calls npm | tail -1)"
}

t_npm_bump_pins_the_newest_registry_version_and_keeps_the_other_options() {
    npm_fixture
    stub npm 'case "$1" in view) echo 9.9.9 ;; esac'
    run _npm_bump "azurite@3.38.0;locate=az"
    assert_status 0
    assert_eq "azurite@9.9.9;locate=az" "${OUT}"
    assert_eq "view azurite version" "$(calls npm)"
    run _npm_bump "@anthropic-ai/claude-code"
    assert_eq "@anthropic-ai/claude-code" "${OUT}" "an unpinned row stays unpinned"
    stub npm 'echo "not a version"'
    run _npm_bump "azurite@3.38.0"
    assert_status 1
    stub npm 'exit 1'
    run _npm_bump "azurite@3.38.0"
    assert_status 1
}

t_npm_does_not_set_a_prefix_outside_linux() {
    npm_fixture
    stub uname 'echo Darwin'
    run channel_install opencode "opencode-ai@1.0.0"
    assert_status 0
    assert_eq "prefix=" "$(cat "${TEST_TMP}/npm-env")"
}

t_npm_package_name_rule() {
    npm_fixture
    local ok bad
    for ok in opencode-ai@1.0.0 azurite@3.38.0 @openai/codex@0.1.2 @anthropic-ai/claude-code@2.1.358 a.b_c-d@10.20.30 @s/x.y@1.0.0-rc.1; do
        run channel_install n "${ok}"
        assert_status 0
    done
    for bad in "" "-g" "--prefix=/etc" "@scope" "@/x" "@scope/" "a/b" "../x" "./x" ".hidden" "_x" \
        "Foo" "foo bar" '$(id)' "git+https://x/y.git" "https://x/y.tgz" "file:../x" "@a/b/c" "foo*" "Foo@1.0.0" "-g@1.0.0" \
        "git+https://x/y.git@1.0.0" "foo@@1.0.0" "@1.0.0"; do
        run channel_install n "${bad}"
        assert_status 1
        assert_out_has "Invalid npm package name"
        run channel_uninstall n "${bad}"
        assert_status 1
    done
    assert_eq "6" "$(calls npm | wc -l | tr -d ' ')" "only the 6 valid installs may reach npm"
    : >"${TEST_TMP}/calls-npm"
    for bad in "foo@latest" "foo@^1.0.0" "foo@1.0" "foo@1.2.3.4" "foo@v1.0.0" "foo@1.0.0 --ignore-scripts" 'foo@$(id)' "foo@https://x/y.tgz" "foo@file:../x" "foo@1.0.0/x"; do
        run channel_install n "${bad}"
        assert_status 1
        assert_out_has "Invalid npm package version"
    done
    assert_not_called npm
}

t_npm_name_longer_than_214_characters_is_rejected() {
    npm_fixture
    run channel_install n "$(printf 'a%.0s' $(seq 1 215))"
    assert_status 1
    assert_not_called npm
}

t_npm_dry_run_reports_and_runs_nothing() {
    npm_fixture
    MANAGE_DRY_RUN=1
    run channel_install opencode "opencode-ai@1.0.0"
    assert_status 0
    assert_out_has "Would run: npm install -g opencode-ai@1.0.0"
    run channel_upgrade opencode "opencode-ai@1.0.0"
    assert_out_has "Would run: npm install -g opencode-ai@1.0.0"
    run channel_uninstall opencode "opencode-ai"
    assert_out_has "Would run: npm uninstall -g opencode-ai"
    assert_not_called npm
}

# no_system_npm — a PATH with the stubs and the system dirs but no npm (skips if the system has one).
no_system_npm() {
    PATH="${STUB_DIR}:/usr/bin:/bin"
    ! command -v npm &>/dev/null || skip "npm is in /usr/bin"
}

t_npm_falls_back_to_the_asdf_shims_when_npm_is_not_on_path() {
    use_channel npm
    stub uname 'echo Linux'
    no_system_npm
    mkdir -p "${HOME}/.asdf/shims"
    printf '#!/bin/sh\necho "shim $*" >> "%s/shim-calls"\n' "${TEST_TMP}" > "${HOME}/.asdf/shims/npm"
    chmod +x "${HOME}/.asdf/shims/npm"
    run channel_install opencode "opencode-ai@1.0.0"
    assert_status 0
    assert_file_is "${TEST_TMP}/shim-calls" "shim install -g opencode-ai@1.0.0"
}

t_npm_honours_asdf_data_dir_for_the_shims() {
    use_channel npm
    stub uname 'echo Linux'
    no_system_npm
    export ASDF_DATA_DIR="${TEST_TMP}/asdf-data"
    mkdir -p "${ASDF_DATA_DIR}/shims"
    printf '#!/bin/sh\necho "shim $*" >> "%s/shim-calls"\n' "${TEST_TMP}" > "${ASDF_DATA_DIR}/shims/npm"
    chmod +x "${ASDF_DATA_DIR}/shims/npm"
    run channel_install opencode "opencode-ai@1.0.0"
    assert_status 0
    assert_file_is "${TEST_TMP}/shim-calls" "shim install -g opencode-ai@1.0.0"
}

t_npm_fails_with_a_clear_message_when_npm_cannot_be_found() {
    use_channel npm
    stub uname 'echo Linux'
    no_system_npm
    run channel_install opencode "opencode-ai@1.0.0"
    assert_status 1
    assert_out_has "npm was not found"
    assert_out_has "nodejs"
}

t_npm_installed_follows_npm_ls_and_prints_nothing() {
    npm_fixture
    stub npm 'exit 0'
    channel_installed opencode "opencode-ai" || fail "npm ls succeeded: installed"
    assert_eq "ls -g --depth=0 opencode-ai" "$(calls npm)"
    stub npm 'echo "(empty)"; exit 1'
    ! channel_installed opencode "opencode-ai" || fail "npm ls failed: not installed"
    assert_eq "" "$(channel_installed opencode opencode-ai 2>&1)"
}

t_npm_check_prints_the_version_of_the_named_package_only() {
    npm_fixture
    stub npm 'cat <<EOF
{
  "name": "lib",
  "dependencies": {
    "@anthropic-ai/claude-code": {
      "version": "2.1.0",
      "overridden": false
    },
    "claude-code": {
      "version": "9.9.9"
    },
    "opencode-ai": {
      "version": "1.19.5",
      "overridden": false
    }
  }
}
EOF'
    run channel_check x "opencode-ai"
    assert_status 0
    assert_eq "1.19.5" "${OUT}"
    run channel_check x "@anthropic-ai/claude-code"
    assert_eq "2.1.0" "${OUT}"
    run channel_check x "azurite"
    assert_status 1
    assert_eq "ls -g --depth=0 --json" "$(calls npm | sed -n 1p)"
}

t_npm_a_failing_npm_makes_the_channel_fail() {
    npm_fixture
    stub npm 'exit 1'
    run channel_install opencode "opencode-ai@1.0.0"
    assert_status 1
    run channel_upgrade opencode "opencode-ai@1.0.0"
    assert_status 1
    run channel_uninstall opencode "opencode-ai"
    assert_status 1
    run channel_check opencode "opencode-ai"
    assert_status 1
}

# ------------------------------------------------------------------------- asdf

# plugin_repo NAME — a git repo standing for the checked-out plugin at ~/.asdf/plugins/NAME, with two commits:
# PLUGIN_OLD, then PLUGIN_NEW (HEAD).
plugin_repo() {
    local d="${HOME}/.asdf/plugins/$1"
    mkdir -p "${d}"
    git -C "${d}" init -q
    echo 1 >"${d}/v"; git -C "${d}" add v; git -C "${d}" commit -q -m one
    PLUGIN_OLD="$(git -C "${d}" rev-parse HEAD)"
    echo 2 >"${d}/v"; git -C "${d}" commit -q -am two
    PLUGIN_NEW="$(git -C "${d}" rev-parse HEAD)"
}

# asdf_fixture [VERSION-LINE] — a stub asdf with a nodejs plugin and two versions installed. `plugin update NAME REF`
# really checks REF out in the plugin repo, as asdf does. The newest nodejs version is 26.13.0, not yet installed. NODEJS_SPEC pins the plugin to the tip of its repo.
asdf_fixture() {
    use_channel asdf
    plugin_repo nodejs
    NODEJS_SPEC="nodejs;ref=${PLUGIN_NEW}"
    echo "${1:-asdf version 0.20.2 (revision unknown)}" > "${TEST_TMP}/asdf.version"
    echo nodejs > "${TEST_TMP}/asdf.plugins"
    echo 26.13.0 > "${TEST_TMP}/asdf.latest"
    printf '  24.19.0\n *26.12.1\n' > "${TEST_TMP}/asdf.list"
    printf 'Name Version Source Installed\nnodejs 26.12.1 /h/.tool-versions true\n' > "${TEST_TMP}/asdf.current"
    stub asdf '
case "$1" in
    --version) cat "$TEST_TMP/asdf.version" ;;
    plugin)
        [[ "$2" == list ]] && cat "$TEST_TMP/asdf.plugins"
        if [[ "$2" == update && -n "${4:-}" && -z "${ASDF_NO_CHECKOUT:-}" ]]; then git -C "$HOME/.asdf/plugins/$3" checkout -q --detach "$4" || exit 1; fi ;;
    latest) cat "$TEST_TMP/asdf.latest" ;;
    list) cat "$TEST_TMP/asdf.list" ;;
    current) cat "$TEST_TMP/asdf.current" ;;
esac
exit 0'
}

t_asdf_install_adds_the_plugin_installs_latest_and_sets_it_globally() {
    asdf_fixture
    : > "${TEST_TMP}/asdf.plugins"
    run channel_install nodejs "${NODEJS_SPEC}"
    assert_status 0
    assert_eq "$(printf 'plugin add nodejs\nplugin update nodejs %s\ninstall nodejs 26.13.0\nset -u nodejs 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
}

t_asdf_install_skips_the_plugin_add_when_the_plugin_exists() {
    asdf_fixture
    printf 'golang\nnodejs\n' > "${TEST_TMP}/asdf.plugins"
    run channel_install nodejs "${NODEJS_SPEC}"
    assert_status 0
    assert_eq "$(printf 'plugin update nodejs %s\ninstall nodejs 26.13.0\nset -u nodejs 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
}

t_asdf_before_the_go_rewrite_uses_asdf_global() {
    asdf_fixture "v0.14.1-9a1d4a5"
    run channel_install nodejs "${NODEJS_SPEC}"
    assert_status 0
    assert_eq "$(printf 'plugin update nodejs %s\ninstall nodejs 26.13.0\nglobal nodejs 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
    rm -f "${TEST_TMP}/calls-asdf"
    asdf_fixture "v0.16.0"
    run channel_upgrade nodejs "${NODEJS_SPEC}"
    assert_eq "$(printf 'plugin update nodejs %s\ninstall nodejs 26.13.0\nset -u nodejs 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
}

t_asdf_upgrade_installs_latest_and_sets_it() {
    asdf_fixture
    run channel_upgrade nodejs "${NODEJS_SPEC}"
    assert_status 0
    assert_eq "$(printf 'plugin update nodejs %s\ninstall nodejs 26.13.0\nset -u nodejs 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
}

t_asdf_repo_option_is_passed_to_plugin_add_only_for_a_missing_plugin() {
    asdf_fixture
    : > "${TEST_TMP}/asdf.plugins"
    plugin_repo terraform
    local spec="terraform;repo=https://github.com/asdf-community/asdf-hashicorp.git;ref=${PLUGIN_NEW}"
    run channel_install terraform "${spec}"
    assert_status 0
    assert_eq "$(printf 'plugin add terraform https://github.com/asdf-community/asdf-hashicorp.git\nplugin update terraform %s\ninstall terraform 26.13.0\nset -u terraform 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
    rm -f "${TEST_TMP}/calls-asdf"
    printf 'terraform\n' > "${TEST_TMP}/asdf.plugins"
    run channel_upgrade terraform "${spec}"
    assert_eq "$(printf 'plugin update terraform %s\ninstall terraform 26.13.0\nset -u terraform 26.13.0' "${PLUGIN_NEW}")" "$(mutating asdf)"
}

t_asdf_plugin_ends_at_the_pinned_commit_not_its_tip() {
    asdf_fixture
    local d="${HOME}/.asdf/plugins/nodejs"
    run channel_install nodejs "nodejs;ref=${PLUGIN_OLD}"
    assert_status 0
    assert_eq "${PLUGIN_OLD}" "$(git -C "${d}" rev-parse HEAD)" "plugin at the pinned commit"
    assert_eq "" "$(git -C "${d}" symbolic-ref -q HEAD || true)" "detached"
    run channel_upgrade nodejs "nodejs;ref=${PLUGIN_NEW}"
    assert_status 0
    assert_eq "${PLUGIN_NEW}" "$(git -C "${d}" rev-parse HEAD)" "moved to the new pin"
}

t_asdf_refuses_a_ref_that_is_not_a_full_commit_sha_before_running_asdf() {
    asdf_fixture
    local bad
    for bad in "nodejs;ref=master" "nodejs;ref=${PLUGIN_NEW:0:12}" "nodejs;ref=${PLUGIN_NEW}0" "nodejs;ref=--force"; do
        run channel_install nodejs "${bad}"
        assert_status 1
        assert_out_has "ref=<40-hex commit sha>"
        run channel_upgrade nodejs "${bad}"
        assert_status 1
    done
    assert_eq "" "$(mutating asdf)"
}

t_asdf_fails_before_installing_when_the_plugin_is_not_at_the_pinned_commit_afterwards() {
    asdf_fixture
    ASDF_NO_CHECKOUT=1 run channel_install nodejs "nodejs;ref=${PLUGIN_OLD}"
    assert_status 1
    assert_out_has "not the pinned ${PLUGIN_OLD}"
    [[ "$(calls asdf)" != *"install nodejs"* ]] || fail "a runtime was installed from an unpinned plugin"
    run channel_install nodejs "nodejs;ref=$(printf '5%.0s' {1..40})"
    assert_status 1
    [[ "$(calls asdf)" != *"install nodejs"* ]] || fail "a runtime was installed from an unpinned plugin"
}

t_asdf_without_ref_updates_the_plugin_to_its_default_branch_and_bump_adds_no_pin() {
    asdf_fixture
    run channel_upgrade nodejs "nodejs"
    assert_status 0
    calls asdf | grep -qx "plugin update nodejs" || fail "expected an unpinned plugin update: $(calls asdf)"
    run _asdf_bump "nodejs;repo=https://github.com/asdf-vm/asdf-nodejs.git"
    assert_eq "nodejs;repo=https://github.com/asdf-vm/asdf-nodejs.git" "${OUT}"
}

t_asdf_version_installs_and_sets_exactly_that_version() {
    asdf_fixture
    run channel_upgrade nodejs "nodejs;version=22.1.0"
    assert_status 0
    calls asdf | grep -qx "install nodejs 22.1.0" || fail "$(calls asdf)"
    calls asdf | grep -qx "set -u nodejs 22.1.0" || fail "$(calls asdf)"
    run channel_install nodejs "nodejs;version=latest"
    assert_status 1
}

t_asdf_an_installed_latest_is_looked_up_once_and_not_installed_again() {
    asdf_fixture
    echo 26.12.1 > "${TEST_TMP}/asdf.latest"
    run channel_upgrade nodejs "nodejs"
    assert_status 0
    assert_eq $'plugin update nodejs\nset -u nodejs 26.12.1' "$(mutating asdf)"
    assert_eq 1 "$(calls asdf | grep -c '^latest')"
}

t_asdf_a_failed_latest_lookup_fails_the_row_before_installing() {
    asdf_fixture
    : > "${TEST_TMP}/asdf.latest"
    run channel_upgrade nodejs "nodejs"
    assert_status 1
    assert_out_has "cannot find the latest version of nodejs"
    assert_eq "plugin update nodejs" "$(mutating asdf)"
}

t_asdf_bump_pins_the_tip_of_the_plugin_repo_and_needs_a_repo() {
    asdf_fixture
    stub git 'case "$*" in "ls-remote -- https://github.com/asdf-vm/asdf-nodejs.git HEAD") printf "%s\tHEAD\n" "'"$(printf '6%.0s' {1..40})"'" ;; *) exit 1 ;; esac'
    hash -r   # plugin_repo already ran the real git: forget its cached path
    run _asdf_bump "nodejs;repo=https://github.com/asdf-vm/asdf-nodejs.git;ref=0"
    assert_status 0
    assert_eq "nodejs;repo=https://github.com/asdf-vm/asdf-nodejs.git;ref=$(printf '6%.0s' {1..40})" "${OUT}"
    run _asdf_bump "nodejs;ref=0"
    assert_status 1
    assert_out_has "has no repo="
    run _asdf_bump "nodejs;repo=https://example.test/x.git;ref=0"
    assert_status 1
}

t_asdf_rejects_a_repo_that_is_not_an_https_url() {
    asdf_fixture
    local bad
    for bad in 'repo=http://x/y.git' 'repo=https://x/y.git --evil' 'repo=file:///tmp/x' 'repo=$(id)'; do
        run channel_install terraform "terraform;${bad}"
        assert_status 1
    done
    assert_eq "" "$(mutating asdf)"
}

t_asdf_uninstall_removes_each_listed_version_and_never_the_plugin() {
    asdf_fixture
    run channel_uninstall nodejs "nodejs"
    assert_status 0
    assert_eq $'uninstall nodejs 24.19.0\nuninstall nodejs 26.12.1' "$(mutating asdf)"
}

t_asdf_uninstall_reports_a_failed_version_but_tries_the_rest() {
    asdf_fixture
    stub asdf '
case "$1" in
    list) printf "  24.19.0\n  26.12.1\n" ;;
    uninstall) [[ "$3" == 24.19.0 ]] && exit 1 ;;
esac
exit 0'
    run channel_uninstall nodejs "nodejs"
    assert_status 1
    assert_eq $'uninstall nodejs 24.19.0\nuninstall nodejs 26.12.1' "$(mutating asdf)"
}

t_asdf_dry_run_only_reads() {
    asdf_fixture
    : > "${TEST_TMP}/asdf.plugins"
    MANAGE_DRY_RUN=1
    local op
    for op in install upgrade uninstall; do
        run "channel_${op}" nodejs "${NODEJS_SPEC}"
        assert_status 0
    done
    run channel_install nodejs "${NODEJS_SPEC}"
    assert_out_has "Would run: asdf plugin add nodejs"
    assert_out_has "Would run: asdf plugin update nodejs ${PLUGIN_NEW}"
    assert_out_has "Would run: asdf install nodejs latest"
    assert_out_has "Would run: asdf set -u nodejs latest"
    assert_eq "" "$(mutating asdf)"
}

t_asdf_installed_means_a_node_version_is_listed_and_prints_nothing() {
    asdf_fixture
    channel_installed nodejs "nodejs" || fail "versions listed: installed"
    assert_eq "" "$(channel_installed nodejs nodejs 2>&1)"
    printf 'No versions installed\n' > "${TEST_TMP}/asdf.list"
    ! channel_installed nodejs "nodejs" || fail "no versions: not installed"
    stub asdf 'exit 1'
    ! channel_installed nodejs "nodejs" || fail "no plugin: not installed"
}

t_asdf_check_prints_the_current_version_else_the_newest_installed() {
    asdf_fixture
    run channel_check nodejs "nodejs"
    assert_status 0
    assert_eq "26.12.1" "${OUT}"
    printf 'nodejs ______ No version is set for nodejs\n' > "${TEST_TMP}/asdf.current"
    printf '  24.19.0\n  26.9.0\n  26.12.1\n' > "${TEST_TMP}/asdf.list"
    run channel_check nodejs "nodejs"
    assert_status 0
    assert_eq "26.12.1" "${OUT}"
    : > "${TEST_TMP}/asdf.list"
    run channel_check nodejs "nodejs"
    assert_status 1
}

t_asdf_a_failing_command_makes_the_channel_fail() {
    asdf_fixture
    stub asdf '
case "$1" in
    --version) echo "asdf version 0.20.2" ;;
    plugin) [[ "$2" == list ]] && echo nodejs ;;
    latest) echo 26.13.0 ;;
    install) exit 1 ;;
esac
exit 0'
    run channel_install nodejs "${NODEJS_SPEC}"
    assert_status 1
    [[ "$(calls asdf)" != *"set -u"* ]] || fail "asdf set ran after a failed install"
}

t_asdf_rejects_an_invalid_plugin_name_and_a_missing_asdf() {
    asdf_fixture
    local bad
    for bad in "" "Node JS" "../x" '$(id)' "-x"; do
        run channel_install n "${bad}"
        assert_status 1
    done
    assert_eq "" "$(mutating asdf)"
    PATH="${STUB_DIR}:/usr/bin:/bin"
    rm -f "${STUB_DIR}/asdf"
    ! command -v asdf &>/dev/null || skip "asdf is in /usr/bin"
    run channel_install nodejs "${NODEJS_SPEC}"
    assert_status 1
    assert_out_has "asdf was not found"
    ! channel_installed nodejs "nodejs" || fail "no asdf: not installed"
}

# -------------------------------------------------------------------------- uv (Python)

# uv_fixture LISTING — a stub uv whose `python list` prints LISTING; install/upgrade/uninstall only log.
uv_fixture() {
    use_channel uv
    printf '%s' "$1" > "${TEST_TMP}/uv-list"
    stub uv '
case "$2" in
    list) cat "'"${TEST_TMP}"'/uv-list" ;;
esac
exit 0'
}
UV_LISTING=$'cpython-3.13.1-macos-aarch64-none /x/bin/python3.13\ncpython-3.12.8-macos-aarch64-none /y\n'

# uv_mutating — the uv calls that change something.
uv_mutating() { calls uv | grep -Ev '^python list' || true; }

t_uv_install_and_upgrade_run_uv_python() {
    uv_fixture ""
    run channel_install python "python"
    assert_status 0
    assert_eq "python install" "$(uv_mutating)"
    rm -f "${TEST_TMP}/calls-uv"
    run channel_upgrade python "python"
    assert_status 0
    assert_eq "python upgrade" "$(uv_mutating)"
}

t_uv_installed_means_a_managed_interpreter_exists_and_check_prints_the_newest_version() {
    uv_fixture "${UV_LISTING}"
    channel_installed python "python" || fail "managed interpreter listed: installed"
    run channel_check python "python"
    assert_status 0
    assert_eq "3.13.1" "${OUT}"
    uv_fixture ""
    ! channel_installed python "python" || fail "none listed: not installed"
    run channel_check python "python"
    assert_status 1
}

t_uv_version_installs_and_pins_exactly_that_python_and_refuses_a_partial_one() {
    uv_fixture "${UV_LISTING}"
    run channel_upgrade python "python;version=3.12.8"
    assert_status 0
    assert_eq $'python install 3.12.8\npython pin --global 3.12.8' "$(uv_mutating)"
    run channel_check python "python;version=3.12.8"
    assert_eq "3.12.8" "${OUT}"
    rm -f "${TEST_TMP}/calls-uv"
    run channel_install python "python;version=3.12"
    assert_status 1
    assert_eq "" "$(uv_mutating)"
}

t_uv_uninstall_removes_every_managed_interpreter() {
    uv_fixture "${UV_LISTING}"
    run channel_uninstall python "python"
    assert_status 0
    assert_eq $'python uninstall cpython-3.13.1-macos-aarch64-none\npython uninstall cpython-3.12.8-macos-aarch64-none' "$(uv_mutating)"
}

t_uv_a_failing_command_fails_the_channel_and_shows_its_output() {
    uv_fixture ""
    stub uv 'echo "boom" >&2; exit 1'
    run channel_install python "python"
    assert_status 1
    assert_out_has "boom"
}

t_uv_dry_run_only_reports_and_a_missing_uv_fails() {
    uv_fixture ""
    MANAGE_DRY_RUN=1
    run channel_install python "python"
    assert_status 0
    assert_out_has "Would run: uv python install"
    assert_eq "" "$(uv_mutating)"
    MANAGE_DRY_RUN=0
    PATH="${STUB_DIR}:/usr/bin:/bin"
    rm -f "${STUB_DIR}/uv"
    ! command -v uv &>/dev/null || skip "uv is in /usr/bin"
    run channel_install python "python"
    assert_status 1
    assert_out_has "uv was not found"
}

t_uv_rejects_a_tool_other_than_python() {
    uv_fixture ""
    run channel_install ruby "ruby"
    assert_status 1
    assert_eq "" "$(uv_mutating)"
}

run_tests "$@"
