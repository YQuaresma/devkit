#!/usr/bin/env bash
# Tests for install/channels/vendor-script.sh and install/channels/git-clone.sh.
# Run: bash tests/test-manifest-vendor-clone.sh [name-substring...]
# Each channel runs in a child bash (a "driver") with the run-manifest.sh helpers copied in, as
# cli_dispatch would source it; curl, sh, sha256sum, shasum are stubs, git delegates to the real
# git except for clone and pull.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

REAL_GIT="$(command -v git)"
OMP_SPEC='https://omp.sh/install;upgrade=omp update'
OMP_URL='https://omp.sh/install'
OMZ_URL='https://github.com/ohmyzsh/ohmyzsh'
OMZ_SPEC="${OMZ_URL};dest=~/.oh-my-zsh"

# driver CHANNEL — write $DRIVER, which sources the channel the way cli_dispatch does and runs "$@".
driver() {
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_main
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_opt
    load_function "${REPO_ROOT}/install/run-manifest.sh" cli_run
    load_function "${REPO_ROOT}/install/run-manifest.sh" cli_say
    DRIVER="${TEST_TMP}/driver.sh"
    {
        echo 'set -uo pipefail'
        echo "source '${BIN_DIR}/functions.sh'"
        declare -f spec_main spec_opt cli_run cli_say
        echo 'MANAGE_DRY_RUN="${MANAGE_DRY_RUN:-0}"'
        echo "source '${REPO_ROOT}/install/channels/$1.sh'"
        echo '"$@"'
    } >"${DRIVER}"
}

# ch ARGS... — run the channel function in the driver without a tty.
ch() { run bash "${DRIVER}" "$@"; }

# vendor_stubs — stubs for the download and hash; $TMPDIR is private so leftovers are visible.
vendor_stubs() {
    export TMPDIR="${TEST_TMP}/tmp" PATH="${STUB_DIR}:/usr/bin:/bin"   # no real omp/uv on PATH
    mkdir -p "${TMPDIR}"
    stub curl 'out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done; echo "echo vendor" > "$out"'
    stub sha256sum 'echo "feedface  $1"'
    stub shasum 'echo "feedface  $3"'
    stub sh 'exit 0'
}

# run_tty TEXT CMD... — run CMD on a pseudo-terminal; TEXT is typed once the [y/N] prompt appears.
run_tty() {
    need_cmd python3
    local text="$1"
    shift
    cat >"${TEST_TMP}/ptyrun.py" <<'PY'
import os, pty, sys
text, argv = sys.argv[1], sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(argv[0], argv)
out, sent = b"", False
while True:
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    out += data
    if not sent and b"[y/N]" in out:
        os.write(fd, text.encode())
        sent = True
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(out)
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
PY
    OUT="$(python3 "${TEST_TMP}/ptyrun.py" "${text}" "$@" 2>&1 | tr -d '\r' | strip_ansi; exit "${PIPESTATUS[0]}")"
    # shellcheck disable=SC2034  # read by assert_status
    STATUS=$?
}

assert_tmp_empty() { [[ -z "$(ls -A "${TMPDIR}")" ]] || fail "temp file left behind: $(ls "${TMPDIR}")"; }

# ---------------------------------------------------------------------------
# vendor-script
# ---------------------------------------------------------------------------

t_vendor_without_a_tty_and_without_assume_yes_refuses_and_runs_nothing() {
    driver vendor-script; vendor_stubs
    ch channel_install omp "${OMP_SPEC}"
    assert_status 1
    assert_out_has "CLI_ASSUME_YES=1"
    assert_not_called curl
    assert_not_called sh
    assert_not_called sha256sum
    assert_tmp_empty
}

t_vendor_only_the_exact_value_1_counts_as_assume_yes() {
    driver vendor-script; vendor_stubs
    local v
    for v in 0 yes true 2 "" "1 " " 1"; do
        run env CLI_ASSUME_YES="${v}" bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
        assert_status 1
        assert_out_has "CLI_ASSUME_YES=1"
    done
    assert_not_called curl
    assert_not_called sh
}

