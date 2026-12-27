#!/usr/bin/env bash
# Tests for install/channels/{github-release,download-zip,app-tarball}.sh (and the shared _download.sh). The
# channels are sourced next to the helpers they borrow from run-manifest.sh (load_function); gh, curl, dpkg,
# uname, sha256sum, unzip and fc-cache are stubs, so nothing touches the network or the real HOME.
# Run: bash tests/test-manifest-download.sh [name-substring...]
# shellcheck disable=SC2034
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=../bin/functions.sh
source "${BIN_DIR}/functions.sh"
CHANNELS="${REPO_ROOT}/install/channels"

for fn in spec_main spec_opt cli_run; do
    load_function "${REPO_ROOT}/install/run-manifest.sh" "${fn}"
done

SHA_GOOD="$(printf 'a%.0s' {1..64})"
SHA_BAD="$(printf 'b%.0s' {1..64})"
YQ_SPEC='mikefarah/yq;amd64=yq_linux_amd64;arm64=yq_linux_arm64'
ASDF_SPEC='asdf-vm/asdf;amd64=asdf-{tag}-linux-amd64.tar.gz;arm64=asdf-{tag}-linux-arm64.tar.gz;extract=asdf'
FONT_SPEC='ryanoasis/nerd-fonts;asset=Inconsolata.zip;dest=~/.local/share/fonts'

# use_channel NAME [DIGEST] — source a channel and stub the tools it calls. gh reports tag $GH_TAG
# and digest $GH_DIGEST (default: the good one); curl copies $CURL_SRC; sha256sum reports $SHA_GOOD.
use_channel() {
    MANAGE_DRY_RUN=0
    export FAKE_ARCH="${FAKE_ARCH:-x86_64}" GH_TAG="${GH_TAG:-v1.2.3}"
    export GH_DIGEST="${2-sha256:${SHA_GOOD}}" SHA_GOOD CURL_SRC="${TEST_TMP}/payload"
    stub uname 'if [[ "$1" == -m ]]; then echo "${FAKE_ARCH}"; else exec /usr/bin/uname "$@"; fi'
    stub gh 'case "$*" in *tag_name*) echo "${GH_TAG}" ;; *digest*) echo "${GH_DIGEST}" ;; esac'
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; cp "${CURL_SRC}" "${out}"'
    stub sha256sum 'echo "${SHA_GOOD}  $1"'
    # shellcheck source=/dev/null
    source "${CHANNELS}/$1.sh"
}

# payload_binary [VERSION] — the file curl "downloads": a script that prints its version.
payload_binary() { printf '#!/bin/sh\necho "tool version %s"\n' "${1:-v1.2.3}" >"${TEST_TMP}/payload"; }

# existing_binary NAME TEXT — a pre-existing ~/.local/bin/NAME that prints TEXT.
existing_binary() {
    mkdir -p "${HOME}/.local/bin"
    printf '#!/bin/sh\necho "%s"\n' "$2" >"${HOME}/.local/bin/$1"
    chmod 755 "${HOME}/.local/bin/$1"
}

# ------------------------------------------------------------- github-release

t_ghr_maps_architectures_to_assets() {
    use_channel github-release
    MANAGE_DRY_RUN=1
    local arch want
    for pair in x86_64:yq_linux_amd64 aarch64:yq_linux_arm64 arm64:yq_linux_arm64; do
        arch="${pair%%:*}"; want="${pair#*:}"
        FAKE_ARCH="${arch}"; export FAKE_ARCH
        run channel_install yq "${YQ_SPEC}"
        assert_status 0
        assert_out_has "releases/download/v1.2.3/${want}"
    done
    assert_not_called sha256sum
}

t_ghr_version_in_an_asset_name_is_the_tag_without_its_v() {
    use_channel github-release
    MANAGE_DRY_RUN=1
    run channel_install gitleaks 'gitleaks/gitleaks;amd64=gitleaks_{version}_linux_x64.tar.gz;arm64=gitleaks_{version}_linux_arm64.tar.gz;extract=gitleaks'
    assert_status 0
    assert_out_has "releases/download/v1.2.3/gitleaks_1.2.3_linux_x64.tar.gz"
}

t_ghr_rejects_an_unsupported_architecture() {
    use_channel github-release
    FAKE_ARCH=armv7l; export FAKE_ARCH
    run channel_install yq "${YQ_SPEC}"
    assert_status 1
    assert_out_has "Unsupported architecture: armv7l"
    assert_not_called curl
}

