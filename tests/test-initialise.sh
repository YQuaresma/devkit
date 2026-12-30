#!/usr/bin/env bash
# Tests for install/initialise.sh, the standalone bootstrap that runs before the repo exists.
# It decides the OS from $OSTYPE and /etc/debian_version (not detect_os), neither of which can
# be stubbed, so these tests run only on a macOS host; brew, gh, curl, the Homebrew installer
# and xcode-select are stubs and the script runs as a copy in the sandbox (it deletes itself when
# done). The script installs the prerequisites and prints the next steps; it never runs npx.
# Run: bash tests/test-initialise.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
SRC="${REPO_ROOT}/install/initialise.sh"

# setup — copy of the script at ~/initialise.sh, a PATH of stubs + system dirs, and a happy-path
# toolchain (Homebrew's bin directories redirected into the sandbox): Command Line Tools present, brew reports nothing installed unless
# $TEST_TMP/brew-has-<formula> exists, gh installed and already authenticated; and a stubbed npx records that it was called (it must not be).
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
    # node is present and new enough; npx is only there to catch a call: the script must not run it.
    stub node 'echo "${NODE_MAJOR:-20}"'
    stub npx 'exit 0'
    # asdf: the nodejs plugin and a Node are present only when the test says so; the plugin checkout's HEAD (git) is the
    # pinned commit unless ASDF_HEAD says otherwise; ASDF_VERSION picks which `asdf set` form the script uses.
    stub asdf '
case "$1" in
    --version) echo "${ASDF_VERSION:-v0.20.3}"; exit 0 ;;
esac
case "$1 $2" in
    "plugin list") [[ -f "$TEST_TMP/asdf-has-plugin" ]] && echo nodejs ;;
    "list nodejs") [[ -f "$TEST_TMP/asdf-has-node" ]] && echo "  *22.1.0" ;;
esac
exit 0'
    stub git 'case "$*" in *"rev-parse HEAD") echo "${ASDF_HEAD:-779c8dc84b3bdab38c2c80622d315c2c3267f74b}" ;; *) exec /usr/bin/git "$@" ;; esac'
    unset GH_TOKEN_FILE
}

t_a_fresh_machine_prints_the_next_steps_never_runs_npx_and_deletes_itself() {
    setup
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Bootstrap complete."
    assert_out_has "npx 'github:YQuaresma/devkit#semver:*'"
    assert_out_has "bash ~/.devkit/install/run-manifest.sh --cli --install"
    assert_out_lacks "[y/N]"
    assert_eq "" "$(calls npx)" "npx must not run"
    ! calls gh | grep -q '^repo clone' || fail "no repo is cloned with gh"
    assert_missing "${HOME}/.devkit"
    assert_missing "${SCRIPT}"
}