t_vendor_assume_yes_downloads_shows_url_and_sha256_and_runs_without_prompting() {
    driver vendor-script; vendor_stubs
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 0
    assert_out_has "${OMP_URL}"
    assert_out_has "feedface"
    assert_out_lacks "[y/N]"
    assert_eq "1" "$(calls curl | wc -l | tr -d ' ')" "one download"
    [[ "$(calls curl)" == "--proto =https --proto-redir =https --tlsv1.2 -fsSL ${OMP_URL} -o "* ]] \
        || fail "unexpected curl arguments: $(calls curl)"
    assert_eq "1" "$(calls sh | wc -l | tr -d ' ')" "the script runs once"
    [[ "$(calls sh)" == "${TMPDIR}/"* ]] || fail "sh must run the temp file, got: $(calls sh)"
    assert_tmp_empty
}

t_vendor_tty_confirm_yes_runs_the_script_and_no_does_not() {
    driver vendor-script; vendor_stubs
    run_tty $'y\n' bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 0
    assert_out_has "${OMP_URL}"
    assert_out_has "feedface"
    assert_eq "1" "$(calls sh | wc -l | tr -d ' ')"
    assert_tmp_empty
    : >"${TEST_TMP}/calls-sh"
    run_tty $'n\n' bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 1
    assert_not_called sh
    assert_tmp_empty
}

t_vendor_temp_file_is_removed_when_the_download_hash_or_script_fails() {
    driver vendor-script; vendor_stubs
    stub curl 'out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done; echo partial > "$out"; exit 22'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 1
    assert_not_called sh
    assert_tmp_empty
    vendor_stubs
    stub sh 'exit 3'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 1
    assert_out_has "installer failed"
    assert_tmp_empty
    vendor_stubs
    stub sha256sum 'exit 1'
    stub shasum 'exit 1'
    : >"${TEST_TMP}/calls-sh"
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 1
    assert_not_called sh
    assert_tmp_empty
}

t_vendor_dry_run_downloads_and_runs_nothing() {
    driver vendor-script; vendor_stubs
    run env CLI_ASSUME_YES=1 MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_install omp "${OMP_SPEC}"
    assert_status 0
    assert_out_has "Would run: curl"
    assert_out_has "Would run: sh"
    assert_not_called curl
    assert_not_called sh
    assert_tmp_empty
}

t_vendor_dry_run_needs_neither_a_tty_nor_assume_yes() {
    driver vendor-script; vendor_stubs
    run env -u CLI_ASSUME_YES MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_install omp "${OMP_SPEC}" </dev/null
    assert_status 0
    assert_out_has "Would run: curl"
    assert_not_called curl
}

t_vendor_rejects_a_non_https_url_or_bad_name() {
    driver vendor-script; vendor_stubs
    local spec
    for spec in 'http://omp.sh/install' 'https://omp.sh/install$(id)' 'file:///etc/passwd' ''; do
        run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${spec}"
        assert_status 1
    done
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install '../omp' "${OMP_SPEC}"
    assert_status 1
    assert_not_called curl
    assert_not_called sh
}

t_vendor_uninstall_is_skipped_with_a_message_and_runs_nothing() {
    driver vendor-script; vendor_stubs
    stub omp 'exit 0'
    ch channel_uninstall omp "${OMP_SPEC}"
    assert_status 0
    assert_out_has "uninstall step"
    assert_not_called omp
    assert_not_called sh
}

t_vendor_upgrade_runs_the_upgrade_command_split_into_words() {
    driver vendor-script; vendor_stubs
    stub omp 'exit 0'
    ch channel_upgrade omp "${OMP_SPEC}"
    assert_status 0
    assert_eq "update" "$(calls omp)"
    assert_not_called curl
    stub uv 'exit 0'
    ch channel_upgrade uv 'https://astral.sh/uv/install.sh;upgrade=uv self update'
    assert_eq "self update" "$(calls uv)"
}

t_vendor_upgrade_without_an_updater_reports_it_and_dry_run_runs_nothing() {
    driver vendor-script; vendor_stubs
    stub omp 'exit 0'
    ch channel_upgrade omp "${OMP_URL}"
    assert_status 0
    assert_out_row omp "No updater"
    assert_not_called omp
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_upgrade omp "${OMP_SPEC}"
    assert_status 0
    assert_out_has "Would run: omp update"
    assert_not_called omp
}