t_ghr_asks_the_api_for_the_digest_of_the_chosen_asset() {
    use_channel github-release
    payload_binary
    run channel_install yq "${YQ_SPEC}"
    assert_status 0
    [[ "$(calls gh)" == *'repos/mikefarah/yq/releases/latest'* ]] || fail "gh not asked for the latest release"
    [[ "$(calls gh)" == *'yq_linux_amd64'* ]] || fail "gh not asked about the amd64 asset"
}

t_ghr_install_places_an_executable_binary_and_leaves_no_temp_files() {
    use_channel github-release
    payload_binary
    run channel_install yq "${YQ_SPEC}"
    assert_status 0
    assert_mode "${HOME}/.local/bin/yq" 755
    assert_eq "yq" "$(ls -A "${HOME}/.local/bin")" "only the binary in bin"
    run channel_installed yq "${YQ_SPEC}"
    assert_status 0
    run channel_check yq "${YQ_SPEC}"
    assert_status 0
    assert_eq "tool version v1.2.3 (${HOME}/.local/bin/yq) (latest v1.2.3)" "${OUT}"
}

t_ghr_digest_mismatch_leaves_the_existing_binary_untouched() {
    use_channel github-release "sha256:${SHA_BAD}"
    payload_binary v9.9.9
    existing_binary yq "old yq"
    run channel_install yq "${YQ_SPEC}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_eq "old yq" "$("${HOME}/.local/bin/yq")" "existing binary"
    assert_eq "yq" "$(ls -A "${HOME}/.local/bin")" "no temp files left"
}

t_ghr_missing_digest_aborts_before_downloading() {
    use_channel github-release ""
    payload_binary
    existing_binary yq "old yq"
    run channel_install yq "${YQ_SPEC}"
    assert_status 1
    assert_out_has "No sha256 digest published"
    assert_not_called curl
    assert_eq "old yq" "$("${HOME}/.local/bin/yq")" "existing binary"
}

t_ghr_null_digest_aborts() {
    use_channel github-release null
    payload_binary
    run channel_install yq "${YQ_SPEC}"
    assert_status 1
    assert_not_called curl
    assert_missing "${HOME}/.local/bin/yq"
}

t_ghr_extracts_the_member_from_a_tarball_at_the_archive_root() {
    use_channel github-release
    mkdir "${TEST_TMP}/pkg"
    printf '#!/bin/sh\necho "asdf version v1.2.3"\n' >"${TEST_TMP}/pkg/asdf"
    chmod 755 "${TEST_TMP}/pkg/asdf"
    tar -czf "${TEST_TMP}/payload" -C "${TEST_TMP}/pkg" asdf
    run channel_install asdf "${ASDF_SPEC}"
    assert_status 0
    assert_out_lacks "Unsupported"
    [[ "$(calls curl)" == *"/v1.2.3/asdf-v1.2.3-linux-amd64.tar.gz" ]] || fail "wrong URL: $(calls curl)"
    assert_eq "asdf version v1.2.3" "$("${HOME}/.local/bin/asdf")" "extracted binary"
}

t_ghr_fails_clearly_when_the_member_is_not_at_the_archive_root() {
    use_channel github-release
    mkdir -p "${TEST_TMP}/pkg/bin"
    echo x >"${TEST_TMP}/pkg/bin/asdf"
    tar -czf "${TEST_TMP}/payload" -C "${TEST_TMP}/pkg" bin
    existing_binary asdf "old asdf"
    run channel_install asdf "${ASDF_SPEC}"
    assert_status 1
    assert_out_has "asdf is not at the root of the archive"
    assert_out_has "bin/asdf"
    assert_eq "old asdf" "$("${HOME}/.local/bin/asdf")" "existing binary"
}

t_ghr_upgrade_is_a_noop_when_the_installed_version_matches_the_latest_tag() {
    use_channel github-release
    payload_binary v1.2.3
    existing_binary yq "yq version v1.2.3"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_not_called curl
}

t_ghr_upgrade_downloads_when_the_versions_differ() {
    use_channel github-release
    GH_TAG=v2.0.0; export GH_TAG
    payload_binary v2.0.0
    existing_binary yq "yq version v1.2.3"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_eq "tool version v2.0.0" "$("${HOME}/.local/bin/yq")" "upgraded binary"
}

