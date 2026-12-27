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

run_tests "$@"
