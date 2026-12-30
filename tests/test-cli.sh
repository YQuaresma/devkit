#!/usr/bin/env bash
# Tests for npm/cli.js, the npx installer: it clones the repo at the latest release, links its bin/ and install/
# into ~/.devkit, and upgrades by fast-forwarding to a release tag.
# Run against a local "origin" (DEVKIT_REPO) and the sandbox $HOME; nothing touches the network.
# Run: bash tests/test-cli.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLI="${REPO_ROOT}/npm/cli.js"
# The real node binary, resolved now: a version-manager shim (asdf) breaks under the sandbox $HOME.
NODE_BIN="$(node -p 'process.execPath' 2>/dev/null || true)"
ORIGIN="" ; CHECKOUT="" ; TEST_FPR="" ; OTHER_FPR=""

# use_test_key [NAME] — a throwaway signing key in a short-path GNUPGHOME (gpg sockets need a short path, so /tmp
# rather than the sandbox), removed when the test ends. The first call sets TEST_FPR (the "release key" of the
# test), a later one OTHER_FPR (a key the installer must not trust).
use_test_key() {
    need_cmd gpg
    if [[ -z "${GNUPGHOME:-}" ]]; then
        export GNUPGHOME; GNUPGHOME="$(mktemp -d /tmp/dk-gpg.XXXXXX)"
        trap 'gpgconf --kill gpg-agent >/dev/null 2>&1; rm -rf "${GNUPGHOME}"' EXIT
    fi
    gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key "${1:-Test} <t@t.test>" ed25519 sign never 2>/dev/null
    local fpr; fpr="$(gpg --with-colons --list-keys "${1:-Test}" | awk -F: '/^fpr:/ { print $10; exit }')"
    if [[ -z "${TEST_FPR}" ]]; then TEST_FPR="${fpr}"; else OTHER_FPR="${fpr}"; fi
}

# setup_origin — a repo with bin/functions.sh on main, tagged v1.0.0; env pointing the installer at it.
setup_origin() {
    [[ -x "${NODE_BIN}" ]] || skip "node is not installed"
    use_test_key
    gpg --armor --export "${TEST_FPR}" > "${TEST_TMP}/release-key.asc"
    # TEST ONLY overrides of the pinned release key (see npm/cli.js); production reads npm/release-key.asc.
    export DEVKIT_TEST_RELEASE_KEY_FILE="${TEST_TMP}/release-key.asc" DEVKIT_TEST_RELEASE_FPR="${TEST_FPR}"
    ORIGIN="${TEST_TMP}/origin"
    CHECKOUT="${TEST_TMP}/checkout"
    git init -q -b main "${ORIGIN}"
    mkdir -p "${ORIGIN}/bin" "${ORIGIN}/install"
    : > "${ORIGIN}/install/run-manifest.sh"
    echo one > "${ORIGIN}/bin/functions.sh"
    git -C "${ORIGIN}" add . && git -C "${ORIGIN}" commit -qm one && git -C "${ORIGIN}" -c "user.signingkey=${TEST_FPR}" tag -s v1.0.0 -m v1.0.0
    export DEVKIT_REPO="${ORIGIN}" DEVKIT_REPO_DIR="${CHECKOUT}"
}

# release TAG — a new commit on origin's main, tagged TAG.
release() {
    echo "$1" > "${ORIGIN}/bin/functions.sh"
    git -C "${ORIGIN}" commit -qam "${2:-$1}" && git -C "${ORIGIN}" -c "user.signingkey=${TEST_FPR}" tag -s "$1" -m "$1"
}

# release_as KIND TAG — like release, but KIND is unsigned (annotated, no signature), lightweight, or other (signed by a key
# that is not the release key).
release_as() {
    echo "$2" > "${ORIGIN}/bin/functions.sh"
    git -C "${ORIGIN}" commit -qam "$2"
    case "$1" in
        unsigned) git -C "${ORIGIN}" tag -a "$2" -m "$2" ;;
        lightweight) git -C "${ORIGIN}" tag "$2" ;;
        other) [[ -n "${OTHER_FPR}" ]] || use_test_key Other
               git -C "${ORIGIN}" -c "user.signingkey=${OTHER_FPR}" tag -s "$2" -m "$2" ;;
    esac
}

cli() { run "${NODE_BIN}" "${CLI}" "$@"; }