t_an_old_node_stops_the_run_and_keeps_the_script_for_a_retry() {
    setup
    NODE_MAJOR=16 run bash "${SCRIPT}"
    assert_status 1
    assert_out_has "needs Node 18 or later"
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

t_git_gnupg_and_asdf_come_from_homebrew_in_order_with_no_node_formula_and_no_xcode_select_install() {
    setup
    run bash "${SCRIPT}"
    assert_status 0
    assert_eq $'list --formula --versions git\ninstall git\nlist --formula --versions gnupg\ninstall gnupg\nlist --formula --versions asdf\ninstall asdf' "$(calls brew)"
    ! calls xcode-select | grep -q -- '--install' || fail "xcode-select --install must not run"
    assert_out_lacks "re-run this script"
}

t_formulae_already_installed_by_homebrew_are_not_reinstalled() {
    setup
    : > "${TEST_TMP}/brew-has-git"; : > "${TEST_TMP}/brew-has-gnupg"; : > "${TEST_TMP}/brew-has-asdf"
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "git already installed (Homebrew)."
    assert_out_has "gnupg already installed (Homebrew)."
    assert_out_has "asdf already installed (Homebrew)."
    ! calls brew | grep -q '^install' || fail "nothing should be installed: $(calls brew)"
}

# -------------------------------------------------------------- Node through asdf

t_node_is_installed_through_asdf_with_the_pinned_plugin_and_made_global() {
    setup
    run bash "${SCRIPT}"
    assert_status 0
    assert_eq $'plugin add nodejs https://github.com/asdf-vm/asdf-nodejs.git\nplugin update nodejs 779c8dc84b3bdab38c2c80622d315c2c3267f74b\ninstall nodejs latest\nset -u nodejs latest' \
        "$(calls asdf | grep -E '^(plugin add|plugin update|install|set|global)')"
    ! calls brew | grep -q 'node$' || fail "no Homebrew node formula: $(calls brew)"
    assert_out_has 'export PATH="$HOME/.asdf/shims:$HOME/.local/bin:$PATH"'
}

t_an_existing_asdf_node_is_left_alone() {
    setup
    : > "${TEST_TMP}/asdf-has-node"
    run bash "${SCRIPT}"
    assert_status 0
    assert_out_has "Node already installed through asdf."
    ! calls asdf | grep -qE '^(plugin add|plugin update|install|set|global)' || fail "nothing to install: $(calls asdf)"
}

t_an_existing_nodejs_plugin_is_updated_to_the_pin_not_added_again() {
    setup
    : > "${TEST_TMP}/asdf-has-plugin"
    run bash "${SCRIPT}"
    assert_status 0
    ! calls asdf | grep -q '^plugin add' || fail "the plugin is already there"
    calls asdf | grep -qx 'plugin update nodejs 779c8dc84b3bdab38c2c80622d315c2c3267f74b' || fail "the plugin must be moved to the pin"
}

t_a_plugin_that_is_not_at_the_pinned_commit_stops_the_run_before_installing_node() {
    setup
    ASDF_HEAD=$(printf '0%.0s' {1..40}) run bash "${SCRIPT}"
    assert_status 1
    assert_out_has "not the pinned 779c8dc84b3bdab38c2c80622d315c2c3267f74b"
    ! calls asdf | grep -q '^install nodejs' || fail "Node must not be installed from an unpinned plugin"
    [[ -f "${SCRIPT}" ]] || fail "the script must stay so the run can be repeated"
}

t_an_asdf_before_0_16_makes_node_global_with_asdf_global() {
    setup
    ASDF_VERSION=v0.15.0 run bash "${SCRIPT}"
    assert_status 0
    calls asdf | grep -qx 'global nodejs latest' || fail "expected asdf global: $(calls asdf)"
    ! calls asdf | grep -q '^set ' || fail "asdf set does not exist before 0.16"
}

# install_asdf_release is the Debian branch; it does not read $OSTYPE, so it runs here with its inputs stubbed.
asdf_release_fixture() {
    PATH="${STUB_DIR}:/usr/bin:/bin:/usr/sbin:/sbin"
    eval "$(grep -E '^ASDF_(TAG|SHA256_AMD64|SHA256_ARM64)=' "${SRC}")"
    load_function "${SRC}" install_asdf_release
    mkdir -p "${TEST_TMP}/pkg" && printf '#!/bin/sh\necho asdf\n' > "${TEST_TMP}/pkg/asdf"
    tar -czf "${TEST_TMP}/asdf.tgz" -C "${TEST_TMP}/pkg" asdf
    stub uname 'echo "${FAKE_ARCH:-x86_64}"'
    stub sha256sum 'shasum -a 256 "$@"'
    stub curl 'out=""; while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && out="$2"; shift; done; cp "'"${TEST_TMP}"'/asdf.tgz" "$out"'
}

t_the_debian_asdf_release_is_installed_when_its_sha256_matches_the_pin() {
    asdf_release_fixture
    # shellcheck disable=SC2034  # read by install_asdf_release
    ASDF_SHA256_AMD64="$(shasum -a 256 "${TEST_TMP}/asdf.tgz" | awk '{print $1}')"
    run install_asdf_release
    assert_status 0
    [[ -x "${HOME}/.local/bin/asdf" ]] || fail "asdf must land in ~/.local/bin"
    assert_out_has "Installing asdf ${ASDF_TAG}"
    calls curl | grep -q -- "--proto =https --proto-redir =https --tlsv1.2 -fsSL -o .*https://github.com/asdf-vm/asdf/releases/download/${ASDF_TAG}/asdf-${ASDF_TAG}-linux-amd64.tar.gz" \
        || fail "unexpected download: $(calls curl)"
}

t_the_debian_asdf_release_is_refused_when_its_sha256_differs_from_the_pin() {
    asdf_release_fixture
    run install_asdf_release
    assert_status 1
    assert_out_has "does not match the pinned sha256"
    assert_missing "${HOME}/.local/bin/asdf"
}

t_the_debian_asdf_release_follows_the_machine_architecture_and_skips_an_installed_asdf() {
    asdf_release_fixture
    FAKE_ARCH=aarch64 run install_asdf_release
    assert_out_has "does not match the pinned sha256"
    calls curl | grep -q "linux-arm64.tar.gz" || fail "arm64 machines need the arm64 asset: $(calls curl)"
    FAKE_ARCH=riscv64 run install_asdf_release
    assert_status 1
    assert_out_has "No asdf release for riscv64."
    mkdir -p "${HOME}/.local/bin" && : > "${HOME}/.local/bin/asdf" && chmod +x "${HOME}/.local/bin/asdf"
    : > "${TEST_TMP}/calls-curl"
    run install_asdf_release
    assert_status 0
    assert_out_has "asdf already installed"
    assert_not_called curl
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