t_ghr_dry_run_prints_the_url_and_downloads_nothing() {
    use_channel github-release
    MANAGE_DRY_RUN=1
    run channel_install yq "${YQ_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl"
    assert_out_has "https://github.com/mikefarah/yq/releases/download/v1.2.3/yq_linux_amd64"
    assert_not_called curl
    assert_not_called sha256sum
    assert_missing "${HOME}/.local/bin"
}

t_ghr_dry_run_upgrade_downloads_nothing() {
    use_channel github-release
    MANAGE_DRY_RUN=1
    GH_TAG=v2.0.0; export GH_TAG
    existing_binary yq "yq version v1.2.3"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl"
    assert_not_called curl
    assert_eq "yq version v1.2.3" "$("${HOME}/.local/bin/yq")" "existing binary"
}

t_ghr_uninstall_removes_only_the_binary() {
    use_channel github-release
    existing_binary yq "yq"
    existing_binary other "other"
    run channel_uninstall yq "${YQ_SPEC}"
    assert_status 0
    assert_missing "${HOME}/.local/bin/yq"
    assert_exists "${HOME}/.local/bin/other"
}

t_ghr_dry_run_uninstall_keeps_the_binary() {
    use_channel github-release
    MANAGE_DRY_RUN=1
    existing_binary yq "yq"
    run channel_uninstall yq "${YQ_SPEC}"
    assert_status 0
    assert_out_has "Would run: rm -f ${HOME}/.local/bin/yq"
    assert_exists "${HOME}/.local/bin/yq"
}

t_ghr_not_installed_checks_fail() {
    use_channel github-release
    run channel_installed yq "${YQ_SPEC}"
    assert_status 1
    assert_eq "" "${OUT}"
    run channel_check yq "${YQ_SPEC}"
    assert_status 1
}

t_ghr_rejects_hostile_spec_values() {
    use_channel github-release
    run channel_install yq 'mikefarah/yq;amd64=../../etc/passwd;arm64=x'
    assert_status 1
    assert_not_called curl
    run channel_install yq 'mikefarah/yq;amd64=yq;arm64=yq;extract=../x'
    assert_status 1
    run channel_install '../yq' "${YQ_SPEC}"
    assert_status 1
    assert_not_called curl
}

# ------------------------------------------------------------------ download-zip

# zip_stubs — unzip lists $UNZIP_LIST for -Z1 and "extracts" it into the -d directory; fc-cache logs.
zip_stubs() {
    export UNZIP_LIST="${TEST_TMP}/zip-list"
    printf '%s\n' "Inconsolata/" "Inconsolata/A.ttf" "Inconsolata/B.ttf" >"${UNZIP_LIST}"
    echo zipdata >"${TEST_TMP}/payload"
    stub unzip 'if [[ "$1" == -Z1 ]]; then cat "${UNZIP_LIST}"; exit 0; fi
dest="${@: -1}"
while IFS= read -r f; do
    case "${f}" in */) mkdir -p "${dest}/${f}" ;; *) mkdir -p "$(dirname "${dest}/${f}")"; echo new >"${dest}/${f}" ;; esac
done <"${UNZIP_LIST}"'
    stub fc-cache
}

t_zip_installs_files_records_them_and_refreshes_the_font_cache() {
    use_channel download-zip
    zip_stubs
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_exists "${HOME}/.local/share/fonts/Inconsolata/A.ttf"
    assert_file_is "${HOME}/.local/state/run-manifest/nerd-font-inconsolata.files" \
        "${HOME}/.local/share/fonts/Inconsolata/A.ttf"$'\n'"${HOME}/.local/share/fonts/Inconsolata/B.ttf"
    assert_eq "-f ${HOME}/.local/share/fonts" "$(calls fc-cache)" "fc-cache call"
    run channel_check nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_eq "v1.2.3 (${HOME}/.local/share/fonts) (latest v1.2.3)" "${OUT}"
}

t_zip_digest_mismatch_unpacks_nothing() {
    use_channel download-zip "sha256:${SHA_BAD}"
    zip_stubs
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_missing "${HOME}/.local/share/fonts"
    assert_missing "${HOME}/.local/state/run-manifest/nerd-font-inconsolata.files"
    assert_not_called fc-cache
}

t_zip_missing_digest_aborts() {
    use_channel download-zip ""
    zip_stubs
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 1
    assert_out_has "No sha256 digest published"
    assert_not_called curl
    assert_not_called fc-cache
}

