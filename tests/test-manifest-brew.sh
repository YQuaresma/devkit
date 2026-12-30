#!/usr/bin/env bash
# Tests for install/channels/brew.sh, sourced the way run-manifest.sh sources it, against a stubbed brew.
# Run: bash tests/test-manifest-brew.sh [name-substring...]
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

use_brew() {
    MANAGE_DRY_RUN=0
    # shellcheck disable=SC1090
    source "${REPO_ROOT}/install/channels/brew.sh"
}

t_installed_matches_the_whole_name_only() {
    use_brew
    stub brew 'printf "gitea\ngit-lfs\ngit\n"'
    run channel_installed git "git;bootstrap"
    assert_status 0
    stub brew 'printf "gitea\ngit-lfs\n"'
    run channel_installed git "git"
    assert_status 1
}

t_installed_survives_a_long_listing_when_the_name_comes_first() {
    # `grep -q` exits at the first hit; piping brew into it died with SIGPIPE (141) under pipefail.
    use_brew
    stub brew 'echo git; i=0; while [ $i -lt 200000 ]; do echo "pkg$i"; i=$((i+1)); done'
    set -o pipefail
    run channel_installed git "git"
    assert_status 0
}

t_a_cask_is_looked_up_in_the_cask_list_and_installed_with_adopt() {
    use_brew
    stub brew 'case "$*" in "list --cask -1") echo codex ;; esac'
    run channel_installed codex "--cask codex"
    assert_status 0
    run channel_install codex "--cask codex"
    assert_eq "install --cask --adopt codex" "$(calls brew | tail -1)"
}

t_a_tap_formula_is_listed_by_its_short_name() {
    use_brew
    stub brew 'echo omp'
    run channel_installed omp "can1357/tap/omp"
    assert_status 0
}

# tap_fixture — a git repo standing for the tap's clone ($TAP_DIR, origin: itself) with two commits, TAP_A then TAP_B
# (HEAD), and a brew stub that answers `--repo`, `outdated` and logs HOMEBREW_NO_AUTO_UPDATE with every call.
tap_fixture() {
    TAP_DIR="${TEST_TMP}/taps/homebrew-orca"
    mkdir -p "${TAP_DIR}"
    git -C "${TAP_DIR}" init -q
    git -C "${TAP_DIR}" remote add origin "${TAP_DIR}"
    echo 1 >"${TAP_DIR}/c"; git -C "${TAP_DIR}" add c; git -C "${TAP_DIR}" commit -q -m one
    TAP_A="$(git -C "${TAP_DIR}" rev-parse HEAD)"
    echo 2 >"${TAP_DIR}/c"; git -C "${TAP_DIR}" commit -q -am two
    TAP_B="$(git -C "${TAP_DIR}" rev-parse HEAD)"
    export TAP_DIR
    stub brew 'echo "auto=${HOMEBREW_NO_AUTO_UPDATE:-unset}" >>"$TEST_TMP/brew-env"
case "$*" in "--repo "*) echo "$TAP_DIR" ;; "outdated "*) echo orca ;; esac'
    TAP_SPEC="--cask stablyai/orca/orca;tap-ref=${TAP_A}"
}

t_a_third_party_tap_is_checked_out_at_the_pinned_commit_before_the_install() {
    use_brew; tap_fixture
    run channel_install orca "${TAP_SPEC}"
    assert_status 0
    assert_eq "${TAP_A}" "$(git -C "${TAP_DIR}" rev-parse HEAD)" "tap HEAD is the pinned commit, not its tip"
    assert_eq "" "$(git -C "${TAP_DIR}" symbolic-ref -q HEAD || true)" "detached"
    assert_eq "tap stablyai/orca" "$(calls brew | sed -n 1p)"
    assert_eq "install --cask --adopt stablyai/orca/orca" "$(calls brew | tail -1)"
    assert_eq "auto=1" "$(tail -1 "${TEST_TMP}/brew-env")" "brew must not auto-update (it would move the tap back)"
}

