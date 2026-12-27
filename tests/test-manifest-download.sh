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

for fn in spec_main spec_opt spec_set cli_run; do
    load_function "${REPO_ROOT}/install/run-manifest.sh" "${fn}"
done

SHA_GOOD="$(printf 'a%.0s' {1..64})"
SHA_BAD="$(printf 'b%.0s' {1..64})"
GH_PINS="tag=v1.2.3"
YQ_SPEC="mikefarah/yq;tag=v1.2.3;amd64=yq_linux_amd64;arm64=yq_linux_arm64;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
ASDF_SPEC="asdf-vm/asdf;tag=v1.2.3;amd64=asdf-{tag}-linux-amd64.tar.gz;arm64=asdf-{tag}-linux-arm64.tar.gz;extract=asdf;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
FONT_SPEC="ryanoasis/nerd-fonts;tag=v1.2.3;asset=Inconsolata.zip;sha256=${SHA_GOOD};dest=~/.local/share/fonts"

# use_channel NAME [DIGEST] — source a channel and stub the tools it calls. gh reports the latest tag $GH_TAG (v9.9.9:
# newer than the pinned v1.2.3 of the specs, so a channel that followed "latest" shows) and, for releases/tags/<tag>,
# the digest $GH_DIGEST (default: the good one); curl copies $CURL_SRC; sha256sum reports $SHA_GOOD.
use_channel() {
    MANAGE_DRY_RUN=0
    export FAKE_ARCH="${FAKE_ARCH:-x86_64}" GH_TAG="${GH_TAG:-v9.9.9}"
    export GH_DIGEST="${2-sha256:${SHA_GOOD}}" SHA_GOOD CURL_SRC="${TEST_TMP}/payload"
    stub uname 'if [[ "$1" == -m ]]; then echo "${FAKE_ARCH}"; else exec /usr/bin/uname "$@"; fi'
    stub gh 'case "$*" in *releases/latest*) echo "${GH_TAG}" ;; *releases/tags/*) echo "${GH_DIGEST}" ;; esac'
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
    run channel_install gitleaks "gitleaks/gitleaks;tag=v1.2.3;amd64=gitleaks_{version}_linux_x64.tar.gz;arm64=gitleaks_{version}_linux_arm64.tar.gz;extract=gitleaks;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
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

t_ghr_installs_the_pinned_tag_not_the_latest_one_and_never_asks_the_api() {
    use_channel github-release
    payload_binary
    run channel_install yq "${YQ_SPEC}"
    assert_status 0
    [[ "$(calls curl)" == *"/yq/releases/download/v1.2.3/yq_linux_amd64" ]] || fail "not the pinned tag: $(calls curl)"
    assert_not_called gh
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
    assert_eq "tool version v1.2.3 (${HOME}/.local/bin/yq) (latest v9.9.9)" "${OUT}"
}

t_ghr_a_pinned_sha256_mismatch_is_refused_and_leaves_the_existing_binary_untouched() {
    use_channel github-release
    payload_binary v9.9.9
    existing_binary yq "old yq"
    run channel_install yq "${YQ_SPEC//sha256-amd64=${SHA_GOOD}/sha256-amd64=${SHA_BAD}}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_eq "old yq" "$("${HOME}/.local/bin/yq")" "existing binary"
    assert_eq "yq" "$(ls -A "${HOME}/.local/bin")" "no temp files left"
    # no override: CLI_ASSUME_YES does not accept it either
    CLI_ASSUME_YES=1 run channel_upgrade yq "${YQ_SPEC//sha256-amd64=${SHA_GOOD}/sha256-amd64=${SHA_BAD}}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_eq "old yq" "$("${HOME}/.local/bin/yq")" "existing binary"
}

t_ghr_refuses_a_spec_without_its_pins_before_downloading() {
    use_channel github-release
    payload_binary
    existing_binary yq "old yq"
    run channel_install yq 'mikefarah/yq;amd64=yq_linux_amd64;arm64=yq_linux_arm64'
    assert_status 1
    assert_out_has "no pinned release tag"
    run channel_install yq "mikefarah/yq;tag=v1.2.3;amd64=yq_linux_amd64;arm64=yq_linux_arm64"
    assert_status 1
    assert_out_has "no pinned sha256 of the amd64 asset"
    run channel_install yq "${YQ_SPEC//sha256-amd64=${SHA_GOOD}/sha256-amd64=not-a-hash}"
    assert_status 1
    assert_out_has "Invalid sha256 of the amd64 asset"
    run channel_upgrade yq 'mikefarah/yq;amd64=yq_linux_amd64;arm64=yq_linux_arm64'
    assert_status 1
    assert_not_called curl
    assert_eq "old yq" "$("${HOME}/.local/bin/yq")" "existing binary"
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

t_ghr_upgrade_is_a_noop_when_the_installed_version_is_the_pinned_tag() {
    use_channel github-release
    payload_binary v1.2.3
    existing_binary yq "yq version v1.2.3"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_not_called curl
}

t_ghr_upgrade_moves_to_the_pinned_tag_and_never_to_the_newer_latest_release() {
    use_channel github-release
    payload_binary v1.2.3
    existing_binary yq "yq version v1.0.0"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_eq "tool version v1.2.3" "$("${HOME}/.local/bin/yq")" "upgraded binary"
    [[ "$(calls curl)" == *"/download/v1.2.3/yq_linux_amd64" ]] || fail "not the pinned tag: $(calls curl)"
    # on the pinned tag already, a newer latest release changes nothing
    : >"${TEST_TMP}/calls-curl"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_not_called curl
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
    assert_not_called gh
    assert_missing "${HOME}/.local/bin"
}

t_ghr_dry_run_upgrade_downloads_nothing() {
    use_channel github-release
    MANAGE_DRY_RUN=1
    existing_binary yq "yq version v1.0.0"
    run channel_upgrade yq "${YQ_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl"
    assert_not_called curl
    assert_eq "yq version v1.0.0" "$("${HOME}/.local/bin/yq")" "existing binary"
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
    run channel_install yq "mikefarah/yq;tag=v1.2.3;amd64=../../etc/passwd;arm64=x;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
    assert_status 1
    assert_not_called curl
    run channel_install yq "mikefarah/yq;tag=v1.2.3;amd64=yq;arm64=yq;extract=../x;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
    assert_status 1
    run channel_install yq "mikefarah/yq;tag=../v1;amd64=yq;arm64=yq;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
    assert_status 1
    run channel_install '../yq' "${YQ_SPEC}"
    assert_status 1
    assert_not_called curl
}

t_ghr_extract_asset_placeholder_is_the_asset_name_without_its_tar_gz() {
    use_channel github-release
    mkdir -p "${TEST_TMP}/pkg/uv-x86_64-unknown-linux-gnu"
    printf '#!/bin/sh\necho "uv 1.2.3"\n' >"${TEST_TMP}/pkg/uv-x86_64-unknown-linux-gnu/uv"
    chmod 755 "${TEST_TMP}/pkg/uv-x86_64-unknown-linux-gnu/uv"
    tar -czf "${TEST_TMP}/payload" -C "${TEST_TMP}/pkg" uv-x86_64-unknown-linux-gnu
    run channel_install uv "astral-sh/uv;tag=v1.2.3;amd64=uv-x86_64-unknown-linux-gnu.tar.gz;arm64=uv-aarch64-unknown-linux-gnu.tar.gz;extract={asset}/uv;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}"
    assert_status 0
    assert_eq "uv 1.2.3" "$("${HOME}/.local/bin/uv")" "extracted binary"
}

# --bump: the hook prints the spec with the newest tag and the digests of that tag's own release (never of "latest").
t_ghr_bump_pins_the_latest_tag_and_the_digest_of_that_tags_release() {
    use_channel github-release "sha256:${SHA_BAD}"
    GH_TAG=v2.0.0; export GH_TAG
    run _github_release_bump "${YQ_SPEC}"
    assert_status 0
    assert_eq "mikefarah/yq;tag=v2.0.0;amd64=yq_linux_amd64;arm64=yq_linux_arm64;sha256-amd64=${SHA_BAD};sha256-arm64=${SHA_BAD}" "${OUT}"
    [[ "$(calls gh)" == *"repos/mikefarah/yq/releases/tags/v2.0.0"*"yq_linux_arm64"* ]] || fail "digest not read from the tag's release: $(calls gh)"
    assert_not_called curl
}

t_ghr_bump_fills_pins_a_row_does_not_have_yet_and_expands_the_tag_in_asset_names() {
    use_channel github-release
    GH_TAG=v2.0.0; export GH_TAG
    run _github_release_bump "asdf-vm/asdf;amd64=asdf-{tag}-linux-amd64.tar.gz;arm64=asdf-{tag}-linux-arm64.tar.gz;extract=asdf"
    assert_status 0
    assert_eq "asdf-vm/asdf;amd64=asdf-{tag}-linux-amd64.tar.gz;arm64=asdf-{tag}-linux-arm64.tar.gz;extract=asdf;tag=v2.0.0;sha256-amd64=${SHA_GOOD};sha256-arm64=${SHA_GOOD}" "${OUT}"
    [[ "$(calls gh)" == *"asdf-v2.0.0-linux-amd64.tar.gz"* ]] || fail "asset name not expanded: $(calls gh)"
}

t_ghr_bump_prints_nothing_and_fails_when_an_asset_has_no_digest() {
    use_channel github-release ""
    GH_TAG=v2.0.0; export GH_TAG
    run _github_release_bump "${YQ_SPEC}"
    assert_status 1
    assert_out_has "No sha256 digest published for yq_linux_amd64"
    assert_out_lacks "tag=v2.0.0"
}

# ------------------------------------------------------------------ download-zip

# zip_stubs — unzip lists $UNZIP_LIST for -Z1 and "extracts" it into the -d directory; fc-cache logs.
zip_stubs() {
    export UNZIP_LIST="${TEST_TMP}/zip-list"
    printf '%s\n' "Inconsolata/" "Inconsolata/A.ttf" "Inconsolata/B.ttf" >"${UNZIP_LIST}"
    echo zipdata >"${TEST_TMP}/payload"
    stub unzip 'if [[ "$1" == -Z1 ]]; then cat "${UNZIP_LIST}"; exit 0; fi
if [[ "$1" == -Z ]]; then
    printf "Archive:  x.zip\n"
    while IFS= read -r f; do
        case "${f}" in */) m="drwxr-xr-x" ;; *) m="${UNZIP_MODE:--rw-r--r--}" ;; esac
        printf "%s  3.0 unx        4 bX defN 26-Jan-01 00:00 %s\n" "${m}" "${f}"
    done <"${UNZIP_LIST}"
    printf "3 files, 8 bytes uncompressed\n"
    exit 0
fi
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
    assert_eq "v1.2.3 (${HOME}/.local/share/fonts) (latest v9.9.9)" "${OUT}"
}

