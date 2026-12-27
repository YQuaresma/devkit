#!/usr/bin/env bash
# Tests for npm/cli.js, the npx installer: it clones the repo at the latest release, links its bin/ and install/
# into ~/.devkit and sys-update.sh into the bin folder, and upgrades by fast-forwarding to a release tag.
# Run against a local "origin" (DEVKIT_REPO) and the sandbox $HOME; nothing touches the network.
# Run: bash tests/test-cli.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

CLI="${REPO_ROOT}/npm/cli.js"
# The real node binary, resolved now: a version-manager shim (asdf) breaks under the sandbox $HOME.
NODE_BIN="$(node -p 'process.execPath' 2>/dev/null || true)"
ORIGIN="" ; CHECKOUT="" ; BINDIR=""

# setup_origin — a repo with bin/sys-update.sh on main, tagged v1.0.0; env pointing the installer at it.
setup_origin() {
    [[ -x "${NODE_BIN}" ]] || skip "node is not installed"
    ORIGIN="${TEST_TMP}/origin"
    CHECKOUT="${TEST_TMP}/checkout"
    BINDIR="${HOME}/bin"
    git init -q -b main "${ORIGIN}"
    mkdir -p "${ORIGIN}/bin" "${ORIGIN}/install"
    : > "${ORIGIN}/install/run-manifest.sh"
    echo one > "${ORIGIN}/bin/sys-update.sh"
    echo one > "${ORIGIN}/bin/sys-cleanup.sh"
    echo one > "${ORIGIN}/bin/sys-remove-dsstore.sh"
    git -C "${ORIGIN}" add . && git -C "${ORIGIN}" commit -qm one && git -C "${ORIGIN}" tag -a v1.0.0 -m v1.0.0
    export DEVKIT_REPO="${ORIGIN}" DEVKIT_REPO_DIR="${CHECKOUT}" DEVKIT_BIN_DIR="${BINDIR}"
}

# release TAG — a new commit on origin's main, tagged TAG.
release() {
    echo "$1" > "${ORIGIN}/bin/sys-update.sh"
    git -C "${ORIGIN}" commit -qam "$1" && git -C "${ORIGIN}" tag -a "$1" -m "$1"
}

cli() { run "${NODE_BIN}" "${CLI}" "$@"; }

t_install_clones_the_latest_release_and_links_devkit_and_sys_update() {
    setup_origin
    release v1.1.0
    echo unreleased >> "${ORIGIN}/bin/sys-update.sh"
    git -C "${ORIGIN}" commit -qam "after the release"
    cli install
    assert_status 0
    assert_out_has "Release v1.1.0"
    assert_eq "$(git -C "${CHECKOUT}" rev-parse "v1.1.0^{commit}")" "$(git -C "${CHECKOUT}" rev-parse HEAD)" "checkout not on the latest release"
    [[ -d "${HOME}/.devkit" && ! -L "${HOME}/.devkit" ]] || fail "~/.devkit must be a real folder"
    assert_symlink "${HOME}/.devkit/bin" "${CHECKOUT}/bin"
    assert_symlink "${HOME}/.devkit/install" "${CHECKOUT}/install"
    assert_eq $'bin\ninstall' "$(ls "${HOME}/.devkit")" "only bin and install are linked"
    assert_symlink "${BINDIR}/sys-update.sh" "${HOME}/.devkit/bin/sys-update.sh"
    assert_symlink "${BINDIR}/sys-cleanup.sh" "${HOME}/.devkit/bin/sys-cleanup.sh"
    assert_symlink "${BINDIR}/sys-remove-dsstore.sh" "${HOME}/.devkit/bin/sys-remove-dsstore.sh"
    assert_out_has "run-manifest.sh --install"
}

t_install_twice_changes_nothing_the_second_time() {
    setup_origin
    cli install
    cli install
    assert_status 0
    assert_out_has "Using the existing checkout"
    assert_out_lacks "linked "
    assert_missing "${BINDIR}.backup"
}

t_install_backs_up_a_sys_update_that_is_in_the_way() {
    setup_origin
    mkdir -p "${BINDIR}"
    echo mine > "${BINDIR}/sys-update.sh"
    cli install
    assert_status 0
    assert_symlink "${BINDIR}/sys-update.sh" "${HOME}/.devkit/bin/sys-update.sh"
    assert_file_is "$(echo "${BINDIR}.backup"/*/sys-update.sh)" mine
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
    echo local >> "${CHECKOUT}/bin/sys-update.sh"
    local before; before="$(git -C "${CHECKOUT}" rev-parse HEAD)"
    cli upgrade
    assert_status 1
    assert_out_has "has local changes"
    assert_eq "${before}" "$(git -C "${CHECKOUT}" rev-parse HEAD)"
}

t_upgrade_repairs_a_missing_link_even_when_already_up_to_date() {
    setup_origin
    cli install
    rm "${BINDIR}/sys-update.sh"
    cli upgrade
    assert_status 0
    assert_out_has "up to date at v1.0.0"
    assert_symlink "${BINDIR}/sys-update.sh" "${HOME}/.devkit/bin/sys-update.sh"
}

t_uninstall_removes_only_its_own_links_and_keeps_the_checkout() {
    setup_origin
    cli install
    cli uninstall
    assert_status 0
    assert_missing "${HOME}/.devkit"
    assert_missing "${BINDIR}/sys-update.sh"
    assert_exists "${CHECKOUT}/.git"
    # a foreign file of the same name is not ours to remove
    mkdir -p "${BINDIR}"
    echo mine > "${BINDIR}/sys-update.sh"
    cli uninstall
    assert_file_is "${BINDIR}/sys-update.sh" mine
}

t_an_unknown_command_prints_usage_and_exits_2() {
    [[ -x "${NODE_BIN}" ]] || skip "node is not installed"
    cli frobnicate
    assert_status 2
    assert_out_has "Usage: npx 'github:YQuaresma/devkit#semver:*'"
}

run_tests "$@"
