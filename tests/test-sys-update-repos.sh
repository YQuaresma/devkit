#!/usr/bin/env bash
# Tests for update_repo and update_devkit in bin/sys-update.sh — the gate that fast-forwards
# or rebases ~/.dotfiles, and the devkit upgrade gate, and then runs what it pulled, so it must fail closed. sys-update.sh
# runs main() on load and cannot be sourced; the function is extracted verbatim and exercised
# against a local bare "origin" and a second clone that plays upstream.
# Run: bash tests/test-sys-update-repos.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=../bin/functions.sh
source "${BIN_DIR}/functions.sh"

FUNC_SRC="$(awk '/^update_repo\(\) \{/ { p = 1 } p { print } p && /^}/ { exit }' "${BIN_DIR}/sys-update.sh")"
[[ -n "${FUNC_SRC}" ]] || { echo "could not extract update_repo from sys-update.sh" >&2; exit 1; }
eval "${FUNC_SRC}"
for fn in update_devkit update_repos; do
    eval "$(awk -v f="${fn}" '$0 == f "() {" { p = 1 } p { print } p && /^}/ { exit }' "${BIN_DIR}/sys-update.sh")"
done

ORIGIN="" ; SEED="" ; REPO=""

# setup_repos — origin.git, a seed clone (upstream's working copy) and ~/.dotfiles, all on main.
setup_repos() {
    ORIGIN="${TEST_TMP}/origin.git"; SEED="${TEST_TMP}/seed"; REPO="${HOME}/.dotfiles"
    git init -q --bare -b main "${ORIGIN}"
    git clone -q "${ORIGIN}" "${SEED}" 2>/dev/null
    git -C "${SEED}" checkout -q -b main
    echo base > "${SEED}/base.txt"
    git -C "${SEED}" add base.txt && git -C "${SEED}" commit -qm "base"
    git -C "${SEED}" push -q -u origin main
    git clone -q "${ORIGIN}" "${REPO}" 2>/dev/null
}

upstream_commit() {   # upstream_commit FILE TEXT [SUBJECT] [BRANCH]
    git -C "${SEED}" checkout -q "${4:-main}"
    mkdir -p "$(dirname "${SEED}/$1")"
    echo "$2" >> "${SEED}/$1"
    git -C "${SEED}" add "$1" && git -C "${SEED}" commit -qm "${3:-upstream $1}"
    git -C "${SEED}" push -q origin "${4:-main}"
}

local_commit() {   # local_commit FILE TEXT [SUBJECT]
    echo "$2" >> "${REPO}/$1"
    git -C "${REPO}" add "$1" && git -C "${REPO}" commit -qm "${3:-local $1}"
}

head_of() { git -C "${REPO}" rev-parse "${1:-HEAD}"; }
upstream_head() { git -C "${ORIGIN}" rev-parse "${1:-main}"; }

# -------------------------------------------------------------- nothing to do

t_a_missing_or_non_git_dotfiles_dir_is_skipped() {
    run update_repo dotfiles
    assert_status 0
    assert_out_has "isn't a git repo — skipping"
    mkdir -p "${HOME}/.dotfiles"
    run update_repo dotfiles
    assert_out_has "isn't a git repo — skipping"
}

t_a_detached_head_is_skipped() {
    setup_repos
    git -C "${REPO}" checkout -q --detach
    run update_repo dotfiles
    assert_status 0
    assert_out_has "detached HEAD"
    assert_out_has "skipping dotfiles update"
}

t_a_branch_without_an_upstream_is_left_alone() {
    setup_repos
    git -C "${REPO}" checkout -q -b scratch
    run update_repo dotfiles
    assert_status 0
    assert_out_has "'scratch' has no remote upstream branch"
}

t_up_to_date_is_reported() {
    setup_repos
    run update_repo dotfiles
    assert_status 0
    assert_out_has "already up to date"
}

t_a_branch_only_ahead_of_upstream_has_nothing_to_pull() {
    setup_repos
    local_commit mine.txt x
    local before; before="$(head_of)"
    run update_repo dotfiles
    assert_out_has "local branch is 1 commit(s) ahead"
    assert_eq "${before}" "$(head_of)"
}

t_uncommitted_changes_block_the_update() {
    setup_repos
    upstream_commit base.txt more
    echo dirty >> "${REPO}/base.txt"
    local before; before="$(head_of)"
    DOTFILES_UPDATE_ASSUME_YES=1 run update_repo dotfiles
    assert_out_has "uncommitted local changes — skipping"
    assert_eq "${before}" "$(head_of)"
    assert_eq dirty "$(tail -1 "${REPO}/base.txt")" "the working tree edit"
}

t_an_unreachable_upstream_is_skipped_not_fatal() {
    setup_repos
    git -C "${REPO}" remote set-url origin "${TEST_TMP}/does-not-exist.git"
    run update_repo dotfiles
    assert_status 0
    assert_out_has "Failed to fetch origin/main"
}

# -------------------------------------------------------------- the confirmation gate

t_without_a_tty_incoming_commits_are_listed_but_not_applied() {
    setup_repos
    upstream_commit script.sh "echo hi" "add script"
    local before; before="$(head_of)"
    run update_repo dotfiles      # stdin is /dev/null: nobody can answer
    assert_status 0
    assert_out_has "Incoming commits:"
    assert_out_has "add script"
    assert_out_has "UNSIGNED"
    assert_out_has "script.sh"
    assert_out_has "Not an interactive shell — skipping dotfiles update."
    assert_eq "${before}" "$(head_of)" "HEAD moved without confirmation"
    assert_missing "${REPO}/script.sh"
}

t_only_the_exact_value_1_counts_as_assume_yes() {
    setup_repos
    upstream_commit script.sh "echo hi"
    local before; before="$(head_of)"
    local v
    for v in yes true 0 "" y; do
        DOTFILES_UPDATE_ASSUME_YES="${v}" run update_repo dotfiles
        assert_out_has "Not an interactive shell"
        assert_eq "${before}" "$(head_of)" "HEAD moved with DOTFILES_UPDATE_ASSUME_YES='${v}'"
    done
}

t_assume_yes_fast_forwards_to_the_upstream_tip() {
    setup_repos
    upstream_commit script.sh "echo hi" "add script"
    DOTFILES_UPDATE_ASSUME_YES=1 run update_repo dotfiles
    assert_status 0
    assert_out_has "applying without prompting"
    assert_out_has "~/.dotfiles updated. (main)"
    assert_eq "$(upstream_head)" "$(head_of)"
    assert_exists "${REPO}/script.sh"
}

t_the_checked_out_branch_is_updated_from_its_own_upstream_and_never_switched() {
    setup_repos
    git -C "${SEED}" checkout -q -b feature
    git -C "${SEED}" push -q -u origin feature
    git -C "${REPO}" fetch -q origin
    git -C "${REPO}" checkout -q -b feature origin/feature 2>/dev/null
    upstream_commit feat.txt x "feature work" feature
    upstream_commit main-only.txt y "main work" main
    DOTFILES_UPDATE_ASSUME_YES=1 run update_repo dotfiles
    assert_eq feature "$(git -C "${REPO}" symbolic-ref --short HEAD)" "branch"
    assert_eq "$(upstream_head feature)" "$(head_of)"
    assert_exists "${REPO}/feat.txt"
    assert_missing "${REPO}/main-only.txt"
}

t_terminal_escape_sequences_in_commit_text_never_reach_the_output() {
    setup_repos
    upstream_commit evil.txt x "$(printf 'fix \033[31mFAKE\r\033[2Joverwrite')"
    local raw
    raw="$(update_repo dotfiles 2>&1 </dev/null)"
    [[ "${raw}" == *"fix [31mFAKE[2Joverwrite"* ]] || fail "commit subject should appear with control bytes removed"
    [[ "${raw}" != *$'\r'* ]] || fail "CR from a commit subject reached the terminal"
    [[ "${raw}" != *$'\e[31m'* && "${raw}" != *$'\e[2J'* ]] || fail "ESC sequence from a commit subject reached the terminal"
}

# -------------------------------------------------------------- the manifest/channels review

t_incoming_manifest_changes_are_diffed_before_the_confirmation() {
    setup_repos
    upstream_commit install/debian.cli.manifest "evil|apt|evil" "add a tool"
    DOTFILES_UPDATE_ASSUME_YES=1 run update_repo dotfiles
    assert_status 0
    assert_out_has "Incoming changes to the CLI manifest/channels"
    assert_out_has "+evil|apt|evil"
    local before_diff="${OUT%%+10|evil|apt*}" after_diff="${OUT#*+10|evil|apt}"
    [[ "${before_diff}" == *"Incoming changes to the CLI manifest/channels"* ]] || fail "diff header missing before the diff"
    [[ "${after_diff}" == *"applying without prompting"* ]] || fail "the diff must come before the confirmation step"
}

t_incoming_channel_script_changes_are_diffed_too() {
    setup_repos
    upstream_commit install/channels/apt.sh "sudo apt install -y something" "tweak apt channel"
    run update_repo dotfiles
    assert_out_has "Incoming changes to the CLI manifest/channels"
    assert_out_has "+sudo apt install -y something"
    assert_out_has "Not an interactive shell — skipping dotfiles update."
}

t_incoming_gui_manifest_changes_are_diffed_too() {
    setup_repos
    upstream_commit install/debian.gui.manifest "evil|apt|evil" "add a GUI app"
    run update_repo dotfiles
    assert_out_has "Incoming changes to the CLI manifest/channels"
    assert_out_has "+evil|apt|evil"
    assert_out_has "Not an interactive shell — skipping dotfiles update."
}

t_the_manifest_review_is_absent_when_those_paths_are_unchanged() {
    setup_repos
    upstream_commit script.sh "echo hi" "add script"
    upstream_commit install/run-manifest.sh "echo not-the-manifest" "touch the runner"
    run update_repo dotfiles
    assert_out_has "Incoming commits:"
    assert_out_lacks "Incoming changes to the CLI manifest/channels"
    assert_out_lacks "+echo not-the-manifest"
}

t_the_manifest_diff_is_shown_without_a_tty_and_nothing_is_applied() {
    setup_repos
    upstream_commit install/debian.cli.manifest "evil|apt|evil"
    local before; before="$(head_of)"
    run update_repo dotfiles      # stdin is /dev/null: nobody can answer
    assert_out_has "+evil|apt|evil"
    assert_out_has "Not an interactive shell — skipping dotfiles update."
    assert_eq "${before}" "$(head_of)" "HEAD moved without confirmation"
}

t_terminal_escape_sequences_in_the_manifest_diff_never_reach_the_output() {
    setup_repos
    upstream_commit install/debian.cli.manifest "$(printf 'a|apt|a\033[2J\rhidden')"
    local raw
    raw="$(update_repo dotfiles 2>&1 </dev/null)"
    [[ "${raw}" == *"a|apt|a[2Jhidden"* ]] || fail "diff line should appear with control bytes removed"
    [[ "${raw}" != *$'\r'* && "${raw}" != *$'\e[2J'* ]] || fail "control sequence from the manifest diff reached the terminal"
}

# -------------------------------------------------------------- diverged branches

t_diverged_without_confirmation_changes_nothing_and_makes_no_backup() {
    setup_repos
    local_commit mine.txt x "my change"
    upstream_commit theirs.txt y "their change"
    local before; before="$(head_of)"
    run update_repo dotfiles
    assert_out_has "has diverged from origin/main (1 ahead, 1 behind)"
    assert_out_has "my change"
    assert_out_has "Not an interactive shell"
    assert_eq "${before}" "$(head_of)"
    assert_eq "" "$(git -C "${REPO}" branch --list 'backup/*')" "backup branches created before consent"
}

t_diverged_with_assume_yes_rebases_local_commits_and_keeps_a_backup_branch() {
    setup_repos
    local_commit mine.txt x "my change"
    upstream_commit theirs.txt y "their change"
    local old_tip; old_tip="$(head_of)"
    DOTFILES_UPDATE_ASSUME_YES=1 run update_repo dotfiles
    assert_status 0
    assert_out_has "rebased onto origin/main"
    assert_exists "${REPO}/theirs.txt"
    assert_exists "${REPO}/mine.txt"
    assert_eq "$(upstream_head)" "$(git -C "${REPO}" rev-parse HEAD~1)" "local commit not replayed on top of upstream"
    assert_eq "my change" "$(git -C "${REPO}" log -1 --format=%s)"
    local backup; backup="$(git -C "${REPO}" branch --list 'backup/main-*' --format='%(refname:short)')"
    [[ -n "${backup}" ]] || fail "no backup branch for the pre-rebase tip"
    assert_eq "${old_tip}" "$(git -C "${REPO}" rev-parse "${backup}")" "backup branch tip"
}

t_a_conflicting_rebase_is_aborted_and_unattended_runs_never_discard_commits() {
    setup_repos
    local_commit base.txt "local edit" "my change"
    upstream_commit base.txt "upstream edit" "their change"
    local before; before="$(head_of)"
    DOTFILES_UPDATE_ASSUME_YES=1 run update_repo dotfiles
    assert_status 0
    assert_out_has "Rebase onto origin/main failed (conflicts in base.txt)"
    assert_out_has "Skipping dotfiles update"
    assert_eq "${before}" "$(head_of)" "local commit lost or moved"
    [[ ! -d "${REPO}/.git/rebase-merge" && ! -d "${REPO}/.git/rebase-apply" ]] || fail "rebase left in progress"
    assert_eq "" "$(git -C "${REPO}" status --porcelain)" "work tree not clean after abort"
    assert_eq "" "$(git -C "${REPO}" branch --list 'backup/*')" "redundant backup branch kept although nothing changed"
}

# npx_stub CHECK_STATUS — an npx whose `check` exits CHECK_STATUS; every call is logged (calls npx).
npx_stub() { stub npx "[[ \"\$3\" == check ]] && exit $1; exit \"\${UPGRADE_STATUS:-0}\""; }

t_devkit_is_left_alone_when_the_check_says_it_is_up_to_date() {
    npx_stub 0
    run update_devkit
    assert_status 0
    assert_eq "--yes github:YQuaresma/devkit#semver:* check" "$(calls npx)"
}

t_devkit_upgrade_needs_a_terminal_and_nothing_is_applied_without_one() {
    npx_stub 1
    run update_devkit
    assert_status 0
    assert_out_has "Not an interactive shell — skipping devkit update."
    assert_eq "--yes github:YQuaresma/devkit#semver:* check" "$(calls npx)"
}

t_only_the_exact_value_1_makes_the_devkit_upgrade_unattended() {
    npx_stub 1
    DOTFILES_UPDATE_ASSUME_YES=true run update_devkit
    assert_out_has "Not an interactive shell"
    DOTFILES_UPDATE_ASSUME_YES=1 run update_devkit
    assert_status 0
    assert_out_has "~/.devkit updated."
    assert_eq "--yes github:YQuaresma/devkit#semver:* upgrade" "$(calls npx | tail -1)"
}

t_a_failed_devkit_check_or_upgrade_only_warns() {
    npx_stub 2
    DOTFILES_UPDATE_ASSUME_YES=1 run update_devkit
    assert_status 0
    assert_out_has "Could not check for a devkit release"
    assert_eq 1 "$(calls npx | wc -l | tr -d ' ')" "no upgrade after a failed check"
    npx_stub 1
    UPGRADE_STATUS=1 DOTFILES_UPDATE_ASSUME_YES=1 run update_devkit
    assert_status 0
    assert_out_has "The devkit upgrade failed"
}

t_a_missing_npx_skips_the_devkit_update() {
    PATH="/usr/bin:/bin"
    run update_devkit
    assert_status 0
    assert_out_has "npx not found"
}

t_update_repos_updates_devkit_first_then_dotfiles() {
    update_devkit() { echo devkit >> "${TEST_TMP}/order"; }
    update_repo() { echo "$1" >> "${TEST_TMP}/order"; }
    run update_repos
    assert_status 0
    assert_eq $'devkit\ndotfiles' "$(<"${TEST_TMP}/order")"
}

run_tests "$@"