t_zip_a_pinned_sha256_mismatch_unpacks_nothing_and_has_no_override() {
    use_channel download-zip
    zip_stubs
    local bad="${FONT_SPEC//sha256=${SHA_GOOD}/sha256=${SHA_BAD}}"
    run channel_install nerd-font-inconsolata "${bad}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_missing "${HOME}/.local/share/fonts"
    assert_missing "${HOME}/.local/state/run-manifest/nerd-font-inconsolata.files"
    assert_not_called fc-cache
    CLI_ASSUME_YES=1 run channel_upgrade nerd-font-inconsolata "${bad}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_missing "${HOME}/.local/share/fonts"
}

t_zip_refuses_a_spec_without_its_pins_before_downloading() {
    use_channel download-zip
    zip_stubs
    run channel_install nerd-font-inconsolata 'ryanoasis/nerd-fonts;asset=Inconsolata.zip;dest=~/.local/share/fonts'
    assert_status 1
    assert_out_has "no pinned release tag"
    run channel_install nerd-font-inconsolata 'ryanoasis/nerd-fonts;tag=v1.2.3;asset=Inconsolata.zip;dest=~/.local/share/fonts'
    assert_status 1
    assert_out_has "no pinned sha256 of the zip"
    assert_not_called curl
    assert_not_called fc-cache
}

