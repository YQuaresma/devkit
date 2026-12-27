#!/usr/bin/env bash
# Tests for install/initialise.sh, the standalone bootstrap that runs before the repo exists.
# It decides the OS from $OSTYPE and /etc/debian_version (not detect_os), neither of which can
# be stubbed, so these tests run only on a macOS host; brew, gh, curl, the Homebrew installer
# and xcode-select are stubs and the script runs as a copy in the sandbox (it deletes itself when
# done). The gh stub's "clone" seeds a fake run-manifest.sh (records that it ran) next to the real
# functions.sh, which the end-of-run prompt sources for confirm.
# Run: bash tests/test-initialise.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
SRC="${REPO_ROOT}/install/initialise.sh"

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
    # shellcheck disable=SC2034  # read by assert_out_has
    OUT="$(python3 "${TEST_TMP}/ptyrun.py" "${text}" "$@" 2>&1 | tr -d '\r' | strip_ansi; exit "${PIPESTATUS[0]}")"
    # shellcheck disable=SC2034  # read by assert_status
    STATUS=$?
}

# setup — copy of the script at ~/initialise.sh, a PATH of stubs + system dirs, and a happy-path
# toolchain (Homebrew's bin directories redirected into the sandbox): Command Line Tools present, brew reports nothing installed unless
# $TEST_TMP/brew-has-<formula> exists, gh installed and already authenticated; and a stubbed npx leaves a fake ~/.devkit with install/run-manifest.sh and the real functions.sh.
setup() {
    [[ "${OSTYPE}" == darwin* ]] || skip "initialise.sh branches on \$OSTYPE; macOS host required"
    [[ -f /etc/debian_version ]] && skip "host has /etc/debian_version"
    PATH="${STUB_DIR}:/usr/bin:/bin:/usr/sbin:/sbin"
    # The script prepends Homebrew's real bin directory to PATH, which would put the host's brew
    # ahead of the stubs; point both candidates at sandbox directories instead.
    sed -e "s#/opt/homebrew/bin#${TEST_TMP}/homebrew/bin#g" -e "s#/usr/local/bin#${TEST_TMP}/usr-local/bin#g" \
        "${SRC}" > "${HOME}/initialise.sh"
    SCRIPT="${HOME}/initialise.sh"
    stub xcode-select 'exit 0'
    stub brew '
if [[ "$1" == list ]]; then
    [[ -f "$TEST_TMP/brew-has-$4" ]] && echo "$4 1.0"
fi
exit 0'
    stub gh '
case "$1 $2" in
    "--version"*) echo "gh version 9.9.9" ;;
    "auth status") exit "${GH_AUTH_STATUS:-0}" ;;
    "auth login") cat >> "$TEST_TMP/gh-login-stdin" ;;
esac
exit 0'
    # node is present and new enough; npx stands in for the devkit installer: it records its arguments and the
    # git credential helper it was given, and leaves what the real one leaves (~/.devkit/{bin,install}).
    stub node 'echo "${NODE_MAJOR:-20}"'
    stub npx '
[[ -f "$TEST_TMP/npx-noop" ]] && exit 0
echo "$GIT_CONFIG_VALUE_0" > "$TEST_TMP/npx-helper"
mkdir -p "$HOME/.devkit/install" "$HOME/.devkit/bin"
cp "'"${REPO_ROOT}"'/bin/functions.sh" "$HOME/.devkit/bin/functions.sh"
printf "%s\n" "#!/usr/bin/env bash" "echo ran >> \"\$TEST_TMP/setup-ran\"" "exit \"\${SETUP_STATUS:-0}\"" > "$HOME/.devkit/install/run-manifest.sh"
exit "${NPX_STATUS:-0}"'
    unset GH_TOKEN_FILE
}