t_zip_uninstall_removes_only_the_recorded_files() {
    use_channel download-zip
    zip_stubs
    mkdir -p "${HOME}/.local/share/fonts/Inconsolata"
    echo mine >"${HOME}/.local/share/fonts/Mine.ttf"
    echo mine >"${HOME}/.local/share/fonts/Inconsolata/B.ttf"   # already there: not ours
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    run channel_uninstall nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_missing "${HOME}/.local/share/fonts/Inconsolata/A.ttf"
    assert_exists "${HOME}/.local/share/fonts/Mine.ttf"
    assert_exists "${HOME}/.local/share/fonts/Inconsolata/B.ttf"
    assert_missing "${HOME}/.local/state/run-manifest/nerd-font-inconsolata.files"
    assert_eq 2 "$(calls fc-cache | wc -l | tr -d ' ')" "fc-cache after install and uninstall"
    run channel_installed nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 1
}

t_zip_upgrade_is_a_noop_when_the_tag_matches() {
    use_channel download-zip
    zip_stubs
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    : >"${TEST_TMP}/calls-curl"
    run channel_upgrade nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_not_called curl
}

t_zip_upgrade_downloads_a_newer_release() {
    use_channel download-zip
    zip_stubs
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    GH_TAG=v2.0.0; export GH_TAG
    run channel_upgrade nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_eq "v2.0.0" "$(<"${HOME}/.local/state/run-manifest/nerd-font-inconsolata.version")" "recorded tag"
}

t_zip_dry_run_downloads_nothing() {
    use_channel download-zip
    zip_stubs
    MANAGE_DRY_RUN=1
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_out_has "https://github.com/ryanoasis/nerd-fonts/releases/download/v1.2.3/Inconsolata.zip"
    assert_not_called curl
    assert_not_called fc-cache
    assert_missing "${HOME}/.local/share/fonts"
    assert_missing "${HOME}/.local/state"
}

t_zip_rejects_paths_that_escape_dest() {
    use_channel download-zip
    zip_stubs
    printf '%s\n' "../evil.ttf" >"${UNZIP_LIST}"
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 1
    assert_out_has "Unsafe path"
    assert_missing "${HOME}/.local/share/evil.ttf"
    run channel_install nerd-font-inconsolata 'ryanoasis/nerd-fonts;asset=Inconsolata.zip;dest=~/../etc'
    assert_status 1
}

# ------------------------------------------------------------- jetbrains-toolbox

JB_FEED='https://data.services.jetbrains.com/products/releases?code=TBA&latest=true&type=release'
JB_NOTE='Launch it once from your app menu — Toolbox sets up its own autostart entry, icon, and jetbrains:// URI handler on first run.'
JB_SPEC="${JB_FEED};title=JetBrains Toolbox;dir=jetbrains-toolbox;bin=bin/jetbrains-toolbox;strip=1;feed=.TBA[0].downloads.{arch};desktop=bin/jetbrains-toolbox.desktop;note=${JB_NOTE};amd64=linux;arm64=linuxARM64"

# dpkg_arch — a dpkg that only answers --print-architecture, with $DEB_ARCH (default amd64).
dpkg_arch() { stub dpkg 'echo "${DEB_ARCH:-amd64}"'; export DEB_ARCH="${DEB_ARCH:-amd64}"; }

# toolbox_fixture — a fake JetBrains release feed and tarball served by a stub curl; the served checksum is the real
# one unless $SERVED_SHA is set.
toolbox_fixture() {
    need_cmd jq
    MANAGE_DRY_RUN=0
    dpkg_arch
    JB_DIR="${HOME}/Applications/jetbrains-toolbox"
    local src="${TEST_TMP}/pkg/jetbrains-toolbox-9.9"
    mkdir -p "${src}/bin"
    printf '#!/bin/sh\necho toolbox\n' > "${src}/bin/jetbrains-toolbox"; chmod +x "${src}/bin/jetbrains-toolbox"
    printf '[Desktop Entry]\nExec=jetbrains-toolbox\n' > "${src}/bin/jetbrains-toolbox.desktop"
    tar -czf "${TEST_TMP}/toolbox.tar.gz" -C "${TEST_TMP}/pkg" jetbrains-toolbox-9.9
    TARBALL_SHA="$(shasum -a 256 "${TEST_TMP}/toolbox.tar.gz" | awk '{print $1}')"
    echo '{"TBA":[{"downloads":{"linux":{"link":"https://dl.example/toolbox.tar.gz","checksumLink":"https://dl.example/toolbox.sha256"},"linuxARM64":{"link":"https://dl.example/arm.tar.gz","checksumLink":"https://dl.example/arm.sha256"}}}]}' > "${TEST_TMP}/feed.json"
    stub sha256sum 'shasum -a 256 "$@"'
    stub curl '
out=""; url=""
while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; url="$1"; shift; done
case "$url" in
    *releases*) cat "$TEST_TMP/feed.json" ;;
    *toolbox.tar.gz|*arm.tar.gz) cp "$TEST_TMP/toolbox.tar.gz" "$out" ;;
    *toolbox.sha256|*arm.sha256) printf "%s  toolbox.tar.gz\n" "${SERVED_SHA:-$TARBALL_SHA}" > "$out" ;;