t_install_clones_the_latest_release_and_links_bin_and_install() {
    setup_origin
    release v1.1.0
    echo unreleased >> "${ORIGIN}/bin/functions.sh"
    git -C "${ORIGIN}" commit -qam "after the release"
    cli install
    assert_status 0
    assert_out_has "Release v1.1.0"
    assert_eq "$(git -C "${CHECKOUT}" rev-parse "v1.1.0^{commit}")" "$(git -C "${CHECKOUT}" rev-parse HEAD)" "checkout not on the latest release"
    [[ -d "${HOME}/.devkit" && ! -L "${HOME}/.devkit" ]] || fail "~/.devkit must be a real folder"
    assert_symlink "${HOME}/.devkit/bin" "${CHECKOUT}/bin"
    assert_symlink "${HOME}/.devkit/install" "${CHECKOUT}/install"
    assert_eq $'bin\ninstall' "$(ls "${HOME}/.devkit")" "only bin and install are linked"
    [[ ! -e "${HOME}/bin" ]] || fail "nothing is linked into ~/bin"
    assert_out_has "run-manifest.sh --cli --install"
}

t_install_twice_changes_nothing_the_second_time() {
    setup_origin
    cli install
    cli install
    assert_status 0
    assert_out_has "Using the existing checkout"
    assert_out_lacks "linked "
}

t_install_keeps_what_else_is_in_a_devkit_folder_and_stops_at_a_link_elsewhere() {
    setup_origin
    mkdir -p "${HOME}/.devkit"
    echo mine > "${HOME}/.devkit/keep"
    cli install
    assert_status 0
    assert_file_is "${HOME}/.devkit/keep" mine
    assert_symlink "${HOME}/.devkit/bin" "${CHECKOUT}/bin"
    rm -rf "${HOME}/.devkit"
    ln -s "${TEST_TMP}" "${HOME}/.devkit"
    cli install
    assert_status 1
    assert_out_has "is a link to somewhere else"
}

t_install_replaces_the_whole_folder_link_of_an_earlier_install() {
    setup_origin
    git clone -q "${ORIGIN}" "${CHECKOUT}"
    ln -s "${CHECKOUT}" "${HOME}/.devkit"
    cli install
    assert_status 0
    [[ -d "${HOME}/.devkit" && ! -L "${HOME}/.devkit" ]] || fail "~/.devkit must become a real folder"
    assert_symlink "${HOME}/.devkit/install" "${CHECKOUT}/install"
}

t_install_refuses_a_target_folder_that_is_not_a_checkout() {
    setup_origin
    mkdir -p "${CHECKOUT}"
    cli install
    assert_status 1
    assert_out_has "is not a git checkout"
    assert_missing "${HOME}/.devkit"
}

t_check_reports_a_newer_release_with_status_1_and_up_to_date_with_0() {
    setup_origin
    cli install
    cli check
    assert_status 0
    assert_out_has "up to date at v1.0.0"
    release v1.0.1
    cli check
    assert_status 1
    assert_out_has "release v1.0.1 is available"
}

# seed_release TAG CONTENT — a release whose .zshrc.seed holds CONTENT.
seed_release() {
    printf '%s\n' "$2" > "${ORIGIN}/.zshrc.seed"
    git -C "${ORIGIN}" add .zshrc.seed
    release "$1"
}

t_install_puts_the_seed_at_zshrc_and_keeps_no_backup_when_there_was_none() {
    setup_origin
    seed_release v1.1.0 "seed one"
    cli install
    assert_status 0
    assert_out_has "installed ~/.zshrc from .zshrc.seed"
    assert_file_is "${HOME}/.zshrc" "seed one"
    assert_mode "${HOME}/.zshrc" 600
    assert_eq "" "$(ls -d "${HOME}"/.zshrc.bak-* 2>/dev/null)" "no backup without an earlier file"
}

t_install_backs_up_a_different_zshrc_and_does_it_only_once() {
    setup_origin
    seed_release v1.1.0 "seed one"
    echo "mine" > "${HOME}/.zshrc"
    cli install
    assert_status 0
    assert_out_has "backed up ~/.zshrc to ${HOME}/.zshrc.bak-"
    assert_file_is "${HOME}/.zshrc" "seed one"
    local bak; bak="$(ls "${HOME}"/.zshrc.bak-*)"
    assert_file_is "${bak}" "mine"
    assert_mode "${bak}" 600
    cli install
    assert_status 0
    assert_out_lacks "backed up ~/.zshrc"
    assert_out_lacks "installed ~/.zshrc"
    assert_eq 1 "$(ls "${HOME}"/.zshrc.bak-* | wc -l | tr -d ' ')" "an identical ~/.zshrc must not be backed up again"
}