t_vendor_upgrade_rejects_shell_metacharacters_and_a_foreign_command() {
    driver vendor-script; vendor_stubs
    stub omp 'exit 0'
    stub rm 'exit 0'
    ch channel_upgrade omp "${OMP_URL};upgrade=omp update; rm -rf /"   # ";" only starts another option
    assert_status 0
    assert_eq "update" "$(calls omp)"
    : >"${TEST_TMP}/calls-omp"
    ch channel_upgrade omp "${OMP_URL};upgrade=omp \$(id)"
    assert_status 1
    ch channel_upgrade omp "${OMP_URL};upgrade=rm -rf x"
    assert_status 1
    assert_not_called omp
    assert_not_called rm
}

t_vendor_installed_looks_at_path_and_local_bin() {
    driver vendor-script; vendor_stubs
    ch channel_installed omp "${OMP_SPEC}"
    assert_status 1
    stub omp 'exit 0'
    ch channel_installed omp "${OMP_SPEC}"
    assert_status 0
    assert_eq "" "${OUT}"
    rm -f "${STUB_DIR}/omp"
    mkdir -p "${HOME}/.local/bin"
    printf '#!/bin/sh\nexit 0\n' >"${HOME}/.local/bin/omp"
    chmod +x "${HOME}/.local/bin/omp"
    ch channel_installed omp "${OMP_SPEC}"
    assert_status 0
}

t_vendor_check_prints_the_first_version_line_and_fails_when_missing() {
    driver vendor-script; vendor_stubs
    ch channel_check omp "${OMP_SPEC}"
    assert_status 1
    stub omp 'printf "omp 1.2.3\nextra\n"'
    ch channel_check omp "${OMP_SPEC}"
    assert_status 0
    assert_eq "omp 1.2.3 ($(readlink -f "$(command -v omp)"))" "${OUT}"
}

ZED_SPEC='https://zed.dev/install.sh;reinstall;remove=~/.local/zed.app,~/.local/bin/zed,~/.local/share/applications/dev.zed.Zed.desktop'

t_vendor_reinstall_upgrade_runs_the_installer_again_behind_the_same_confirm_gate() {
    driver vendor-script; vendor_stubs
    stub zed 'exit 0'
    ch channel_upgrade zed "${ZED_SPEC}"
    assert_status 1
    assert_out_row zed "Refusing to run the installer without a terminal"
    assert_not_called sh
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${ZED_SPEC}"
    assert_status 0
    assert_out_row zed "Running unreviewed https://zed.dev/install.sh (sha256 feedface"
    assert_out_lacks "third-party code"
    assert_out_lacks "URL:"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://zed.dev/install.sh"* ]] || fail "wrong download: $(calls curl)"
    assert_eq 1 "$(calls sh | wc -l | tr -d ' ')" "the installer ran once"
    assert_not_called zed
}

t_vendor_reinstall_with_latest_skips_the_installer_only_when_the_installed_version_is_the_latest() {
    driver vendor-script; vendor_stubs
    local spec="https://zed.dev/install.sh;reinstall;latest=https://api.example.test/latest?arch={machine};remove=~/.local/zed.app"
    stub curl 'case "$*" in *api.example.test*) echo "{\"version\":\"1.26.2\",\"url\":\"x\"}" ;; *) out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done; echo "echo vendor" > "$out" ;; esac'
    stub zed 'echo "Zed 1.26.2 abc  – /x/zed-editor"'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${spec}"
    assert_status 0
    assert_not_called sh
    assert_out_lacks "Running unreviewed"
    stub zed 'echo "Zed 1.26.20 abc"'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${spec}"
    assert_status 0
    assert_eq 1 "$(calls sh | wc -l | tr -d ' ')" "a different version reinstalls"
    stub curl 'case "$*" in *api.example.test*) exit 22 ;; *) out=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done; echo "echo vendor" > "$out" ;; esac'
    stub zed 'echo "Zed 1.26.2 abc"'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${spec}"
    assert_eq 2 "$(calls sh | wc -l | tr -d ' ')" "no answer from the url runs the installer"
}

