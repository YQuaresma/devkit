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

# shell_dir — a directory only the owner can write, listed as the channel's one trusted directory.
shell_dir() {
    TRUSTED="${TEST_TMP}/trusted"
    mkdir -p "${TRUSTED}"
    chmod 755 "${TRUSTED}"
    export CLI_LOGIN_SHELL_DIRS="${TRUSTED}"
    printf '#!/bin/sh\nexit 0\n' > "${TRUSTED}/zsh"
    chmod 755 "${TRUSTED}/zsh"
}

t_login_shell_is_installed_only_when_SHELL_is_the_shell() {
    driver login-shell
    shell_dir
    SHELL=/bin/bash run bash "${DRIVER}" channel_installed default-shell zsh
    assert_status 1
    SHELL="${TRUSTED}/zsh" run bash "${DRIVER}" channel_installed default-shell zsh
    assert_status 0
}

t_login_shell_fails_when_the_shell_is_not_in_a_trusted_directory() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    run bash "${DRIVER}" channel_install default-shell no-such-shell-xyz
    assert_status 1
    assert_out_has "not found in /bin, /usr/bin or the Homebrew prefix"
    assert_not_called sudo
}

t_login_shell_ignores_a_shell_that_is_only_on_path() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    stub fish 'exit 0'
    run bash "${DRIVER}" channel_install default-shell fish
    assert_status 1
    assert_out_has "not found"
    assert_not_called sudo
}

t_login_shell_refuses_a_shell_in_a_writable_directory_or_a_writable_file() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    chmod 775 "${TRUSTED}"
    USER=tester run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 1
    assert_out_has "group- or world-writable"
    chmod 755 "${TRUSTED}"; chmod 757 "${TRUSTED}/zsh"
    USER=tester run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 1
    assert_out_has "group- or world-writable"
    chmod 755 "${TRUSTED}/zsh"; chmod 777 "${TRUSTED}"
    SHELL="${TRUSTED}/zsh" run bash "${DRIVER}" channel_installed default-shell zsh
    assert_status 1 "an unsafe shell never counts as installed"
    assert_not_called sudo
}

t_login_shell_refuses_a_symlink_that_leads_into_a_writable_directory() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    mkdir -p "${TEST_TMP}/evil"; chmod 777 "${TEST_TMP}/evil"
    printf '#!/bin/sh\n' > "${TEST_TMP}/evil/zsh"; chmod 755 "${TEST_TMP}/evil/zsh"
    ln -sf "${TEST_TMP}/evil/zsh" "${TRUSTED}/zsh"
    USER=tester run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 1
    assert_not_called sudo
}

t_login_shell_install_on_macos_registers_the_shell_and_runs_chsh_for_id_un_not_USER() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'cat >/dev/null; exit 0'
    stub id 'echo realuser'
    USER=victim run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 0
    calls sudo | grep -qx "chsh -s ${TRUSTED}/zsh realuser" || fail "no chsh for id -un: $(calls sudo)"
    calls sudo | grep -q victim && fail "the inherited USER reached sudo"
    return 0
}

t_login_shell_refuses_an_id_un_that_is_not_a_valid_user_name() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    stub id 'echo "bad user;x"'
    run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 1
    assert_out_has "Invalid user name"
    assert_not_called sudo
}

t_login_shell_dry_run_changes_nothing_and_uninstall_is_skipped() {
    driver login-shell
    shell_dir
    stub uname 'echo Darwin'
    stub sudo 'exit 0'
    MANAGE_DRY_RUN=1 run bash "${DRIVER}" channel_install default-shell zsh
    assert_status 0
    assert_not_called sudo
    run bash "${DRIVER}" channel_uninstall default-shell zsh
    assert_status 10
}

run_tests "$@"
