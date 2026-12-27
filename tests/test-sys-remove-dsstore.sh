#!/usr/bin/env bash
# Tests for bin/sys-remove-dsstore.sh.
# Run: bash tests/test-sys-remove-dsstore.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
SCRIPT="${BIN_DIR}/sys-remove-dsstore.sh"

# tree — a throwaway directory with .DS_Store files at two depths plus decoys.
tree() {
    mkdir -p "${TEST_TMP}/t/sub/deep"
    touch "${TEST_TMP}/t/.DS_Store" "${TEST_TMP}/t/sub/.DS_Store" "${TEST_TMP}/t/sub/deep/.DS_Store"
    touch "${TEST_TMP}/t/keep.txt" "${TEST_TMP}/t/x.DS_Store" "${TEST_TMP}/t/.DS_Store.bak"
    cd "${TEST_TMP}/t" || exit 1
}

t_it_finds_functions_sh_when_run_through_a_symlink_in_another_folder() {
    mkdir -p "${TEST_TMP}/bin" "${TEST_TMP}/rel"
    ln -s "${SCRIPT}" "${TEST_TMP}/bin/sys-remove-dsstore.sh"
    run bash "${TEST_TMP}/bin/sys-remove-dsstore.sh" -h
    assert_status 0
    assert_out_has "Usage: sys-remove-dsstore.sh"
    # a link that points to a link, the target given relative to the link's folder
    ln -s ../bin/sys-remove-dsstore.sh "${TEST_TMP}/rel/again.sh"
    run bash "${TEST_TMP}/rel/again.sh" -h
    assert_status 0
    assert_out_has "Usage: again.sh"
}

t_help_exits_0_with_usage() {
    run bash "${SCRIPT}" -h
    assert_status 0
    assert_out_has "Usage: sys-remove-dsstore.sh"
}

t_unknown_option_exits_1() {
    run bash "${SCRIPT}" --bogus
    assert_status 1
    assert_out_has "Unknown option: --bogus"
}

t_reports_when_there_is_nothing_to_delete() {
    mkdir "${TEST_TMP}/empty"
    run bash "${SCRIPT}" "${TEST_TMP}/empty"
    assert_status 0
    assert_out_has "No .DS_Store files found"
}

t_dry_run_lists_files_and_deletes_nothing() {
    tree
    run bash "${SCRIPT}" -d
    assert_status 0
    assert_out_has "Found 1 .DS_Store file(s)"
    assert_out_has "Dry run"
    assert_exists "${TEST_TMP}/t/.DS_Store"
}

t_default_scope_is_the_given_directory_only() {
    tree
    run_stdin 'y\n' bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Removed 1 .DS_Store file(s)"
    assert_missing "${TEST_TMP}/t/.DS_Store"
    assert_exists "${TEST_TMP}/t/sub/.DS_Store"
    assert_exists "${TEST_TMP}/t/sub/deep/.DS_Store"
}

t_recursive_removes_every_depth() {
    tree
    run_stdin 'y\n' bash "${SCRIPT}" -r
    assert_status 0
    assert_out_has "Removed 3 .DS_Store file(s)"
    assert_missing "${TEST_TMP}/t/.DS_Store"
    assert_missing "${TEST_TMP}/t/sub/.DS_Store"
    assert_missing "${TEST_TMP}/t/sub/deep/.DS_Store"
}

t_only_files_named_exactly_dsstore_are_touched() {
    tree
    run_stdin 'y\n' bash "${SCRIPT}" -r
    assert_exists "${TEST_TMP}/t/keep.txt"
    assert_exists "${TEST_TMP}/t/x.DS_Store"
    assert_exists "${TEST_TMP}/t/.DS_Store.bak"
}

t_a_directory_named_dsstore_is_not_deleted() {
    mkdir -p "${TEST_TMP}/t/.DS_Store"
    touch "${TEST_TMP}/t/.DS_Store/inner"
    run_stdin 'y\n' bash "${SCRIPT}" -r "${TEST_TMP}/t"
    assert_out_has "No .DS_Store files found"
    assert_exists "${TEST_TMP}/t/.DS_Store/inner"
}

t_declining_the_prompt_deletes_nothing() {
    tree
    run_stdin 'n\n' bash "${SCRIPT}" -r
    assert_status 0
    assert_out_has "Aborted"
    assert_exists "${TEST_TMP}/t/.DS_Store"
    assert_exists "${TEST_TMP}/t/sub/.DS_Store"
}

t_no_tty_means_no_deletion() {
    tree
    run bash "${SCRIPT}" -r   # stdin at EOF: confirm declines
    assert_out_has "Aborted"
    assert_exists "${TEST_TMP}/t/.DS_Store"
}

t_directory_argument_may_come_before_or_after_flags() {
    tree
    cd "${TEST_TMP}" || exit 1
    run_stdin 'y\n' bash "${SCRIPT}" t -r
    assert_out_has "Removed 3 .DS_Store file(s)"
}

t_paths_with_spaces_and_newlines_are_deleted_intact() {
    local weird="${TEST_TMP}/t/we ird"$'\n'"dir"
    mkdir -p "${weird}" "${TEST_TMP}/t/bystander"
    touch "${weird}/.DS_Store" "${TEST_TMP}/t/bystander/keep"
    # A line-split of the newline would name these two paths; neither exists to delete.
    touch "${TEST_TMP}/t/we ird" "${TEST_TMP}/t/dir"
    run_stdin 'y\n' bash "${SCRIPT}" -r "${TEST_TMP}/t"
    assert_status 0
    assert_missing "${weird}/.DS_Store"
    assert_exists "${TEST_TMP}/t/we ird"
    assert_exists "${TEST_TMP}/t/dir"
    assert_exists "${TEST_TMP}/t/bystander/keep"
}

run_tests "$@"