t_a_fresh_machine_installs_the_devkit_through_npx_and_deletes_itself() {
    setup
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Bootstrap complete."
    assert_out_has "bash ~/.devkit/install/run-manifest.sh --install"
    assert_eq "--yes github:YQuaresma/devkit#semver:* install" "$(calls npx)"
    assert_file_is "${TEST_TMP}/npx-helper" '!gh auth git-credential'
    ! calls gh | grep -q '^repo clone' || fail "no repo is cloned with gh"
    assert_missing "${HOME}/.dotfiles"
    assert_missing "${SCRIPT}"
}

t_an_installed_devkit_is_not_installed_again() {
    setup
    mkdir -p "${HOME}/.devkit/install"
    : > "${HOME}/.devkit/install/run-manifest.sh"
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "~/.devkit already installed — skipping."
    assert_eq "" "$(calls npx)" "npx must not run"
}

t_an_old_node_stops_before_the_devkit_install() {
    setup
    NODE_MAJOR=16 run bash "${SCRIPT}"
    assert_status 1
    assert_out_has "needs Node 18 or later"
    assert_eq "" "$(calls npx)" "npx must not run"
    [[ -f "${SCRIPT}" ]] || fail "the script must stay so the run can be repeated"
}

t_a_failing_devkit_install_stops_the_run_and_keeps_the_script_for_a_retry() {
    setup
    NPX_STATUS=1 run bash "${SCRIPT}"
    assert_status 1
    assert_out_lacks "Bootstrap complete."
    [[ -f "${SCRIPT}" ]] || fail "the script must stay so the run can be repeated"
}

# -------------------------------------------------------------- GitHub authentication

t_an_unauthenticated_gh_prompts_interactively_without_a_token_file() {
    setup
    export GH_AUTH_STATUS=1
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Authenticating with GitHub..."
    calls gh | grep -qx 'auth login' || fail "interactive gh auth login not run: $(calls gh)"
}

t_a_private_token_file_is_fed_to_gh_on_stdin_never_the_command_line() {
    setup
    export GH_AUTH_STATUS=1
    (umask 077; printf 'ghp_FAKETOKEN\n' > "${TEST_TMP}/tok")
    GH_TOKEN_FILE="${TEST_TMP}/tok" run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Reminder: delete the token file now"
    calls gh | grep -qx 'auth login --with-token' || fail "gh auth login --with-token not run: $(calls gh)"
    ! calls gh | grep -q 'ghp_' || fail "token leaked onto a command line"
    assert_file_is "${TEST_TMP}/gh-login-stdin" "ghp_FAKETOKEN"
}

t_a_token_file_readable_by_group_or_others_is_refused() {
    setup
    export GH_AUTH_STATUS=1
    printf 'ghp_FAKETOKEN\n' > "${TEST_TMP}/tok"; chmod 640 "${TEST_TMP}/tok"
    GH_TOKEN_FILE="${TEST_TMP}/tok" run bash "${SCRIPT}"
    [[ "${STATUS}" -ne 0 ]] || fail "a 640 token file must be refused"
    assert_out_has "accessible by group/others (mode 640)"
    ! calls gh | grep -q 'auth login' || fail "gh auth login must not run with an unsafe token file"
    assert_exists "${SCRIPT}"   # failed runs keep the script for a retry
}

t_an_unreadable_or_missing_token_file_is_an_error() {
    setup
    export GH_AUTH_STATUS=1
    GH_TOKEN_FILE="${TEST_TMP}/nope" run bash "${SCRIPT}"
    [[ "${STATUS}" -ne 0 ]] || fail "a missing token file must fail"
    assert_out_has "GH_TOKEN_FILE not readable"
}

t_an_already_authenticated_gh_skips_login() {
    setup
    run bash "${SCRIPT}"
    assert_out_has "gh already authenticated."
    ! calls gh | grep -q 'auth login' || fail "login must be skipped"
}

# -------------------------------------------------------------- Homebrew bootstrap

