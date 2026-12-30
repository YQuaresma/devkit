#!/usr/bin/env bash
# Tests for install/channels/vendor-script.sh and install/channels/git-clone.sh.
# Run: bash tests/test-manifest-vendor-clone.sh [name-substring...]
# Each channel runs in a child bash (a "driver") with the run-manifest.sh helpers copied in, as
# cli_dispatch would source it; curl, sh, sha256sum, shasum are stubs, git delegates to the real
# git except for clone and pull.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

REAL_GIT="$(command -v git)"
SHA_GOOD="$(printf 'a%.0s' {1..64})"
SHA_BAD="$(printf 'b%.0s' {1..64})"
SHA_BUNDLE="$(printf 'c%.0s' {1..64})"
export SHA_GOOD SHA_BAD SHA_BUNDLE
OMP_URL='https://omp.sh/install'
OMP_SPEC="${OMP_URL};sha256=${SHA_GOOD};upgrade=omp update"
OMZ_URL='https://github.com/ohmyzsh/ohmyzsh'
REF_FAKE="$(printf '1%.0s' {1..40})"
OMZ_SPEC="${OMZ_URL};dest=~/.oh-my-zsh;ref=${REF_FAKE}"

# driver CHANNEL — write $DRIVER, which sources the channel the way cli_dispatch does and runs "$@".
driver() {
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_main
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_opt
    load_function "${REPO_ROOT}/install/run-manifest.sh" spec_set
    load_function "${REPO_ROOT}/install/run-manifest.sh" cli_run
    load_function "${REPO_ROOT}/install/run-manifest.sh" cli_say
    DRIVER="${TEST_TMP}/driver.sh"
    {
        echo 'set -uo pipefail'
        echo "source '${BIN_DIR}/functions.sh'"
        declare -f spec_main spec_opt spec_set cli_run cli_say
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
    stub sha256sum 'echo "${SHA_GOOD}  $1"'
    stub shasum 'echo "${SHA_GOOD}  $3"'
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
    assert_out_has "pinned sha256 ${SHA_GOOD}"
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
    assert_out_has "${SHA_GOOD}"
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

t_vendor_a_script_that_is_not_the_pinned_one_is_refused_even_with_assume_yes() {
    driver vendor-script; vendor_stubs
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${OMP_URL};sha256=${SHA_BAD};upgrade=omp update"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_out_has "not the pinned one"
    assert_not_called sh
    assert_tmp_empty
    # on a terminal, answering y does not help either
    run_tty $'y\n' bash "${DRIVER}" channel_install omp "${OMP_URL};sha256=${SHA_BAD}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_not_called sh
    assert_tmp_empty
    # a reinstall row's upgrade goes through the same check
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "https://zed.dev/install.sh;sha256=${SHA_BAD};reinstall"
    assert_status 1
    assert_not_called sh
}

t_vendor_refuses_a_row_without_a_valid_sha256_pin_before_downloading() {
    driver vendor-script; vendor_stubs
    local spec
    for spec in "${OMP_URL}" "${OMP_URL};upgrade=omp update" "${OMP_URL};sha256=feedface" "${OMP_URL};sha256=${SHA_GOOD}0" "${OMP_URL};sha256=$(printf '%s' "${SHA_GOOD}" | tr a-f A-F)"; do
        run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install omp "${spec}"
        assert_status 1
        assert_out_has "sha256 of the installer script"
    done
    assert_not_called curl
    assert_not_called sh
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

ZED_BUNDLE='https://github.com/zed-industries/zed/releases/download/{tag}/zed-linux-{machine}.tar.gz'
ZED_SPEC="https://zed.dev/install.sh;sha256=${SHA_GOOD};reinstall;tag=v1.2.3;bundle=${ZED_BUNDLE};bundle-env=ZED_BUNDLE_PATH;sha256-amd64=${SHA_BUNDLE};sha256-arm64=${SHA_BUNDLE};remove=~/.local/zed.app,~/.local/bin/zed,~/.local/share/applications/dev.zed.Zed.desktop"

# zed_stubs — curl serves a script for install.sh and "bundle-data" for the tarball; the hash stubs tell them apart; sh
# records the bundle path it was handed and what the file held.
zed_stubs() {
    vendor_stubs
    stub curl 'out=""; url=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && out="$2"; case "$1" in https://*) url="$1" ;; esac; shift; done
case "$url" in *.tar.gz) echo bundle-data > "$out" ;; *) echo "echo vendor" > "$out" ;; esac'
    stub sha256sum 'if grep -q bundle-data "$1"; then echo "${SHA_BUNDLE}  $1"; else echo "${SHA_GOOD}  $1"; fi'
    stub shasum 'if grep -q bundle-data "$3"; then echo "${SHA_BUNDLE}  $3"; else echo "${SHA_GOOD}  $3"; fi'
    stub sh 'echo "${ZED_BUNDLE_PATH:-none} $(cat "${ZED_BUNDLE_PATH:-/dev/null}" 2>/dev/null)" > "$TEST_TMP/sh-env"; exit 0'
}

t_vendor_reinstall_upgrade_runs_the_installer_again_behind_the_same_confirm_gate() {
    driver vendor-script; zed_stubs
    stub zed 'exit 0'
    ch channel_upgrade zed "${ZED_SPEC}"
    assert_status 1
    assert_out_row zed "Refusing to run the installer without a terminal"
    assert_not_called sh
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${ZED_SPEC}"
    assert_status 0
    assert_out_row zed "Running https://zed.dev/install.sh (pinned sha256 ${SHA_GOOD}"
    assert_out_lacks "third-party code"
    assert_out_lacks "URL:"
    [[ "$(calls curl)" == *"--proto =https --proto-redir =https --tlsv1.2"*"https://zed.dev/install.sh"* ]] || fail "wrong download: $(calls curl)"
    assert_eq 1 "$(calls sh | wc -l | tr -d ' ')" "the installer ran once"
    assert_eq "$(printf -- '--version\n--version')" "$(calls zed)" "zed was only asked its version"
}

t_vendor_bundle_is_downloaded_verified_and_handed_to_the_installer_by_path() {
    driver vendor-script; zed_stubs
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install zed "${ZED_SPEC}"
    assert_status 0
    [[ "$(calls curl)" == *"https://github.com/zed-industries/zed/releases/download/v1.2.3/zed-linux-"*".tar.gz -o "* ]] || fail "the pinned tag's bundle was not fetched: $(calls curl)"
    [[ "$(<"${TEST_TMP}/sh-env")" == "${TMPDIR}/"*" bundle-data" ]] || fail "installer not given the bundle: $(<"${TEST_TMP}/sh-env")"
    assert_tmp_empty
}

t_vendor_a_bundle_that_is_not_the_pinned_one_is_refused_and_nothing_runs() {
    driver vendor-script; zed_stubs
    local bad="${ZED_SPEC//sha256-amd64=${SHA_BUNDLE}/sha256-amd64=${SHA_BAD}}"
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install zed "${bad//sha256-arm64=${SHA_BUNDLE}/sha256-arm64=${SHA_BAD}}"
    assert_status 1
    assert_out_has "checksum mismatch"
    assert_out_has "payload is not the pinned one"
    assert_not_called sh
    assert_tmp_empty
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_install zed "${ZED_SPEC//;tag=v1.2.3/}"
    assert_status 1
    assert_out_has "no pinned release tag"
    assert_not_called sh
}

t_vendor_reinstall_with_a_tag_skips_the_installer_only_when_the_installed_version_is_that_tag() {
    driver vendor-script; zed_stubs
    stub zed 'echo "Zed 1.2.3 abc  – /x/zed-editor"'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${ZED_SPEC}"
    assert_status 0
    assert_not_called sh
    stub zed 'echo "Zed 1.2.30 abc"'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${ZED_SPEC}"
    assert_status 0
    assert_eq 1 "$(calls sh | wc -l | tr -d ' ')" "a different version reinstalls"
    stub zed 'exit 1'
    run env CLI_ASSUME_YES=1 bash "${DRIVER}" channel_upgrade zed "${ZED_SPEC}"
    assert_eq 2 "$(calls sh | wc -l | tr -d ' ')" "no answer from the tool runs the installer"
}

t_vendor_bump_repins_the_script_and_the_bundle_of_the_latest_release() {
    driver vendor-script; zed_stubs
    stub gh 'case "$*" in *releases/latest*) echo v2.0.0 ;; *releases/tags/v2.0.0*) echo "sha256:${SHA_BAD}" ;; esac'
    stub sha256sum 'echo "${SHA_BUNDLE}  $1"'
    stub shasum 'echo "${SHA_BUNDLE}  $3"'
    ch _vendor_script_bump "${ZED_SPEC}"
    assert_status 0
    local want="https://zed.dev/install.sh;sha256=${SHA_BUNDLE};reinstall;tag=v2.0.0;bundle=${ZED_BUNDLE};bundle-env=ZED_BUNDLE_PATH;sha256-amd64=${SHA_BAD};sha256-arm64=${SHA_BAD};remove=~/.local/zed.app,~/.local/bin/zed,~/.local/share/applications/dev.zed.Zed.desktop"
    assert_eq "${want}" "${OUT}"
    [[ "$(calls gh)" == *"releases/tags/v2.0.0"*"zed-linux-x86_64.tar.gz"* && "$(calls gh)" == *"zed-linux-aarch64.tar.gz"* ]] || fail "digests not read per machine: $(calls gh)"
    assert_not_called sh
    assert_tmp_empty
    # a plain script row only gets its hash re-pinned
    ch _vendor_script_bump "${OMP_SPEC}"
    assert_status 0
    assert_eq "${OMP_URL};sha256=${SHA_BUNDLE};upgrade=omp update" "${OUT}"
    # a bundle that is not a GitHub release is refused
    ch _vendor_script_bump "${ZED_SPEC//github.com\/zed-industries\/zed/example.test\/x\/y}"
    assert_status 1
    assert_out_has "GitHub releases only"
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
        ch channel_uninstall zed "https://zed.dev/install.sh;sha256=${SHA_GOOD};remove=${bad}"
        assert_status 1
    done
    assert_exists "${TEST_TMP}/outside"
}

# `rm -rf "$HOME//"` removes the home directory: every spelling of it, or of a path inside, that is not a plain
# ~/dir/file is refused before anything is deleted.
t_vendor_remove_option_rejects_empty_dot_and_trailing_segments_and_the_home_directory() {
    driver vendor-script; vendor_stubs
    mkdir -p "${HOME}/keep/inner"
    touch "${HOME}/keep/inner/file"
    stub rm 'exit 0'
    local bad
    for bad in '~//' '~///' '~/a//b' '~//a' '~/.' '~/./' '~/a/.' '~/a/./b' '~/./a' '~/keep/' '~/keep//' '~/keep,~//' '~/keep,~/.'; do
        ch channel_uninstall zed "https://zed.dev/install.sh;sha256=${SHA_GOOD};remove=${bad}"
        assert_status 1
        assert_out_has "invalid remove= path"
    done
    assert_not_called rm
    assert_exists "${HOME}/keep/inner/file"
    ch channel_uninstall zed "https://zed.dev/install.sh;sha256=${SHA_GOOD};remove=~/keep/inner"
    assert_status 0
    assert_eq "-rf ${HOME}/keep/inner" "$(calls rm)"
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

# make_origin — a real origin for OMZ_URL (git's url.<base>.insteadOf points the https url at it): two commits on its
# default branch, REF_1 then REF_2 (HEAD), each with a file "v" holding its number. Needs no network.
make_origin() {
    local o="${TEST_TMP}/origin"
    mkdir -p "${o}"
    "${REAL_GIT}" -C "${o}" init -q
    "${REAL_GIT}" -C "${o}" config uploadpack.allowAnySHA1InWant true
    echo 1 >"${o}/v"; "${REAL_GIT}" -C "${o}" add v; "${REAL_GIT}" -C "${o}" commit -q -m one
    REF_1="$("${REAL_GIT}" -C "${o}" rev-parse HEAD)"
    echo 2 >"${o}/v"; "${REAL_GIT}" -C "${o}" commit -q -am two
    REF_2="$("${REAL_GIT}" -C "${o}" rev-parse HEAD)"
    export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://${o}.insteadOf" GIT_CONFIG_VALUE_0="${OMZ_URL}"
}

# git_real — git that really runs; every call is logged.
git_real() { stub git "$(printf 'exec %q "$@"' "${REAL_GIT}")"; }

t_clone_installs_the_pinned_commit_detached_not_the_tip_of_the_default_branch() {
    driver git-clone; git_real; make_origin
    local spec="${OMZ_URL};dest=~/.oh-my-zsh-custom/plugins/x;ref=${REF_1}"
    ch channel_installed x "${spec}"
    assert_status 1
    ch channel_install x "${spec}"
    assert_status 0
    local d="${HOME}/.oh-my-zsh-custom/plugins/x"
    assert_eq "${REF_1}" "$("${REAL_GIT}" -C "${d}" rev-parse HEAD)" "HEAD is the pinned commit"
    assert_eq "" "$("${REAL_GIT}" -C "${d}" symbolic-ref -q HEAD || true)" "detached"
    assert_file_is "${d}/v" "1"
    assert_eq "${OMZ_URL}" "$("${REAL_GIT}" -C "${d}" config --get remote.origin.url)" "origin"
    [[ "$(calls git | head -1)" == "clone --depth 1 --no-checkout -- ${OMZ_URL} ${d}" ]] || fail "unexpected clone: $(calls git | head -1)"
}

t_clone_install_removes_the_clone_when_the_pinned_commit_cannot_be_fetched() {
    driver git-clone; git_real; make_origin
    local gone; gone="$(printf '2%.0s' {1..40})"
    ch channel_install x "${OMZ_URL};dest=~/.oh-my-zsh-custom/plugins/x;ref=${gone}"
    assert_status 1
    assert_missing "${HOME}/.oh-my-zsh-custom/plugins/x"
}

t_clone_refuses_a_ref_that_is_not_a_full_commit_sha_before_touching_git() {
    driver git-clone; git_stub
    local spec
    for spec in "${OMZ_URL};dest=~/x;ref=master" "${OMZ_URL};dest=~/x;ref=${REF_FAKE:0:12}" \
                "${OMZ_URL};dest=~/x;ref=${REF_FAKE}0" "${OMZ_URL};dest=~/x;ref=--upload-pack=x"; do
        ch channel_install x "${spec}"
        assert_status 1
        assert_out_has "ref=<40-hex commit sha>"
        ch channel_upgrade x "${spec}"
        assert_status 1
    done
    assert_not_called git
    assert_missing "${HOME}/x"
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
    ch channel_install omz "${OMZ_URL};dest=~/outer/inner;ref=${REF_FAKE}"
    assert_status 0
    assert_out_has "not a git clone"
    assert_eq "" "$(calls git | grep -E 'clone|pull' || true)"
}

t_clone_dry_run_changes_nothing() {
    driver git-clone; git_stub
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_install omz "${OMZ_URL};dest=~/deep/er/omz;ref=${REF_FAKE}"
    assert_status 0
    assert_out_has "Would run: git clone"
    assert_out_has "Would run: git -C ${HOME}/deep/er/omz checkout --quiet --detach ${REF_FAKE}"
    assert_missing "${HOME}/deep"
    assert_eq "" "$(calls git | grep -E 'clone|pull|fetch' || true)"
    make_repo "${HOME}/.oh-my-zsh" "${OMZ_URL}"
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_uninstall omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "Would run: rm"
    assert_exists "${HOME}/.oh-my-zsh/.git"
    run env MANAGE_DRY_RUN=1 bash "${DRIVER}" channel_upgrade omz "${OMZ_SPEC}"
    assert_status 0
    assert_out_has "Would run: git -C ${HOME}/.oh-my-zsh fetch"
    assert_eq "" "$(calls git | grep -E 'clone|pull|fetch' || true)"
}

t_clone_upgrade_moves_a_clean_work_tree_to_the_pinned_commit_only_and_skips_a_dirty_one() {
    driver git-clone; git_real; make_origin
    local d="${HOME}/.oh-my-zsh" spec="${OMZ_URL};dest=~/.oh-my-zsh"
    ch channel_install omz "${spec};ref=${REF_1}"
    assert_status 0
    # upstream moves on (a commit 3), the pin stays: nothing changes
    echo 3 >"${TEST_TMP}/origin/v"; "${REAL_GIT}" -C "${TEST_TMP}/origin" commit -q -am three
    ch channel_upgrade omz "${spec};ref=${REF_1}"
    assert_status 0
    assert_eq "${REF_1}" "$("${REAL_GIT}" -C "${d}" rev-parse HEAD)" "the upstream tip is not followed"
    # the manifest bumps the pin: the clone follows it, exactly
    ch channel_upgrade omz "${spec};ref=${REF_2}"
    assert_status 0
    assert_eq "${REF_2}" "$("${REAL_GIT}" -C "${d}" rev-parse HEAD)" "moved to the new pin"
    assert_file_is "${d}/v" "2"
    # a dirty tree is left alone
    echo dirty >"${d}/untracked"
    ch channel_upgrade omz "${spec};ref=${REF_1}"
    assert_status 0
    assert_out_has "local changes"
    assert_eq "${REF_2}" "$("${REAL_GIT}" -C "${d}" rev-parse HEAD)" "dirty tree untouched"
}

t_clone_without_ref_installs_and_upgrades_to_the_tip_of_the_default_branch() {
    driver git-clone; git_real; make_origin
    local d="${HOME}/.oh-my-zsh" spec="${OMZ_URL};dest=~/.oh-my-zsh"
    ch channel_install omz "${spec}"
    assert_status 0
    assert_eq "${REF_2}" "$("${REAL_GIT}" -C "${d}" rev-parse HEAD)"
    echo 3 >"${TEST_TMP}/origin/v"; "${REAL_GIT}" -C "${TEST_TMP}/origin" commit -q -am three
    ch channel_upgrade omz "${spec}"
    assert_status 0
    assert_file_is "${d}/v" "3"
}

t_clone_bump_pins_the_tip_of_the_default_branch() {
    driver git-clone; git_real; make_origin
    ch _git_clone_bump "${OMZ_URL};dest=~/.oh-my-zsh;ref=${REF_1}"
    assert_status 0
    assert_eq "${OMZ_URL};dest=~/.oh-my-zsh;ref=${REF_2}" "${OUT}"
    ch _git_clone_bump "${OMZ_URL};dest=~/.oh-my-zsh"
    assert_eq "${OMZ_URL};dest=~/.oh-my-zsh" "${OUT}" "an unpinned row stays unpinned"
    ch _git_clone_bump "https://localhost.invalid/x/y;dest=~/z;ref=${REF_1}"
    assert_status 1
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