esac'
    export TARBALL_SHA
    # shellcheck source=/dev/null
    source "${CHANNELS}/app-tarball.sh"
}

t_toolbox_is_extracted_linked_and_given_a_menu_entry_after_the_checksum_matches() {
    toolbox_fixture
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    [[ -x "${JB_DIR}/bin/jetbrains-toolbox" ]] || fail "binary not extracted with --strip-components=1"
    assert_symlink "${HOME}/.local/bin/jetbrains-toolbox" "${JB_DIR}/bin/jetbrains-toolbox"
    assert_file_is "${HOME}/.local/share/applications/jetbrains-toolbox.desktop" $'[Desktop Entry]\nExec='"${JB_DIR}/bin/jetbrains-toolbox"
    assert_out_has "Launch it once from your app menu"
    [[ "$(calls curl | head -1)" == *"--proto =https --proto-redir =https --tlsv1.2"*"${JB_FEED}"* ]] || fail "feed not fetched over pinned https: $(calls curl)"
    channel_installed jetbrains-toolbox "${JB_SPEC}" || fail "installed once the binary exists"
    run channel_check jetbrains-toolbox "${JB_SPEC}"
    assert_eq "installed (${JB_DIR})" "${OUT}"
}

t_toolbox_with_a_wrong_checksum_is_not_installed() {
    toolbox_fixture
    export SERVED_SHA=0000
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "checksum mismatch — refusing to install"
    assert_missing "${JB_DIR}"
    assert_missing "${HOME}/.local/bin/jetbrains-toolbox"
}

t_toolbox_upgrade_replaces_the_old_install_only_after_a_verified_download() {
    toolbox_fixture
    mkdir -p "${JB_DIR}/bin"
    printf '#!/bin/sh\necho old\n' > "${JB_DIR}/bin/jetbrains-toolbox"; chmod +x "${JB_DIR}/bin/jetbrains-toolbox"
    echo stale > "${JB_DIR}/stale-file"
    export SERVED_SHA=0000
    run channel_upgrade jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_exists "${JB_DIR}/stale-file"   # the old install is untouched by a bad download
    unset SERVED_SHA
    run channel_upgrade jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    assert_missing "${JB_DIR}/stale-file"
    [[ "$("${JB_DIR}/bin/jetbrains-toolbox")" == toolbox ]] || fail "new build not in place"
    assert_out_lacks "Launch it once"
}

t_toolbox_arm64_gets_the_arm_build_and_other_architectures_are_refused_before_any_download() {
    toolbox_fixture
    export DEB_ARCH=arm64
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    [[ "$(calls curl)" == *arm.tar.gz* && "$(calls curl)" != *"dl.example/toolbox.tar.gz"* ]] || fail "the x64 build was fetched on arm64: $(calls curl)"
    rm -rf "${JB_DIR}"; : > "${TEST_TMP}/calls-curl"
    export DEB_ARCH=armhf
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "jetbrains-toolbox is only installed here for amd64 and arm64 (this machine: armhf)"
    assert_not_called curl
}

t_toolbox_without_jq_fails_clearly_before_downloading() {
    toolbox_fixture
    local t; for t in bash env; do ln -s "$(command -v "${t}")" "${STUB_DIR}/${t}"; done
    local out rc=0
    out="$(PATH="${STUB_DIR}" channel_install jetbrains-toolbox "${JB_SPEC}" 2>&1)" || rc=$?
    assert_eq 1 "${rc}" "exit status"
    [[ "${out}" == *"jq is required"* ]] || fail "unexpected output: ${out}"
    assert_not_called curl
}