t_install_leaves_an_identical_zshrc_alone_even_through_a_link() {
    setup_origin
    seed_release v1.1.0 "seed one"
    echo "seed one" > "${TEST_TMP}/real-zshrc"
    ln -s "${TEST_TMP}/real-zshrc" "${HOME}/.zshrc"
    cli install
    assert_status 0
    assert_symlink "${HOME}/.zshrc" "${TEST_TMP}/real-zshrc"
    assert_eq "" "$(ls -d "${HOME}"/.zshrc.bak-* 2>/dev/null)" "an identical file is not replaced"
}

t_install_writes_the_seed_through_a_zshrc_link_and_keeps_the_link() {
    setup_origin
    seed_release v1.1.0 "seed one"
    echo "managed elsewhere" > "${TEST_TMP}/real-zshrc"
    ln -s "${TEST_TMP}/real-zshrc" "${HOME}/.zshrc"
    cli install
    assert_status 0
    assert_out_has "through the ~/.zshrc link"
    assert_symlink "${HOME}/.zshrc" "${TEST_TMP}/real-zshrc"
    assert_file_is "${TEST_TMP}/real-zshrc" "seed one"
    assert_file_is "$(ls "${HOME}"/.zshrc.bak-*)" "managed elsewhere"
    [[ ! -L "$(ls "${HOME}"/.zshrc.bak-*)" ]] || fail "the backup must be a copy, not a link"
    assert_mode "$(ls "${HOME}"/.zshrc.bak-*)" 600
    cli install
    assert_status 0
    assert_out_lacks "copied ~/.zshrc"
    assert_out_lacks "through the ~/.zshrc link"
    assert_eq 1 "$(ls "${HOME}"/.zshrc.bak-* | wc -l | tr -d ' ')" "a link whose content is already backed up is not copied again"
}

t_install_leaves_zshrc_alone_when_asked_or_when_the_release_has_no_seed() {
    setup_origin
    echo "mine" > "${HOME}/.zshrc"
    cli install
    assert_status 0
    assert_file_is "${HOME}/.zshrc" "mine"
    seed_release v1.1.0 "seed one"
    git -C "${CHECKOUT}" fetch -q --tags origin && git -C "${CHECKOUT}" merge -q --ff-only v1.1.0
    DEVKIT_SKIP_ZSHRC=1 cli install
    assert_status 0
    assert_file_is "${HOME}/.zshrc" "mine"
    assert_eq "" "$(ls -d "${HOME}"/.zshrc.bak-* 2>/dev/null)" "skipped means no backup either"
}

t_upgrade_refreshes_zshrc_only_when_the_seed_changed() {
    setup_origin
    seed_release v1.1.0 "seed one"
    cli install
    release v1.1.1
    cli upgrade
    assert_status 0
    assert_out_lacks "installed ~/.zshrc"
    assert_file_is "${HOME}/.zshrc" "seed one"
    seed_release v1.2.0 "seed two"
    cli upgrade
    assert_status 0
    assert_out_has "backed up ~/.zshrc"
    assert_file_is "${HOME}/.zshrc" "seed two"
    assert_file_is "$(ls "${HOME}"/.zshrc.bak-*)" "seed one"
}

t_uninstall_does_not_touch_zshrc() {
    setup_origin
    seed_release v1.1.0 "seed one"
    cli install
    cli uninstall
    assert_status 0
    assert_file_is "${HOME}/.zshrc" "seed one"
}

t_upgrade_fast_forwards_to_the_latest_release() {
    setup_origin
    cli install
    release v1.0.1
    cli upgrade
    assert_status 0
    assert_out_has "updated to v1.0.1"
    assert_eq "$(git -C "${CHECKOUT}" rev-parse "v1.0.1^{commit}")" "$(git -C "${CHECKOUT}" rev-parse HEAD)"
}

t_upgrade_refuses_to_run_over_local_changes_and_leaves_the_checkout_alone() {
    setup_origin
    cli install
    release v1.0.1
    echo local >> "${CHECKOUT}/bin/functions.sh"
    local before; before="$(git -C "${CHECKOUT}" rev-parse HEAD)"
    cli upgrade
    assert_status 1
    assert_out_has "has local changes"
    assert_eq "${before}" "$(git -C "${CHECKOUT}" rev-parse HEAD)"
}