t_a_missing_homebrew_is_installed_from_a_pinned_https_download_run_from_a_file() {
    setup
    rm "${STUB_DIR}/brew"
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; echo "echo brew-installer-ran >> \"$TEST_TMP/brew-ran\"" > "$out"'
    run bash "${SCRIPT}"
    # The stubbed installer installs nothing, so the script must notice brew is still missing.
    [[ "${STATUS}" -ne 0 ]] || fail "setup must fail when Homebrew is still missing after its installer"
    assert_out_has "third-party code fetched at HEAD"
    local c; c="$(calls curl)"
    [[ "${c}" == *"--proto =https --proto-redir =https --tlsv1.2"* && "${c}" == *"https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"* ]] || fail "unexpected download: ${c}"
    assert_file_is "${TEST_TMP}/brew-ran" brew-installer-ran
    assert_out_lacks "Bootstrap complete."
}

t_a_fresh_homebrew_install_is_found_on_path_and_used_for_git_and_gnupg() {
    setup
    rm "${STUB_DIR}/brew"
    cat > "${TEST_TMP}/fake-installer.sh" <<'EOF'
mkdir -p "$TEST_TMP/homebrew/bin"
printf '#!/bin/sh\necho "$*" >> "$TEST_TMP/calls-brew"\n' > "$TEST_TMP/homebrew/bin/brew"
chmod +x "$TEST_TMP/homebrew/bin/brew"
EOF
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; cp "$TEST_TMP/fake-installer.sh" "$out"'
    run bash "${SCRIPT}"
    assert_status 0
    calls brew | grep -qx 'install git' || fail "brew install git not run: $(calls brew)"
    calls brew | grep -qx 'install gnupg' || fail "brew install gnupg not run: $(calls brew)"
}

t_a_failed_homebrew_download_never_runs_anything() {
    setup
    rm "${STUB_DIR}/brew"
    stub curl 'exit 22'
    run bash "${SCRIPT}"
    [[ "${STATUS}" -ne 0 ]] || fail "a failed download must fail"
    assert_missing "${TEST_TMP}/brew-ran"
}

t_a_failed_homebrew_install_without_command_line_tools_stops_with_instructions() {
    setup
    rm "${STUB_DIR}/brew"
    stub xcode-select 'exit 2'
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; echo "exit 1" > "$out"'
    run bash "${SCRIPT}"
    [[ "${STATUS}" -ne 0 ]] || fail "must stop when Homebrew's installer fails"
    assert_out_has "Command Line Tools are not installed"
    assert_out_has "Finish the Command Line Tools install on the machine"
    assert_out_has "ssh -t"
    assert_out_lacks "Bootstrap complete."
    assert_exists "${SCRIPT}"   # failed runs keep the script for a retry
}

t_homebrew_present_but_no_command_line_tools_stops_before_installing_anything() {
    setup
    stub xcode-select 'exit 2'
    run bash "${SCRIPT}"
    [[ "${STATUS}" -ne 0 ]] || fail "must stop without the Command Line Tools"
    assert_out_has "Finish the Command Line Tools install on the machine"
    assert_not_called brew
    assert_not_called gh
    assert_exists "${SCRIPT}"
}

# -------------------------------------------------------------- macOS base tools

t_git_gnupg_and_node_come_from_homebrew_in_order_with_no_xcode_select_install() {
    setup
    run bash "${SCRIPT}"
    assert_status 0
    assert_eq $'list --formula --versions git\ninstall git\nlist --formula --versions gnupg\ninstall gnupg\nlist --formula --versions node\ninstall node' "$(calls brew)"
    ! calls xcode-select | grep -q -- '--install' || fail "xcode-select --install must not run"
    assert_out_lacks "re-run this script"
}

t_formulae_already_installed_by_homebrew_are_not_reinstalled() {
    setup
    : > "${TEST_TMP}/brew-has-git"; : > "${TEST_TMP}/brew-has-gnupg"; : > "${TEST_TMP}/brew-has-node"
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "git already installed (Homebrew)."
    assert_out_has "gnupg already installed (Homebrew)."
    ! calls brew | grep -q '^install' || fail "nothing should be installed: $(calls brew)"
}