t_toolbox_reports_a_feed_that_cannot_be_fetched_or_resolved_and_a_failed_download() {
    toolbox_fixture
    stub curl 'exit 22'
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "Could not fetch JetBrains Toolbox release info."
    toolbox_fixture
    echo '{"TBA":[{"downloads":{}}]}' > "${TEST_TMP}/feed.json"
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "Could not resolve JetBrains Toolbox download URL."
    toolbox_fixture
    stub curl 'case "$*" in *releases*) cat "$TEST_TMP/feed.json" ;; *) exit 22 ;; esac'
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "Failed to download JetBrains Toolbox."
    assert_missing "${JB_DIR}"
}

t_toolbox_dry_run_fetches_and_writes_nothing() {
    toolbox_fixture
    MANAGE_DRY_RUN=1
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl --proto =https"
    assert_not_called curl
    assert_missing "${HOME}/Applications"
    assert_missing "${HOME}/.local"
}

t_toolbox_uninstall_removes_its_files_even_half_finished_but_not_the_apps_runtime_data() {
    toolbox_fixture
    mkdir -p "${JB_DIR}" "${HOME}/.local/bin" "${HOME}/.local/share/applications" "${HOME}/.local/share/JetBrains"
    echo partial > "${JB_DIR}/partial"                  # no executable inside: a half-finished install
    ln -s /nonexistent "${HOME}/.local/bin/jetbrains-toolbox"
    touch "${HOME}/.local/share/applications/jetbrains-toolbox.desktop" "${HOME}/.local/share/JetBrains/ide-data"
    ! channel_installed jetbrains-toolbox "${JB_SPEC}" || fail "a directory without the binary is not installed"
    run channel_uninstall jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    assert_missing "${JB_DIR}"
    assert_missing "${HOME}/.local/bin/jetbrains-toolbox"
    assert_missing "${HOME}/.local/share/applications/jetbrains-toolbox.desktop"
    assert_exists "${HOME}/.local/share/JetBrains/ide-data"
}

t_toolbox_rejects_a_feed_that_is_not_https() {
    toolbox_fixture
    run channel_install jetbrains-toolbox 'http://data.services.jetbrains.com/x;amd64=linux'
    assert_status 1
    run channel_install 'bad name' "${JB_SPEC}"
    assert_status 1
    assert_not_called curl
}

# ------------------------------------------------------------- postman

PM_SPEC='https://dl.pstmn.io/download/latest/{arch};title=Postman;dir=Postman;bin=Postman;icon=app/resources/app/assets/icon.png;amd64=linux64;arm64=linux_arm64'

# postman_fixture — a fake Postman release tarball served by a stub curl.
postman_fixture() {
    MANAGE_DRY_RUN=0
    dpkg_arch
    PM_DIR="${HOME}/Applications/Postman"
    mkdir -p "${TEST_TMP}/pm/Postman/app"
    printf '#!/bin/sh\necho postman\n' > "${TEST_TMP}/pm/Postman/Postman"; chmod +x "${TEST_TMP}/pm/Postman/Postman"
    tar -czf "${TEST_TMP}/postman.tgz" -C "${TEST_TMP}/pm" Postman
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done; cp "$TEST_TMP/postman.tgz" "$out"'
    # shellcheck source=/dev/null
    source "${CHANNELS}/app-tarball.sh"
}

# An upgrade downloads the tarball again only when the vendor's stamp for it changed since the last install: the
# ETag of a plain "latest" url (Postman), the versioned link of a release feed (Toolbox).
t_postman_upgrade_skips_the_download_while_the_etag_is_unchanged() {
    postman_fixture
    stub curl 'echo "curl $*" >> "$TEST_TMP/curl-log"
if [[ "$*" == *-fsSIL* ]]; then printf "HTTP/2 200\r\netag: \"%s\"\r\n\r\n" "$(cat "$TEST_TMP/etag")"; exit 0; fi
out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done; cp "$TEST_TMP/postman.tgz" "$out"'
    echo v1 > "${TEST_TMP}/etag"
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    : > "${TEST_TMP}/curl-log"; echo marker > "${PM_DIR}/marker"
    run channel_upgrade postman "${PM_SPEC}"
    assert_status 0
    ! grep -q -- ' -o ' "${TEST_TMP}/curl-log" || fail "an unchanged tarball was downloaded"
    [[ -e "${PM_DIR}/marker" ]] || fail "an unchanged install must be left alone"
    echo v2 > "${TEST_TMP}/etag"
    run channel_upgrade postman "${PM_SPEC}"
    assert_status 0
    grep -q -- ' -o ' "${TEST_TMP}/curl-log" || fail "a new ETag must download"
    [[ ! -e "${PM_DIR}/marker" ]] || fail "the new release replaces the old directory"
    : > "${TEST_TMP}/curl-log"
    run channel_upgrade postman "${PM_SPEC}"
    ! grep -q -- ' -o ' "${TEST_TMP}/curl-log" || fail "the new ETag was not remembered"
    run channel_uninstall postman "${PM_SPEC}"
    [[ ! -e "$(_dl_stamp_file postman)" ]] || fail "uninstall must forget the stamp"
}