t_upgrade_repairs_a_missing_link_even_when_already_up_to_date() {
    setup_origin
    cli install
    rm "${HOME}/.devkit/bin"
    cli upgrade
    assert_status 0
    assert_out_has "up to date at v1.0.0"
    assert_symlink "${HOME}/.devkit/bin" "${CHECKOUT}/bin"
}

t_uninstall_removes_only_its_own_links_and_keeps_the_checkout() {
    setup_origin
    cli install
    cli uninstall
    assert_status 0
    assert_missing "${HOME}/.devkit"
    assert_exists "${CHECKOUT}/.git"
}

t_an_unknown_command_prints_usage_and_exits_2() {
    [[ -x "${NODE_BIN}" ]] || skip "node is not installed"
    cli frobnicate
    assert_status 2
    assert_out_has "Usage: npx 'github:YQuaresma/devkit#semver:*'"
}

# -------------------------------------------------------------- release signatures

t_install_refuses_an_unsigned_latest_release_and_leaves_no_checkout() {
    setup_origin
    release_as unsigned v1.1.0
    cli install
    assert_status 1
    assert_out_has "refusing v1.1.0"
    assert_missing "${CHECKOUT}"
    assert_missing "${HOME}/.devkit"
}

t_install_refuses_a_lightweight_tag_and_one_signed_by_another_key() {
    setup_origin
    release_as lightweight v1.1.0
    cli install
    assert_status 1
    assert_out_has "refusing v1.1.0"
    assert_missing "${CHECKOUT}"
    release_as other v1.2.0
    cli install
    assert_status 1
    assert_out_has "refusing v1.2.0"
    assert_missing "${CHECKOUT}"
}

t_upgrade_refuses_unsigned_and_wrong_key_releases_even_when_the_callers_assume_yes() {
    setup_origin
    cli install
    local before; before="$(git -C "${CHECKOUT}" rev-parse HEAD)"
    release_as unsigned v1.0.1
    CLI_ASSUME_YES=1 cli upgrade
    assert_status 1
    assert_out_has "refusing v1.0.1"
    assert_eq "${before}" "$(git -C "${CHECKOUT}" rev-parse HEAD)" "moved to an unsigned release"
    release_as other v1.0.2
    CLI_ASSUME_YES=1 cli upgrade v1.0.2
    assert_status 1
    assert_out_has "refusing v1.0.2"
    assert_eq "${before}" "$(git -C "${CHECKOUT}" rev-parse HEAD)" "moved to a release signed by another key"
}

t_the_test_key_override_needs_both_variables_and_production_trusts_only_the_pinned_key() {
    setup_origin
    release v1.1.0
    unset DEVKIT_TEST_RELEASE_KEY_FILE
    cli install
    assert_status 1
    assert_out_has "refusing v1.1.0"
    export DEVKIT_TEST_RELEASE_KEY_FILE="${TEST_TMP}/release-key.asc"
    unset DEVKIT_TEST_RELEASE_FPR
    cli install
    assert_status 1
    assert_out_has "refusing v1.1.0"
}

t_the_shipped_release_key_has_the_pinned_fingerprint() {
    need_cmd gpg
    local gh; gh="$(mktemp -d /tmp/dk-gpg.XXXXXX)"
    GNUPGHOME="${gh}" gpg --batch --quiet --import "${REPO_ROOT}/npm/release-key.asc" 2>/dev/null
    local fpr; fpr="$(GNUPGHOME="${gh}" gpg --with-colons --list-keys | awk -F: '/^fpr:/ { print $10; exit }')"
    GNUPGHOME="${gh}" gpgconf --kill gpg-agent >/dev/null 2>&1; rm -rf "${gh}"
    assert_eq "EE31823D2AEF2A36B2C8921BF8917E2CD78733A5" "${fpr}"
    grep -q 'RELEASE_FPR = "EE31823D2AEF2A36B2C8921BF8917E2CD78733A5"' "${CLI}" || fail "cli.js does not pin the fingerprint"
    grep -q '"npm"' "${REPO_ROOT}/package.json" || fail "package.json does not ship npm/ (and so the key)"
}

t_prerelease_and_foreign_tags_are_never_releases() {
    setup_origin
    release v1.0.1
    release v2.0.0-rc1
    release x-9.0.0
    release v1.0.2b
    cli install
    assert_status 0
    assert_out_has "Release v1.0.1"
    cli check
    assert_status 0
    assert_out_has "up to date at v1.0.1"
    cli upgrade v2.0.0-rc1
    assert_status 1
    assert_out_has "a release is a tag like v1.2.3"
}