t_zip_refuses_an_archive_with_a_symlink_entry_and_unpacks_nothing() {
    use_channel download-zip
    zip_stubs
    printf '%s\n' "Inconsolata/" "Inconsolata/A.ttf" "Inconsolata/B.ttf" >"${UNZIP_LIST}"
    UNZIP_MODE=lrwxrwxrwx run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 1
    assert_out_has "holds a symbolic link"
    assert_missing "${HOME}/.local/share/fonts"
    assert_missing "${HOME}/.local/state/run-manifest/nerd-font-inconsolata.files"
    assert_not_called fc-cache
    # the same archive with plain files is accepted
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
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

t_zip_upgrade_moves_only_to_the_pinned_release_never_to_the_latest_one() {
    use_channel download-zip
    zip_stubs
    run channel_install nerd-font-inconsolata "${FONT_SPEC}"
    assert_status 0
    assert_eq "v1.2.3" "$(<"${HOME}/.local/state/run-manifest/nerd-font-inconsolata.version")" "recorded tag"
    : >"${TEST_TMP}/calls-curl"
    run channel_upgrade nerd-font-inconsolata "${FONT_SPEC}"
    assert_not_called curl
    run channel_upgrade nerd-font-inconsolata "${FONT_SPEC//v1.2.3/v1.3.0}"
    assert_status 0
    [[ "$(calls curl)" == *"/download/v1.3.0/Inconsolata.zip" ]] || fail "not the pinned tag: $(calls curl)"
    assert_eq "v1.3.0" "$(<"${HOME}/.local/state/run-manifest/nerd-font-inconsolata.version")" "recorded tag"
}

t_zip_bump_pins_the_latest_tag_and_the_digest_of_the_zip_in_that_release() {
    use_channel download-zip "sha256:${SHA_BAD}"
    GH_TAG=v3.0.0; export GH_TAG
    run _download_zip_bump "${FONT_SPEC}"
    assert_status 0
    assert_eq "ryanoasis/nerd-fonts;tag=v3.0.0;asset=Inconsolata.zip;sha256=${SHA_BAD};dest=~/.local/share/fonts" "${OUT}"
    [[ "$(calls gh)" == *"releases/tags/v3.0.0"*"Inconsolata.zip"* ]] || fail "digest not read from the tag's release: $(calls gh)"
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
    run channel_install nerd-font-inconsolata "ryanoasis/nerd-fonts;tag=v1.2.3;asset=Inconsolata.zip;sha256=${SHA_GOOD};dest=~/../etc"
    assert_status 1
}

# ------------------------------------------------------------- app-tarball

JB_NOTE='Launch it once from your app menu — Toolbox sets up its own autostart entry, icon, and jetbrains:// URI handler on first run.'

# dpkg_arch — a dpkg that only answers --print-architecture, with $DEB_ARCH (default amd64).
dpkg_arch() { stub dpkg 'echo "${DEB_ARCH:-amd64}"'; export DEB_ARCH="${DEB_ARCH:-amd64}"; }

# jb_spec RELEASE SHA — the Toolbox row: a versioned url ({arch} is empty on amd64), pinned checksums, a release feed.
jb_spec() {
    printf '%s' "https://dl.example/toolbox/jetbrains-toolbox-{release}{arch}.tar.gz;title=JetBrains Toolbox;dir=jetbrains-toolbox;bin=bin/jetbrains-toolbox;strip=1;desktop=bin/jetbrains-toolbox.desktop;note=${JB_NOTE};release=$1;release-feed=https://dl.example/feed;release-key=.TBA[0].build;amd64=;arm64=-arm64;sha256-amd64=$2;sha256-arm64=$2"
}

# toolbox_fixture — a fake Toolbox tarball served by a stub curl for any release; the vendor's .sha256 file holds the
# real checksum unless $SERVED_SHA is set; the feed names release 9.10. Sets JB_SPEC (release 9.9, correct pins).
toolbox_fixture() {
    MANAGE_DRY_RUN=0
    dpkg_arch
    JB_DIR="${HOME}/Applications/jetbrains-toolbox"
    local src="${TEST_TMP}/pkg/jetbrains-toolbox-9.9"
    mkdir -p "${src}/bin"
    printf '#!/bin/sh\necho toolbox\n' > "${src}/bin/jetbrains-toolbox"; chmod +x "${src}/bin/jetbrains-toolbox"
    printf '[Desktop Entry]\nExec=jetbrains-toolbox\n' > "${src}/bin/jetbrains-toolbox.desktop"
    tar -czf "${TEST_TMP}/toolbox.tar.gz" -C "${TEST_TMP}/pkg" jetbrains-toolbox-9.9
    TARBALL_SHA="$(shasum -a 256 "${TEST_TMP}/toolbox.tar.gz" | awk '{print $1}')"
    echo '{"TBA":[{"build":"9.10"}]}' > "${TEST_TMP}/feed.json"
    stub sha256sum 'shasum -a 256 "$@"'
    stub curl '
out=""; url=""
while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; url="$1"; shift; done
echo "curl $url" >> "$TEST_TMP/calls-curl-urls"
case "$url" in
    */feed) cat "$TEST_TMP/feed.json" ;;
    *.sha256) if [[ -n "$out" ]]; then printf "%s *toolbox.tar.gz\n" "${SERVED_SHA:-$TARBALL_SHA}" > "$out"; else printf "%s *toolbox.tar.gz\n" "${SERVED_SHA:-$TARBALL_SHA}"; fi ;;
    *.tar.gz) cp "$TEST_TMP/toolbox.tar.gz" "$out" ;;
    *) exit 22 ;;