t_toolbox_upgrade_skips_the_download_while_the_feed_names_the_same_link() {
    toolbox_fixture
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    : > "${TEST_TMP}/calls-curl"; echo marker > "${JB_DIR}/marker"
    run channel_upgrade jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    [[ "$(calls curl)" != *"toolbox.tar.gz"* ]] || fail "an unchanged release was downloaded: $(calls curl)"
    [[ -e "${JB_DIR}/marker" ]] || fail "an unchanged install must be left alone"
    local feed; feed="$(<"${TEST_TMP}/feed.json")"
    printf '%s' "${feed//toolbox.tar.gz/toolbox-2.tar.gz}" > "${TEST_TMP}/feed.json"
    stub curl '
out=""; url=""
while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; url="$1"; shift; done
echo "curl $url" >> "$TEST_TMP/calls-curl-urls"
case "$url" in
    *releases*) cat "$TEST_TMP/feed.json" ;;
    *toolbox-2.tar.gz) cp "$TEST_TMP/toolbox.tar.gz" "$out" ;;
    *toolbox.sha256) printf "%s  toolbox.tar.gz\n" "$TARBALL_SHA" > "$out" ;;
esac'
    run channel_upgrade jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    grep -q 'toolbox-2.tar.gz' "${TEST_TMP}/calls-curl-urls" || fail "a new link must download"
    [[ ! -e "${JB_DIR}/marker" ]] || fail "the new release replaces the old directory"
}

t_postman_is_extracted_linked_and_given_a_desktop_entry() {
    postman_fixture
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    [[ -x "${PM_DIR}/Postman" ]] || fail "binary missing"
    assert_symlink "${HOME}/.local/bin/postman" "${PM_DIR}/Postman"
    local desktop; desktop="$(<"${HOME}/.local/share/applications/postman.desktop")"
    [[ "${desktop}" == *"Exec=${PM_DIR}/Postman %U"* && "${desktop}" == *"Name=Postman"* ]] || fail "desktop entry: ${desktop}"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://dl.pstmn.io/download/latest/linux64"* ]] || fail "wrong download: $(calls curl)"
    channel_installed postman "${PM_SPEC}" || fail "installed once the binary exists"
    run channel_check postman "${PM_SPEC}"
    assert_eq "installed (${PM_DIR})" "${OUT}"
}

t_tarball_check_reports_the_version_the_version_option_points_at_and_installed_without_one() {
    postman_fixture
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    mkdir -p "${PM_DIR}/app/resources/app"
    printf '{\n  "name": "postman",\n  "version": "12.35.0",\n  "dependencies": { "version": "9" }\n}\n' > "${PM_DIR}/app/resources/app/package.json"
    run channel_check postman "${PM_SPEC};version=app/resources/app/package.json"
    assert_eq "12.35.0 (${PM_DIR})" "${OUT}"
    printf '3.9.1.89198' > "${PM_DIR}/build.txt"
    run channel_check postman "${PM_SPEC};version=build.txt"
    assert_eq "3.9.1.89198 (${PM_DIR})" "${OUT}"
    printf 'not a version!\n' > "${PM_DIR}/build.txt"
    run channel_check postman "${PM_SPEC};version=build.txt"
    assert_eq "installed (${PM_DIR})" "${OUT}"
    run channel_check postman "${PM_SPEC};version=missing.txt"
    assert_eq "installed (${PM_DIR})" "${OUT}"
}

t_postman_replaces_a_stale_directory_and_reports_a_bad_download_or_archive() {
    postman_fixture
    mkdir -p "${PM_DIR}"; echo stale > "${PM_DIR}/old-file"
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    assert_missing "${PM_DIR}/old-file"

    rm -rf "${PM_DIR}"
    stub curl 'exit 22'
    run channel_install postman "${PM_SPEC}"
    assert_status 1; assert_out_has "Failed to download Postman."; assert_missing "${PM_DIR}"

    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done; echo notatarball > "$out"'
    run channel_install postman "${PM_SPEC}"
    assert_status 1; assert_out_has "Failed to extract Postman."; assert_missing "${PM_DIR}"
}

