#!/usr/bin/env bash
# Tests for install/channels/login-shell.sh, the row that changes this machine's login shell instead of installing a
# package. The channel runs in a child bash (a "driver") with the run-manifest.sh helpers copied in, as cli_dispatch
# would source it. sudo and uname are stubs; macOS is simulated with the uname stub (detect_os trusts it).
# Run: bash tests/test-manifest-local-channels.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# driver CHANNEL — write $DRIVER: it sources the channel the way cli_dispatch does and runs "$@".
driver() {
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_main
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_opt
    load_function "${REPO_ROOT}/install/run-manifest.sh" cli_run
    TREE="${TEST_TMP}/tree"
    mkdir -p "${TREE}/install" "${TREE}/bin"
    DRIVER="${TEST_TMP}/driver.sh"
    {
        echo 'set -uo pipefail'
        echo "source '${BIN_DIR}/functions.sh'"
        echo "SCRIPT_DIR='${TREE}/install'"
        declare -f spec_main spec_opt cli_run
        echo 'MANAGE_DRY_RUN="${MANAGE_DRY_RUN:-0}"'
        echo "source '${REPO_ROOT}/install/channels/$1.sh'"
        echo '"$@"'
    } >"${DRIVER}"
}

t_login_shell_is_installed_only_when_SHELL_is_the_shell() {
    driver login-shell
    stub zsh 'exit 0'
    SHELL=/bin/bash run bash "${DRIVER}" channel_installed default-shell zsh
    assert_status 1
    SHELL="${STUB_DIR}/zsh" run bash "${DRIVER}" channel_installed default-shell zsh
    assert_status 0
}

t_login_shell_fails_when_the_shell_is_not_on_path() {
    driver login-shell
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    run bash "${DRIVER}" channel_install default-shell no-such-shell-xyz
    assert_status 1
    assert_out_has "not found on PATH"
    assert_not_called sudo
}

t_login_shell_install_on_macos_registers_the_shell_and_runs_chsh() {
    driver login-shell
    stub uname 'echo Darwin'
    stub sudo 'cat >/dev/null; exit 0'
    stub zsh 'exit 0'
    USER=tester run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 0
    calls sudo | grep -qx "chsh -s ${STUB_DIR}/zsh tester" || fail "no chsh: $(calls sudo)"
}

t_login_shell_dry_run_changes_nothing_and_uninstall_is_skipped() {
    driver login-shell
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    stub zsh 'exit 0'
    MANAGE_DRY_RUN=1 USER=tester run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 0
    assert_not_called sudo
    run bash "${DRIVER}" channel_uninstall default-shell zsh
    assert_status 10
}

run_tests "$@"