t_vendor_remove_option_deletes_exactly_the_paths_the_installer_left() {
    driver vendor-script; vendor_stubs
    mkdir -p "${HOME}/.local/zed.app/bin" "${HOME}/.local/bin" "${HOME}/.local/share/applications" "${HOME}/.config/zed"
    ln -s ../zed.app/bin/zed "${HOME}/.local/bin/zed"
    touch "${HOME}/.local/share/applications/dev.zed.Zed.desktop" "${HOME}/.local/bin/other" "${HOME}/.config/zed/settings.json"
    ch channel_uninstall zed "${ZED_SPEC}"
    assert_status 0
    assert_missing "${HOME}/.local/zed.app"
    assert_missing "${HOME}/.local/bin/zed"
    assert_missing "${HOME}/.local/share/applications/dev.zed.Zed.desktop"
    assert_exists "${HOME}/.local/bin/other"
    assert_exists "${HOME}/.config/zed/settings.json"
    assert_not_called sh
}

t_vendor_remove_option_reports_a_copy_that_came_from_elsewhere_as_skipped_and_dry_run_keeps_files() {
    driver vendor-script; vendor_stubs
    stub zed 'exit 0'                      # on PATH, but not from zed.dev's installer
    ch channel_uninstall zed "${ZED_SPEC}"
    assert_status 10
    assert_out_row zed "Not installed"
    mkdir -p "${HOME}/.local/zed.app"
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_uninstall zed "${ZED_SPEC}"
    assert_status 0
    assert_out_has "Would run: rm -rf ${HOME}/.local/zed.app"
    assert_exists "${HOME}/.local/zed.app"
}

t_vendor_remove_option_rejects_paths_outside_home_and_traversal() {
    driver vendor-script; vendor_stubs
    mkdir -p "${TEST_TMP}/outside"
    local bad
    for bad in '/etc' '~/../outside' '~/a b' '~/.local/*' '~' '~/'; do
        ch channel_uninstall zed "https://zed.dev/install.sh;remove=${bad}"
        assert_status 1
    done
    assert_exists "${TEST_TMP}/outside"
}

# ---------------------------------------------------------------------------
# git-clone
# ---------------------------------------------------------------------------

# git_stub — git that really runs, except clone and pull, which are only logged.
git_stub() {
    stub git "$(printf 'for a in "$@"; do case "$a" in clone|pull) exit 0 ;; esac; done\nexec %q "$@"' "${REAL_GIT}")"
}

# make_repo DIR URL — a clean git work tree with origin URL.
make_repo() {
    mkdir -p "$1"
    "${REAL_GIT}" -C "$1" init -q
    "${REAL_GIT}" -C "$1" commit -q --allow-empty -m init
    "${REAL_GIT}" -C "$1" remote add origin "$2"
}

t_clone_installs_a_missing_dest_with_a_shallow_clone_and_expands_the_tilde() {
    driver git-clone; git_stub
    local spec="${OMZ_URL};dest=~/.oh-my-zsh-custom/plugins/x"
    ch channel_installed x "${spec}"
    assert_status 1
    ch channel_install x "${spec}"
    assert_status 0
    assert_eq "clone --depth 1 -- ${OMZ_URL} ${HOME}/.oh-my-zsh-custom/plugins/x" "$(calls git)"
    assert_exists "${HOME}/.oh-my-zsh-custom/plugins"
}

t_clone_skips_a_symlink_and_reports_it_installed() {
    driver git-clone; git_stub
    mkdir -p "${TEST_TMP}/store"
    ln -s "${TEST_TMP}/store" "${HOME}/.oh-my-zsh"
    ch channel_installed omz "${OMZ_SPEC}"
    assert_status 0
    ch channel_install omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "leaving it alone"
    ch channel_upgrade omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "not touching it"
    ch channel_uninstall omz "${OMZ_SPEC}"
    assert_status 1
    assert_out_has "Refusing"
    assert_symlink "${HOME}/.oh-my-zsh" "${TEST_TMP}/store"
    assert_eq "" "$(calls git | grep -E 'clone|pull' || true)"
}

t_clone_skips_a_directory_that_is_not_a_git_work_tree() {
    driver git-clone; git_stub
    mkdir -p "${HOME}/.oh-my-zsh"
    echo keep >"${HOME}/.oh-my-zsh/file"
    ch channel_installed omz "${OMZ_SPEC}"
    assert_status 0
    ch channel_install omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "not a git clone"
    ch channel_upgrade omz "${OMZ_SPEC}"
    assert_status 0
    ch channel_uninstall omz "${OMZ_SPEC}"
    assert_status 1
    assert_file_is "${HOME}/.oh-my-zsh/file" "keep"
    assert_eq "" "$(calls git | grep -E 'clone|pull' || true)"
}