esac'
    export TARBALL_SHA
    JB_SPEC="$(jb_spec 9.9 "${TARBALL_SHA}")"
    # shellcheck source=/dev/null
    source "${CHANNELS}/app-tarball.sh"
}

t_toolbox_is_extracted_linked_and_given_a_menu_entry_after_the_pinned_checksum_matches() {
    toolbox_fixture
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    [[ -x "${JB_DIR}/bin/jetbrains-toolbox" ]] || fail "binary not extracted with --strip-components=1"
    assert_symlink "${HOME}/.local/bin/jetbrains-toolbox" "${JB_DIR}/bin/jetbrains-toolbox"
    assert_file_is "${HOME}/.local/share/applications/jetbrains-toolbox.desktop" $'[Desktop Entry]\nExec='"${JB_DIR}/bin/jetbrains-toolbox"
    assert_out_has "Launch it once from your app menu"
    [[ "$(calls curl | head -1)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://dl.example/toolbox/jetbrains-toolbox-9.9.tar.gz" ]] || fail "not the pinned versioned url: $(calls curl)"
    channel_installed jetbrains-toolbox "${JB_SPEC}" || fail "installed once the binary exists"
    run channel_check jetbrains-toolbox "${JB_SPEC}"
    assert_eq "installed (${JB_DIR})" "${OUT}"
}