t_an_invalid_or_misplaced_pin_is_refused_before_brew_runs() {
    use_brew; tap_fixture
    run channel_install codex "--cask codex;tap-ref=${TAP_A}"
    assert_status 1
    assert_out_has "only applies to a third-party tap"
    run channel_upgrade orca "--cask stablyai/orca/orca;tap-ref=main"
    assert_status 1
    run channel_install orca "--cask stablyai/orca/orca;tap-ref=${TAP_A:0:10}"
    assert_status 1
    assert_not_called brew
    assert_eq "${TAP_B}" "$(git -C "${TAP_DIR}" rev-parse HEAD)" "tap untouched"
}

t_a_pinned_commit_the_tap_does_not_have_fails_the_row_without_installing() {
    use_brew; tap_fixture
    run channel_install orca "--cask stablyai/orca/orca;tap-ref=$(printf '3%.0s' {1..40})"
    assert_status 1
    [[ "$(calls brew)" != *"install"* ]] || fail "installed from an unpinned tap: $(calls brew)"
}

t_upgrade_repins_the_tap_and_asks_for_outdated_packages_uncached() {
    use_brew; tap_fixture
    export CLI_CACHE_DIR="${TEST_TMP}/cache"; mkdir -p "${CLI_CACHE_DIR}"
    printf 'stale\n' >"${CLI_CACHE_DIR}/brew-outdated--cask"
    run channel_upgrade orca "${TAP_SPEC}"
    assert_status 0
    assert_eq "${TAP_A}" "$(git -C "${TAP_DIR}" rev-parse HEAD)"
    assert_eq "upgrade --cask stablyai/orca/orca" "$(calls brew | tail -1)"
    assert_eq "auto=1" "$(tail -1 "${TEST_TMP}/brew-env")"
}

t_packages_without_tap_ref_are_not_pinned() {
    use_brew
    stub brew 'exit 0'
    stub git 'exit 99'
    run channel_install codex "--cask codex"
    assert_status 0
    run channel_install x "homebrew/cask/x"
    assert_status 0
    run channel_install gh "gh"
    assert_status 0
    run channel_install orca "--cask stablyai/orca/orca"
    assert_status 0
    assert_not_called git
    assert_eq "" "$(calls brew | grep -E '^tap' || true)"
}

t_tap_dry_run_only_reports_the_pinning_commands() {
    use_brew; tap_fixture
    MANAGE_DRY_RUN=1
    run channel_install orca "${TAP_SPEC}"
    assert_status 0
    assert_out_has "Would run: brew tap stablyai/orca"
    assert_out_has "checkout --quiet --detach ${TAP_A}"
    assert_out_has "Would run: brew install --cask --adopt stablyai/orca/orca"
    assert_not_called brew
    assert_eq "${TAP_B}" "$(git -C "${TAP_DIR}" rev-parse HEAD)"
}

t_bump_pins_the_tip_of_the_tap_repository_and_leaves_homebrew_rows_alone() {
    use_brew
    stub git 'case "$*" in "ls-remote -- https://github.com/stablyai/homebrew-orca HEAD") printf "%s\tHEAD\n" "'"$(printf '4%.0s' {1..40})"'" ;; *) exit 1 ;; esac'
    run _brew_bump "--cask stablyai/orca/orca;tap-ref=$(printf '3%.0s' {1..40})"
    assert_status 0
    assert_eq "--cask stablyai/orca/orca;tap-ref=$(printf '4%.0s' {1..40})" "${OUT}"
    run _brew_bump "--cask stablyai/orca/orca"
    assert_eq "--cask stablyai/orca/orca" "${OUT}" "an unpinned row stays unpinned"
    run _brew_bump "--cask codex;locate=codex"
    assert_eq "--cask codex;locate=codex" "${OUT}"
    stub git 'exit 1'
    run _brew_bump "--cask stablyai/orca/orca;tap-ref=$(printf '3%.0s' {1..40})"
    assert_status 1
}

run_tests "$@"