t_control_characters_in_commit_subjects_never_reach_the_terminal_on_upgrade() {
    setup_origin
    cli install
    release v1.0.1 "$(printf 'fix \033[31mFAKE\r\033]52;c;x\007overwrite')"
    cli upgrade
    assert_status 0
    assert_out_has "fix [31mFAKE]52;c;xoverwrite"
    [[ "${OUT}" != *$'\r'* && "${OUT}" != *$'\e'* && "${OUT}" != *$'\a'* ]] || fail "control bytes from a commit subject reached the output"
}

# -------------------------------------------------------------- paths

t_a_relative_repo_dir_is_resolved_before_linking() {
    setup_origin
    export DEVKIT_REPO_DIR="rel/checkout"
    cli install
    assert_status 0
    assert_symlink "${HOME}/.devkit/bin" "${TEST_TMP}/rel/checkout/bin"
    [[ -f "${HOME}/.devkit/bin/functions.sh" ]] || fail "the link dangles"
}

t_uninstall_keeps_a_dangling_devkit_link_when_the_checkout_is_missing() {
    setup_origin
    ln -s "${TEST_TMP}/gone" "${HOME}/.devkit"
    cli uninstall
    assert_status 0
    [[ -L "${HOME}/.devkit" ]] || fail "removed a ~/.devkit link that does not point at the checkout"
}

# -------------------------------------------------------------- scripts/release.sh

# setup_release_repo — a clone of a bare origin on main with scripts/release.sh from this repo, tagged v1.0.0.
setup_release_repo() {
    need_cmd gpg
    RORIGIN="${TEST_TMP}/rorigin.git"; RREPO="${TEST_TMP}/rrepo"
    git init -q --bare -b main "${RORIGIN}"
    git clone -q "${RORIGIN}" "${RREPO}" 2>/dev/null
    git -C "${RREPO}" checkout -q -b main
    mkdir -p "${RREPO}/scripts"
    cp "${REPO_ROOT}/scripts/release.sh" "${RREPO}/scripts/release.sh"
    echo one > "${RREPO}/f"
    git -C "${RREPO}" add . && git -C "${RREPO}" commit -qm one && git -C "${RREPO}" tag v1.0.0
    echo two > "${RREPO}/f"
    git -C "${RREPO}" commit -qam "$(printf 'two \033[31mFAKE\r\033[2Jhidden')"
    git -C "${RREPO}" push -q -u origin main --tags
}

release_sh() { run /bin/sh "${RREPO}/scripts/release.sh" "$@"; }

t_release_tags_are_signed_with_the_configured_key_and_pushed() {
    use_test_key
    setup_release_repo
    git -C "${RREPO}" config user.signingkey "${TEST_FPR}"
    release_sh patch --yes
    assert_status 0
    assert_out_has "Pushed v1.0.1"
    git -C "${RORIGIN}" cat-file tag v1.0.1 | grep -q 'BEGIN PGP SIGNATURE' || fail "the pushed tag is not signed"
}

t_release_refuses_when_signing_fails_and_pushes_nothing() {
    use_test_key
    setup_release_repo
    git -C "${RREPO}" config user.signingkey "0000000000000000000000000000000000000000"
    release_sh patch --yes
    assert_status 1
    assert_out_has "signing the tag failed"
    assert_eq "" "$(git -C "${RREPO}" tag --list v1.0.1)" "a tag was created"
    assert_eq "" "$(git -C "${RORIGIN}" tag --list v1.0.1)" "a tag was pushed"
}

t_release_accepts_only_the_strict_tag_rule_and_ignores_prerelease_tags_when_bumping() {
    use_test_key
    setup_release_repo
    git -C "${RREPO}" config user.signingkey "${TEST_FPR}"
    release_sh v2.0.0-rc1 --dry-run
    assert_status 2
    assert_out_has "not a release tag"
    release_sh vfoo --dry-run
    assert_status 2
    git -C "${RREPO}" tag v9.9.9-rc1
    release_sh patch --dry-run
    assert_status 0
    assert_out_has "v1.0.0 -> v1.0.1"
}

t_release_strips_control_characters_from_the_commit_list() {
    use_test_key
    setup_release_repo
    release_sh patch --dry-run
    assert_status 0
    assert_out_has "two [31mFAKE[2Jhidden"
    [[ "${OUT}" != *$'\r'* && "${OUT}" != *$'\e'* ]] || fail "control bytes from a commit subject reached the output"
}

run_tests "$@"