t_toolbox_with_a_wrong_pinned_checksum_is_not_installed_even_with_assume_yes() {
    toolbox_fixture
    CLI_ASSUME_YES=1 run channel_install jetbrains-toolbox "$(jb_spec 9.9 "${SHA_BAD}")"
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
    run channel_upgrade jetbrains-toolbox "$(jb_spec 9.9 "${SHA_BAD}")"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_exists "${JB_DIR}/stale-file"   # the old install is untouched by a bad download
    run channel_upgrade jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    assert_missing "${JB_DIR}/stale-file"
    [[ "$("${JB_DIR}/bin/jetbrains-toolbox")" == toolbox ]] || fail "new build not in place"
    assert_out_lacks "Launch it once"
}

t_toolbox_refuses_a_row_without_its_release_or_checksum_before_any_download() {
    toolbox_fixture
    run channel_install jetbrains-toolbox "${JB_SPEC//release=9.9;/}"
    assert_status 1
    assert_out_has "the spec has no release= option."
    run channel_install jetbrains-toolbox "${JB_SPEC//sha256-amd64=${TARBALL_SHA}/}"
    assert_status 1
    assert_out_has "no pinned sha256 of the amd64 tarball"
    run channel_upgrade jetbrains-toolbox "${JB_SPEC//sha256-amd64=${TARBALL_SHA}/sha256-amd64=nope}"
    assert_status 1
    assert_out_has "Invalid sha256 of the amd64 tarball"
    assert_not_called curl
    assert_missing "${JB_DIR}"
}