t_clone_a_subdirectory_of_another_repo_is_not_a_work_tree() {
    driver git-clone; git_stub
    make_repo "${HOME}/outer" "${OMZ_URL}"
    mkdir -p "${HOME}/outer/inner"
    ch channel_install omz "${OMZ_URL};dest=~/outer/inner"
    assert_status 0
    assert_out_has "not a git clone"
    assert_eq "" "$(calls git | grep -E 'clone|pull' || true)"
}

t_clone_dry_run_changes_nothing() {
    driver git-clone; git_stub
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_install omz "${OMZ_URL};dest=~/deep/er/omz"
    assert_status 0
    assert_out_has "Would run: git clone"
    assert_missing "${HOME}/deep"
    assert_eq "" "$(calls git | grep -E 'clone|pull' || true)"
    make_repo "${HOME}/.oh-my-zsh" "${OMZ_URL}"
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_uninstall omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "Would run: rm"
    assert_exists "${HOME}/.oh-my-zsh/.git"
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_upgrade omz "${OMZ_SPEC}"
    assert_status 0
    assert_eq "" "$(calls git | grep -E 'clone|pull' || true)"
}

t_clone_upgrade_pulls_ff_only_in_a_clean_work_tree_and_skips_a_dirty_one() {
    driver git-clone; git_stub
    make_repo "${HOME}/.oh-my-zsh" "${OMZ_URL}"
    ch channel_upgrade omz "${OMZ_SPEC}"
    assert_status 0
    assert_eq "-C ${HOME}/.oh-my-zsh pull --ff-only --quiet" "$(calls git | grep pull)"
    : >"${TEST_TMP}/calls-git"
    echo dirty >"${HOME}/.oh-my-zsh/untracked"
    ch channel_upgrade omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "local changes"
    assert_eq "" "$(calls git | grep pull || true)"
}

t_clone_uninstall_refuses_a_dirty_tree_or_a_foreign_origin() {
    driver git-clone; git_stub
    make_repo "${HOME}/.oh-my-zsh" "${OMZ_URL}"
    echo dirty >"${HOME}/.oh-my-zsh/untracked"
    ch channel_uninstall omz "${OMZ_SPEC}"
    assert_status 1
    assert_out_has "local changes"
    assert_exists "${HOME}/.oh-my-zsh/.git"
    rm "${HOME}/.oh-my-zsh/untracked"
    "${REAL_GIT}" -C "${HOME}/.oh-my-zsh" remote set-url origin https://github.com/someone/else
    ch channel_uninstall omz "${OMZ_SPEC}"
    assert_status 1
    assert_out_has "origin"
    assert_exists "${HOME}/.oh-my-zsh/.git"
}

t_clone_uninstall_removes_a_clean_clone_with_the_expected_origin() {
    driver git-clone; git_stub
    make_repo "${HOME}/.oh-my-zsh" "${OMZ_URL}"
    ch channel_uninstall omz "${OMZ_SPEC}"
    assert_status 0
    assert_missing "${HOME}/.oh-my-zsh"
    ch channel_uninstall omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "nothing to remove"
}

t_clone_check_prints_short_hash_and_date_and_fails_when_missing() {
    driver git-clone; git_stub
    ch channel_check omz "${OMZ_SPEC}"
    assert_status 1
    make_repo "${HOME}/.oh-my-zsh" "${OMZ_URL}"
    ch channel_check omz "${OMZ_SPEC}"
    assert_status 0
    [[ "${OUT}" =~ ^[0-9a-f]{4,}\ [0-9]{4}-[0-9]{2}-[0-9]{2}\ \(${HOME}/\.oh-my-zsh\)$ ]] || fail "unexpected check output: ${OUT}"
}

t_clone_rejects_bad_specs() {
    driver git-clone; git_stub
    local spec
    for spec in "http://github.com/a/b;dest=~/x" "${OMZ_URL}" "${OMZ_URL};dest=relative" "${OMZ_URL};dest=~/../x" \
                "${OMZ_URL};dest=~/a b" "${OMZ_URL};dest=/" 'https://github.com/a/b$(id);dest=~/x'; do
        ch channel_install omz "${spec}"
        assert_status 1
    done
    assert_not_called git
}

run_tests "$@"
