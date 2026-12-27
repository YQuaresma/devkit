#!/usr/bin/env bash
# Tests for install/library.sh, the command-line helpers of run-manifest.sh.
# Run: bash tests/test-library.sh [name-substring...]
# MANAGE_* are read by the functions under test, not by this file.
# shellcheck disable=SC2034
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=../bin/functions.sh
source "${BIN_DIR}/functions.sh"
# shellcheck source=../install/library.sh
source "${REPO_ROOT}/install/library.sh"

usage() { echo "USAGE(${1:-0})"; exit "${1:-0}"; }
manage_reset() { MANAGE_MODE=""; MANAGE_ONLY=(); MANAGE_DRY_RUN=0; MANAGE_FLAGS=(); MANAGE_ITEMS=(alpha beta gamma); }

t_manage_parse_args_reads_mode_only_dry_run_and_extra_flags() {
    manage_reset
    manage_parse_args "--refresh-keys" --install --only gamma --only alpha --dry-run --refresh-keys
    assert_eq install "${MANAGE_MODE}"
    assert_eq "gamma alpha" "${MANAGE_ONLY[*]}"
    assert_eq 1 "${MANAGE_DRY_RUN}"
    manage_flag_given --refresh-keys || fail "extra flag not recorded"
    ! manage_flag_given --other || fail "an unseen flag must not count"
    manage_reset
    manage_parse_args "" --upgrade
    assert_eq upgrade "${MANAGE_MODE}"
    manage_reset
    manage_parse_args "" --list
    assert_eq list "${MANAGE_MODE}"
}

t_manage_parse_args_rejects_misuse_with_the_scripts_usage() {
    manage_reset
    local bad
    for bad in "" "--install --uninstall" "--bogus" "install" "--only alpha" "--list --only alpha" "--list --dry-run" "--install --refresh-keys"; do
        manage_reset
        # shellcheck disable=SC2086  # word splitting of the case string is the point
        run manage_parse_args "" ${bad}
        assert_status 1
        assert_out_has "USAGE(1)"
    done
    manage_reset
    run manage_parse_args "" --install --only
    assert_status 1
    assert_out_has "--only needs a name"
    manage_reset
    run manage_parse_args "" --install --only nope
    assert_status 1
    assert_out_has "Unknown name: nope"
    manage_reset
    run manage_parse_args "" --help
    assert_status 0
    assert_out_has "USAGE(0)"
}

t_manage_parse_args_quotes_hostile_names_in_messages() {
    manage_reset
    local raw
    raw="$(manage_parse_args "" --install --only $'x\rinjected' 2>&1 || true)"
    [[ "${raw}" != *$'\r'* ]] || fail "a control character from the argument reached the terminal"
}

t_manage_selected_keeps_list_order_whatever_the_order_of_only() {
    manage_reset
    assert_eq $'alpha\nbeta\ngamma' "$(manage_selected)"
    MANAGE_ONLY=(gamma alpha)
    assert_eq $'alpha\ngamma' "$(manage_selected)"
    MANAGE_ONLY=(beta beta)
    assert_eq beta "$(manage_selected)"
}

run_tests "$@"