# -------------------------------------------------------------- hand-off to run-manifest.sh

t_answering_yes_runs_setup_after_the_script_has_deleted_itself() {
    setup
    run_tty $'y\n' bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Bootstrap complete."
    assert_file_is "${TEST_TMP}/setup-ran" ran
    assert_missing "${SCRIPT}"
}

t_a_failing_setup_propagates_its_status_and_the_script_is_still_deleted() {
    setup
    SETUP_STATUS=3 run_tty $'y\n' bash "${SCRIPT}"
    assert_status 3
    assert_file_is "${TEST_TMP}/setup-ran" ran
    assert_missing "${SCRIPT}"
}

t_answering_no_skips_setup_and_prints_the_command() {
    setup
    run_tty $'n\n' bash "${SCRIPT}"
    assert_status 0
    assert_missing "${TEST_TMP}/setup-ran"
    assert_out_has "bash ~/.devkit/install/run-manifest.sh --install"
    assert_missing "${SCRIPT}"
}

t_pressing_enter_at_the_prompt_declines_setup() {
    setup
    run_tty $'\n' bash "${SCRIPT}"
    assert_status 0
    assert_missing "${TEST_TMP}/setup-ran"
    assert_out_has "Skipped."
}

t_without_a_tty_setup_is_skipped_with_a_hint_and_never_prompts() {
    setup
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Not an interactive shell — skipping the install."
    assert_out_has "bash ~/.devkit/install/run-manifest.sh --install"
    assert_out_lacks "[y/N]"
    assert_missing "${TEST_TMP}/setup-ran"
    assert_missing "${SCRIPT}"
}

t_without_a_devkit_to_hand_off_to_setup_is_not_offered() {
    setup
    : > "${TEST_TMP}/npx-noop"
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "~/.devkit doesn't contain install/run-manifest.sh"
    assert_out_lacks "[y/N]"
}

# -------------------------------------------------------------- the self-delete

t_a_copy_inside_a_git_work_tree_is_not_deleted() {
    setup
    mkdir -p "${HOME}/clone/install"
    git init -q "${HOME}/clone"
    cp "${SCRIPT}" "${HOME}/clone/install/initialise.sh"
    run bash "${HOME}/clone/install/initialise.sh"
    assert_status 0
    assert_exists "${HOME}/clone/install/initialise.sh"
}

t_a_copy_reached_through_the_devkit_links_is_not_deleted() {
    setup
    mkdir -p "${HOME}/checkout/install" "${HOME}/.devkit"      # not a git repo: only the ~/.devkit path rule applies
    : > "${HOME}/checkout/install/run-manifest.sh"
    cp "${SCRIPT}" "${HOME}/checkout/install/initialise.sh"
    ln -s "${HOME}/checkout/install" "${HOME}/.devkit/install"
    run bash "${HOME}/.devkit/install/initialise.sh"
    assert_status 0
    assert_exists "${HOME}/checkout/install/initialise.sh"
}

t_a_piped_run_never_deletes_a_file_named_after_the_shell() {
    setup
    mkdir -p "${HOME}/cwd"
    echo mine > "${HOME}/cwd/bash"
    run bash -c "cd '${HOME}/cwd' && cat '${SCRIPT}' | bash"
    assert_status 0
    assert_file_is "${HOME}/cwd/bash" mine
}

t_only_a_standalone_download_named_initialise_sh_is_deleted() {
    setup
    mkdir -p "${HOME}/dl"
    cp "${SCRIPT}" "${HOME}/dl/renamed.sh"
    run bash "${HOME}/dl/renamed.sh"
    assert_status 0
    assert_exists "${HOME}/dl/renamed.sh"
    cp "${SCRIPT}" "${HOME}/dl/initialise.sh"
    run bash "${HOME}/dl/initialise.sh"
    assert_status 0
    assert_missing "${HOME}/dl/initialise.sh"
}

run_tests "$@"