t_toolbox_arm64_gets_the_arm_build_and_other_architectures_are_refused_before_any_download() {
    toolbox_fixture
    export DEB_ARCH=arm64
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    [[ "$(calls curl)" == *"jetbrains-toolbox-9.9-arm64.tar.gz" ]] || fail "the x64 build was fetched on arm64: $(calls curl)"
    rm -rf "${JB_DIR}"; : > "${TEST_TMP}/calls-curl"
    export DEB_ARCH=armhf
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 1
    assert_out_has "jetbrains-toolbox is only installed here for amd64 and arm64 (this machine: armhf)"
    assert_not_called curl
}

t_toolbox_dry_run_fetches_and_writes_nothing() {
    toolbox_fixture
    MANAGE_DRY_RUN=1
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl --proto =https"
    assert_out_has "jetbrains-toolbox-9.9.tar.gz"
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

t_toolbox_rejects_a_url_that_is_not_https() {
    toolbox_fixture
    run channel_install jetbrains-toolbox "${JB_SPEC/https:\/\/dl.example\/toolbox/http://dl.example/toolbox}"
    assert_status 1
    run channel_install 'bad name' "${JB_SPEC}"
    assert_status 1
    assert_not_called curl
}

# An upgrade downloads the tarball again only when the pinned url differs from the one installed last.
t_toolbox_upgrade_skips_the_download_while_the_pinned_url_is_the_installed_one() {
    toolbox_fixture
    run channel_install jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    : > "${TEST_TMP}/calls-curl"; echo marker > "${JB_DIR}/marker"
    run channel_upgrade jetbrains-toolbox "${JB_SPEC}"
    assert_status 0
    assert_not_called curl
    [[ -e "${JB_DIR}/marker" ]] || fail "an unchanged install must be left alone"
    run channel_upgrade jetbrains-toolbox "$(jb_spec 9.10 "${TARBALL_SHA}")"
    assert_status 0
    [[ "$(calls curl)" == *"jetbrains-toolbox-9.10.tar.gz" ]] || fail "the new pin was not downloaded: $(calls curl)"
    [[ ! -e "${JB_DIR}/marker" ]] || fail "the new release replaces the old directory"
}

# --bump: release from the feed, checksums from the vendor's .sha256 files; without those, from the tarballs.
t_toolbox_bump_pins_the_feeds_release_with_the_vendors_checksum_files() {
    toolbox_fixture
    need_cmd jq
    SERVED_SHA="${SHA_BAD}" run _app_tarball_bump "${JB_SPEC}"
    assert_status 0
    assert_eq "$(jb_spec 9.10 "${SHA_BAD}")" "${OUT}"
    [[ "$(<"${TEST_TMP}/calls-curl-urls")" == *"jetbrains-toolbox-9.10.tar.gz.sha256"* ]] || fail "checksum file not asked for"
    ! grep -q 'toolbox-9.10.tar.gz$' "${TEST_TMP}/calls-curl-urls" || fail "the tarball was downloaded although a checksum file exists"
}

t_postman_bump_hashes_the_download_when_the_vendor_publishes_no_checksum_file() {
    need_cmd jq
    postman_fixture
    stub curl '
out=""; url=""
while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; url="$1"; shift; done
case "$url" in
    */api/version/latest) echo "{\"version\":\"13.0.1\"}" ;;
    *.sha256) exit 22 ;;
    *) cp "$TEST_TMP/postman.tgz" "$out" ;;
esac'
    stub sha256sum 'shasum -a 256 "$@"'
    local sha; sha="$(shasum -a 256 "${TEST_TMP}/postman.tgz" | awk '{print $1}')"
    run _app_tarball_bump "${PM_SPEC}"
    assert_status 0
    [[ "${OUT}" == *"release=13.0.1"*"sha256-amd64=${sha}"*"sha256-arm64=${sha}"* ]] || fail "unexpected spec: ${OUT}"
}

t_app_tarball_bump_fails_without_a_feed_or_a_readable_release() {
    need_cmd jq
    postman_fixture
    run _app_tarball_bump "${PM_SPEC//;release-feed=https:\/\/dl.pstmn.io\/api\/version\/latest/}"
    assert_status 1
    assert_out_has "--bump needs release-feed="
    stub curl 'echo "{}"'
    run _app_tarball_bump "${PM_SPEC}"
    assert_status 1
}

# ------------------------------------------------------------- postman

