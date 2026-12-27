#!/usr/bin/env bash
# Tests for the aitmp stage of bin/sys-cleanup.sh (~/Developer/AI/_tmp), under a throwaway
# $HOME with macOS simulated by a uname stub.
# Run: bash tests/test-sys-cleanup.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
SCRIPT="${BIN_DIR}/sys-cleanup.sh"

# setup — macOS simulation, an empty _tmp folder and a Trash to move into.
setup() {
    stub uname 'echo Darwin'
    ROOT="${HOME}/Developer/AI/_tmp"
    mkdir -p "${ROOT}" "${HOME}/.Trash"
}

# age PATH — make PATH and everything under it 30 days old.
age() { find "$1" -exec touch -t 202001010000 {} +; }

# repo_with_worktree NAME — a repository with one commit and a linked worktree NAME inside _tmp.
repo_with_worktree() {
    git init -q "${TEST_TMP}/repo" || exit 1
    git -C "${TEST_TMP}/repo" commit -q --allow-empty -m init || exit 1
    git -C "${TEST_TMP}/repo" worktree add -q "${ROOT}/$1" -b "$1" || exit 1
}

t_a_missing_folder_is_skipped() {
    stub uname 'echo Darwin'
    run bash "${SCRIPT}" --only aitmp --apply --yes
    assert_status 0
    assert_out_has "does not exist; skipped"
}

t_dry_run_lists_old_entries_and_removes_nothing() {
    setup
    mkdir "${ROOT}/old-dir"; touch "${ROOT}/old-dir/f"; age "${ROOT}/old-dir"
    run bash "${SCRIPT}" --only aitmp
    assert_status 0
    assert_out_has "${ROOT}/old-dir"
    assert_out_has "(dry-run) would"
    assert_exists "${ROOT}/old-dir"
}

t_apply_moves_old_entries_to_the_trash_and_keeps_recent_ones() {
    setup
    touch "${ROOT}/old-file"; age "${ROOT}/old-file"
    touch "${ROOT}/new-file"
    run bash "${SCRIPT}" --only aitmp --apply --yes
    assert_status 0
    assert_missing "${ROOT}/old-file"
    assert_exists "${HOME}/.Trash/old-file"
    assert_exists "${ROOT}/new-file"
}

t_a_folder_with_a_recent_file_inside_is_kept() {
    setup
    mkdir -p "${ROOT}/busy/sub"; touch "${ROOT}/busy/sub/f"; age "${ROOT}/busy"
    touch "${ROOT}/busy/sub/f"
    run bash "${SCRIPT}" --only aitmp --apply --yes
    assert_status 0
    assert_exists "${ROOT}/busy/sub/f"
}

t_days_sets_the_age_limit() {
    setup
    touch "${ROOT}/f"; age "${ROOT}/f"
    run bash "${SCRIPT}" --only aitmp --apply --yes --days 100000
    assert_status 0
    assert_exists "${ROOT}/f"
}

t_an_old_clean_worktree_is_removed_with_git_and_its_branch_stays() {
    need_cmd git
    setup
    repo_with_worktree feat-old
    age "${ROOT}/feat-old"
    run bash "${SCRIPT}" --only aitmp --apply --yes
    assert_status 0
    assert_missing "${ROOT}/feat-old"
    assert_missing "${HOME}/.Trash/feat-old"
    assert_eq "" "$(git -C "${TEST_TMP}/repo" worktree list --porcelain | grep -F feat-old || true)" "worktree still registered"
    git -C "${TEST_TMP}/repo" rev-parse --verify -q feat-old >/dev/null || fail "the branch must survive the worktree"
}

t_a_worktree_with_uncommitted_changes_is_kept() {
    need_cmd git
    setup
    repo_with_worktree feat-dirty
    touch "${ROOT}/feat-dirty/unsaved"
    age "${ROOT}/feat-dirty"
    run bash "${SCRIPT}" --only aitmp --apply --yes
    assert_status 0
    assert_exists "${ROOT}/feat-dirty/unsaved"
    assert_out_has "Kept ${ROOT}/feat-dirty"
}

run_tests "$@"