t_postman_arm64_gets_the_arm_build_and_other_architectures_are_refused_before_any_download() {
    postman_fixture
    export DEB_ARCH=arm64
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    [[ "$(calls curl)" == *"/download/latest/linux_arm64"* ]] || fail "wrong Postman build: $(calls curl)"
    rm -rf "${PM_DIR}"; : > "${TEST_TMP}/calls-curl"
    export DEB_ARCH=armhf
    run channel_install postman "${PM_SPEC}"
    assert_status 1
    assert_out_has "postman is only installed here for amd64 and arm64 (this machine: armhf)"
    assert_not_called curl
}

t_postman_upgrade_downloads_the_current_release_over_the_old_one() {
    postman_fixture
    mkdir -p "${PM_DIR}"; printf '#!/bin/sh\necho old\n' > "${PM_DIR}/Postman"; chmod +x "${PM_DIR}/Postman"
    echo leftover > "${PM_DIR}/old-file"
    run channel_upgrade postman "${PM_SPEC}"
    assert_status 0
    assert_missing "${PM_DIR}/old-file"
    [[ "$("${PM_DIR}/Postman")" == postman ]] || fail "new build not in place"
    [[ "$(calls curl)" == *"download/latest"* ]] || fail "no re-download: $(calls curl)"
}

t_postman_uninstall_removes_its_files_even_half_finished() {
    postman_fixture
    mkdir -p "${PM_DIR}" "${HOME}/.local/bin" "${HOME}/.local/share/applications"
    echo partial > "${PM_DIR}/partial"
    touch "${HOME}/.local/bin/postman" "${HOME}/.local/share/applications/postman.desktop"
    run channel_uninstall postman "${PM_SPEC}"
    assert_status 0
    assert_missing "${PM_DIR}"
    assert_missing "${HOME}/.local/bin/postman"
    assert_missing "${HOME}/.local/share/applications/postman.desktop"
}

t_postman_dry_run_downloads_and_writes_nothing_and_a_bad_spec_is_rejected() {
    postman_fixture
    MANAGE_DRY_RUN=1
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl --proto =https"
    assert_not_called curl
    assert_missing "${HOME}/Applications"
    MANAGE_DRY_RUN=0
    run channel_install postman 'http://dl.pstmn.io/download/latest/{arch};title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;amd64=linux64'
    assert_status 1
    run channel_install postman 'https://dl.pstmn.io/x/{arch};title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;amd64=linux64 $(id)'
    assert_status 1
    assert_not_called curl
}

t_app_tarball_rejects_a_spec_without_its_required_options_or_with_paths_that_escape_the_app_dir() {
    postman_fixture
    local base='https://dl.pstmn.io/download/latest/{arch}' spec
    run channel_install postman "${base};title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;amd64=linux64"
    assert_status 0
    rm -rf "${PM_DIR}"
    run channel_install postman "${base};dir=Postman;bin=Postman;icon=app/icon.png;amd64=linux64"
    assert_status 1; assert_out_has "the spec has no title= option."
    run channel_install postman "${base};title=Postman;bin=Postman;icon=app/icon.png;amd64=linux64"
    assert_status 1; assert_out_has "the spec has no dir= option."
    run channel_install postman "${base};title=Postman;dir=Postman;icon=app/icon.png;amd64=linux64"
    assert_status 1; assert_out_has "the spec has no bin= option."
    run channel_install postman "${base};title=Postman;dir=Postman;bin=Postman;amd64=linux64"
    assert_status 1; assert_out_has "the spec needs desktop= or icon=."
    for spec in \
        "title=Postman;dir=Postman;bin=../Postman;icon=app/icon.png;amd64=linux64" \
        "title=Postman;dir=Postman;bin=/bin/sh;icon=app/icon.png;amd64=linux64" \
        "title=Postman;dir=Postman;bin=Postman;icon=../../etc/passwd;amd64=linux64" \
        "title=Postman;dir=a/b;bin=Postman;icon=app/icon.png;amd64=linux64" \
        "title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;strip=0;amd64=linux64" \
        'title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;feed=$(id);amd64=linux64'; do
        : > "${TEST_TMP}/calls-curl"
        run channel_install postman "${base};${spec}"
        assert_status 1
        assert_not_called curl
    done
    assert_missing "${PM_DIR}"
}

run_tests "$@"