# postman_fixture — a fake Postman release tarball served by a stub curl. Sets PM_SPEC (release 12.0.0, correct pins).
postman_fixture() {
    MANAGE_DRY_RUN=0
    dpkg_arch
    PM_DIR="${HOME}/Applications/Postman"
    mkdir -p "${TEST_TMP}/pm/Postman/app"
    printf '#!/bin/sh\necho postman\n' > "${TEST_TMP}/pm/Postman/Postman"; chmod +x "${TEST_TMP}/pm/Postman/Postman"
    tar -czf "${TEST_TMP}/postman.tgz" -C "${TEST_TMP}/pm" Postman
    PM_SHA="$(shasum -a 256 "${TEST_TMP}/postman.tgz" | awk '{print $1}')"
    PM_SPEC="$(pm_spec 12.0.0 "${PM_SHA}")"
    stub sha256sum 'shasum -a 256 "$@"'
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done; cp "$TEST_TMP/postman.tgz" "$out"'
    # shellcheck source=/dev/null
    source "${CHANNELS}/app-tarball.sh"
}

# pm_spec RELEASE SHA — the Postman row: versioned url, pinned checksums for both architectures.
pm_spec() {
    printf '%s' "https://dl.pstmn.io/download/version/{release}/{arch};title=Postman;dir=Postman;bin=Postman;icon=app/resources/app/assets/icon.png;release=$1;release-feed=https://dl.pstmn.io/api/version/latest;release-key=.version;amd64=linux64;arm64=linux_arm64;sha256-amd64=$2;sha256-arm64=$2"
}

t_postman_is_extracted_linked_and_given_a_desktop_entry() {
    postman_fixture
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    [[ -x "${PM_DIR}/Postman" ]] || fail "binary missing"
    assert_symlink "${HOME}/.local/bin/postman" "${PM_DIR}/Postman"
    local desktop; desktop="$(<"${HOME}/.local/share/applications/postman.desktop")"
    [[ "${desktop}" == *"Exec=${PM_DIR}/Postman %U"* && "${desktop}" == *"Name=Postman"* ]] || fail "desktop entry: ${desktop}"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://dl.pstmn.io/download/version/12.0.0/linux64"* ]] || fail "wrong download: $(calls curl)"
    channel_installed postman "${PM_SPEC}" || fail "installed once the binary exists"
    run channel_check postman "${PM_SPEC}"
    assert_eq "installed (${PM_DIR})" "${OUT}"
}

t_postman_with_a_wrong_pinned_checksum_is_refused_and_a_row_without_one_too() {
    postman_fixture
    CLI_ASSUME_YES=1 run channel_install postman "$(pm_spec 12.0.0 "${SHA_BAD}")"
    assert_status 1
    assert_out_has "checksum mismatch — refusing to install"
    assert_missing "${PM_DIR}"
    run channel_install postman "${PM_SPEC//;sha256-amd64=${PM_SHA}/}"
    assert_status 1
    assert_out_has "no pinned sha256 of the amd64 tarball"
    run channel_upgrade postman "${PM_SPEC//;release=12.0.0/}"
    assert_status 1
    assert_missing "${PM_DIR}"
}

# An upgrade downloads the tarball again only when the pinned (versioned) url differs from the one installed last.
t_postman_upgrade_skips_the_download_while_the_pinned_release_is_installed() {
    postman_fixture
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    : > "${TEST_TMP}/calls-curl"; echo marker > "${PM_DIR}/marker"
    run channel_upgrade postman "${PM_SPEC}"
    assert_status 0
    assert_not_called curl
    [[ -e "${PM_DIR}/marker" ]] || fail "an unchanged install must be left alone"
    run channel_upgrade postman "$(pm_spec 12.1.0 "${PM_SHA}")"
    assert_status 0
    [[ "$(calls curl)" == *"/download/version/12.1.0/linux64" ]] || fail "a new pin must download: $(calls curl)"
    [[ ! -e "${PM_DIR}/marker" ]] || fail "the new release replaces the old directory"
    run channel_uninstall postman "${PM_SPEC}"
    [[ ! -e "$(_dl_stamp_file postman)" ]] || fail "uninstall must forget the stamp"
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

    # a corrupt tarball fails its checksum first; with the matching pin it fails to extract
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done; echo notatarball > "$out"'
    run channel_install postman "${PM_SPEC}"
    assert_status 1; assert_out_has "checksum mismatch"; assert_missing "${PM_DIR}"
    local sum; sum="$(printf 'notatarball\n' | shasum -a 256 | awk '{print $1}')"
    run channel_install postman "$(pm_spec 12.0.0 "${sum}")"
    assert_status 1; assert_out_has "Failed to extract Postman."; assert_missing "${PM_DIR}"
}

t_postman_arm64_gets_the_arm_build_and_other_architectures_are_refused_before_any_download() {
    postman_fixture
    export DEB_ARCH=arm64
    run channel_install postman "${PM_SPEC}"
    assert_status 0
    [[ "$(calls curl)" == *"/download/version/12.0.0/linux_arm64" ]] || fail "wrong Postman build: $(calls curl)"
    rm -rf "${PM_DIR}"; : > "${TEST_TMP}/calls-curl"
    export DEB_ARCH=armhf
    run channel_install postman "${PM_SPEC}"
    assert_status 1
    assert_out_has "postman is only installed here for amd64 and arm64 (this machine: armhf)"
    assert_not_called curl
}

t_postman_upgrade_downloads_the_pinned_release_over_the_old_one() {
    postman_fixture
    mkdir -p "${PM_DIR}"; printf '#!/bin/sh\necho old\n' > "${PM_DIR}/Postman"; chmod +x "${PM_DIR}/Postman"
    echo leftover > "${PM_DIR}/old-file"
    run channel_upgrade postman "${PM_SPEC}"
    assert_status 0
    assert_missing "${PM_DIR}/old-file"
    [[ "$("${PM_DIR}/Postman")" == postman ]] || fail "new build not in place"
    [[ "$(calls curl)" == *"download/version/12.0.0"* ]] || fail "no re-download: $(calls curl)"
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
    run channel_install postman "${PM_SPEC/https:\/\/dl.pstmn.io/http://dl.pstmn.io}"
    assert_status 1
    run channel_install postman "${PM_SPEC/title=Postman/title=Pos\$(id)}"
    assert_status 1
    assert_not_called curl
}

t_app_tarball_rejects_a_spec_without_its_required_options_or_with_paths_that_escape_the_app_dir() {
    postman_fixture
    local base='https://dl.pstmn.io/download/version/{release}/{arch}' pins=";release=12.0.0;sha256-amd64=${PM_SHA};sha256-arm64=${PM_SHA}" spec
    run channel_install postman "${base};title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;amd64=linux64${pins}"
    assert_status 0
    rm -rf "${PM_DIR}"
    run channel_install postman "${base};dir=Postman;bin=Postman;icon=app/icon.png;amd64=linux64${pins}"
    assert_status 1; assert_out_has "the spec has no title= option."
    run channel_install postman "${base};title=Postman;bin=Postman;icon=app/icon.png;amd64=linux64${pins}"
    assert_status 1; assert_out_has "the spec has no dir= option."
    run channel_install postman "${base};title=Postman;dir=Postman;icon=app/icon.png;amd64=linux64${pins}"
    assert_status 1; assert_out_has "the spec has no bin= option."
    run channel_install postman "${base};title=Postman;dir=Postman;bin=Postman;amd64=linux64${pins}"
    assert_status 1; assert_out_has "the spec needs desktop= or icon=."
    for spec in \
        "title=Postman;dir=Postman;bin=../Postman;icon=app/icon.png;amd64=linux64" \
        "title=Postman;dir=Postman;bin=/bin/sh;icon=app/icon.png;amd64=linux64" \
        "title=Postman;dir=Postman;bin=Postman;icon=../../etc/passwd;amd64=linux64" \
        "title=Postman;dir=a/b;bin=Postman;icon=app/icon.png;amd64=linux64" \
        "title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;strip=0;amd64=linux64" \
        'title=Postman;dir=Postman;bin=Postman;icon=app/icon.png;release=$(id);amd64=linux64'; do
        : > "${TEST_TMP}/calls-curl"
        run channel_install postman "${base};${spec}${pins}"
        assert_status 1
        assert_not_called curl
    done
    assert_missing "${PM_DIR}"
}

run_tests "$@"
