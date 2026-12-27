#!/usr/bin/env bash
# Tests for the core of install/run-manifest.sh: manifest parsing, ordering, --only, --list, --check,
# bootstrap rows, failure handling, --dry-run and the built-in system channel. It runs against a
# fixture manifest and stub channel scripts (CLI_MANIFEST_DIR, CLI_CHANNELS_DIR); the real channels
# have their own tests. The OS is simulated with `uname` and `brew` stubs.
# Run: bash tests/test-manifest.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

RUN_CLI="${REPO_ROOT}/install/run-manifest.sh"

# setup_cli — fixture dirs and the exports run-manifest.sh and the stub channels read. A tool counts as
# installed when $CLI_STATE/NAME exists; every channel call is logged to $CLI_LOG.
setup_cli() {
    export CLI_MANIFEST_DIR="${TEST_TMP}/manifests"
    export CLI_CHANNELS_DIR="${TEST_TMP}/channels"
    export CLI_STATE="${TEST_TMP}/state"
    export CLI_LOG="${TEST_TMP}/channel.log"
    mkdir -p "${CLI_MANIFEST_DIR}" "${CLI_CHANNELS_DIR}" "${CLI_STATE}"
    : >"${CLI_LOG}"
    local ch
    for ch in brew apt npm; do stub_channel "${ch}"; done
}

# stub_channel NAME — a channel script. Names starting with "bad" fail to install, upgrade and
# uninstall. State changes go through cli_run, as in the real channels.
stub_channel() {
    cat >"${CLI_CHANNELS_DIR}/$1.sh" <<'EOF'
#!/usr/bin/env bash
channel_installed() { [[ -e "${CLI_STATE}/$1" ]]; }
channel_install() {
    printf 'install %s dry=%s\n' "$1" "${MANAGE_DRY_RUN}" >>"${CLI_LOG}"
    [[ "$1" != bad* ]] || return 1
    cli_run touch "${CLI_STATE}/$1" || return 1
}
channel_upgrade() {
    printf 'upgrade %s dry=%s\n' "$1" "${MANAGE_DRY_RUN}" >>"${CLI_LOG}"
    [[ "$1" != bad* ]] || return 1
}
channel_uninstall() {
    printf 'uninstall %s dry=%s\n' "$1" "${MANAGE_DRY_RUN}" >>"${CLI_LOG}"
    [[ "$1" != bad* ]] || return 1
    cli_run rm -f "${CLI_STATE}/$1" || return 1
}
channel_check() {
    [[ -e "${CLI_STATE}/$1" ]] || return 1
    printf '1.0-%s\n' "$1"
}
EOF
    chmod 755 "${CLI_CHANNELS_DIR}/$1.sh"
}

# as_macos / as_debian — simulate the OS. Debian needs a Debian-like host /etc/os-release.
as_macos() {
    stub uname 'echo Darwin'
    stub brew
}
as_debian() {
    [[ -r /etc/os-release ]] && grep -Eq '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release \
        || skip "needs a Debian-like /etc/os-release"
    stub uname 'echo Linux'
}

# manifest ROW... — write both fixture manifests from rows "name|mac_channel|mac_spec|deb_channel|deb_spec"
# ("-" as a channel leaves the tool out of that OS); comments and blank lines go to both.
manifest() {
    local row n mc ms dc ds
    : >"${CLI_MANIFEST_DIR}/macos.cli.manifest"
    : >"${CLI_MANIFEST_DIR}/debian.cli.manifest"
    for row in "$@"; do
        case "${row}" in
            ""|"#"*) printf '%s\n' "${row}" | tee -a "${CLI_MANIFEST_DIR}/macos.cli.manifest" >>"${CLI_MANIFEST_DIR}/debian.cli.manifest" ;;
            *)
                IFS='|' read -r n mc ms dc ds <<<"${row}"
                [[ "${mc}" == - ]] || printf '%s|%s|%s\n' "${n}" "${mc}" "${ms}" >>"${CLI_MANIFEST_DIR}/macos.cli.manifest"
                [[ "${dc}" == - ]] || printf '%s|%s|%s\n' "${n}" "${dc}" "${ds}" >>"${CLI_MANIFEST_DIR}/debian.cli.manifest"
                ;;
        esac
    done
}

# manifest_raw LINE... — write the lines verbatim as macos.cli.manifest (and an empty debian.cli.manifest).
manifest_raw() {
    printf '%s\n' "$@" >"${CLI_MANIFEST_DIR}/macos.cli.manifest"
    : >"${CLI_MANIFEST_DIR}/debian.cli.manifest"
}

# logged ACTION — names the channels were called with for ACTION, in call order.
logged() { awk -v a="$1" '$1 == a { print $2 }' "${CLI_LOG}"; }

# ---------------------------------------------------------------- ordering and selection

t_rows_run_by_channel_group_then_channel_then_name() {
    setup_cli; as_macos
    stub_channel asdf; stub_channel git-clone; stub_channel download-zip
    manifest '# comment' '' \
        'n|npm||npm|' \
        'rt|asdf||asdf|' \
        'zed|brew||apt|' \
        'zip|download-zip||download-zip|' \
        'clone|git-clone||git-clone|' \
        'alpha|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_eq $'alpha\nzed\nzip\nclone\nrt\nn' "$(logged install)" "package manager, other channels (by channel name), asdf, npm"
}

t_list_prints_only_the_names_in_run_order() {
    setup_cli; as_macos
    manifest 'b|brew||apt|' 'a|brew||apt|' 'c|brew||apt|'
    run bash "${RUN_CLI}" --list
    assert_status 0
    assert_eq $'a\nb\nc' "${OUT}" "--list output"
}

t_a_channel_header_is_printed_once_per_group() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'n|npm||npm|' 'b|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_eq 1 "$(printf '%s\n' "${OUT}" | grep -c 'Channel: brew$')" "one brew header"
}

t_skip_pkg_manager_leaves_the_brew_rows_to_the_system_upgrade() {
    setup_cli; as_macos
    stub_channel asdf
    manifest 'a|brew||apt|' 'rt|asdf||asdf|' 'n|npm||npm|'
    touch "${CLI_STATE}/a" "${CLI_STATE}/rt" "${CLI_STATE}/n"
    run bash "${RUN_CLI}" --upgrade --skip-pkg-manager
    assert_status 0
    assert_eq $'rt\nn' "$(logged upgrade)" "only the non package manager rows are upgraded"
    assert_out_lacks "Channel: brew"
    run bash "${RUN_CLI}" --install --skip-pkg-manager
    [[ "${STATUS}" -ne 0 ]] || fail "--skip-pkg-manager is only valid with --upgrade"
}

t_upgrade_shows_the_old_and_new_version_only_when_it_changed() {
    setup_cli; as_macos
    cat >"${CLI_CHANNELS_DIR}/ver.sh" <<'EOF'
channel_installed() { [[ -e "${CLI_STATE}/$1" ]]; }
channel_upgrade() { if [[ -e "${CLI_STATE}/bump-$1" ]]; then echo 2.0 >"${CLI_STATE}/$1"; fi; return 0; }
channel_check() { cat "${CLI_STATE}/$1"; }
EOF
    manifest 'moved|ver||apt|' 'same|ver||apt|'
    echo 1.0 >"${CLI_STATE}/moved"; echo 1.0 >"${CLI_STATE}/same"; touch "${CLI_STATE}/bump-moved"
    run bash "${RUN_CLI}" --upgrade
    assert_status 0
    assert_out_cols moved "1.0 -> 2.0"
    assert_out_cols same "1.0 (latest)"
}

t_only_limits_the_rows_and_an_unknown_name_aborts() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'b|brew||apt|' 'c|brew||apt|'
    run bash "${RUN_CLI}" --install --only c --only a
    assert_status 0
    assert_eq $'a\nc' "$(logged install)" "rows installed with --only"

    : >"${CLI_LOG}"
    run bash "${RUN_CLI}" --install --only nosuch
    [[ "${STATUS}" -ne 0 ]] || fail "unknown --only name must fail"
    assert_out_has "nosuch"
    assert_eq "" "$(cat "${CLI_LOG}")" "no channel call after an unknown name"
}

t_a_channel_dash_skips_the_row_on_that_os() {
    setup_cli
    manifest 'both|brew||apt|' 'maconly|brew||-|' 'debonly|-||apt|'
    as_macos
    run bash "${RUN_CLI}" --list
    assert_eq $'both\nmaconly' "${OUT}" "macOS rows"
    as_debian
    run bash "${RUN_CLI}" --list
    assert_eq $'both\ndebonly' "${OUT}" "Debian rows"
}

t_install_skips_rows_that_are_already_installed() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'b|brew||apt|'
    touch "${CLI_STATE}/a"
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_eq "b" "$(logged install)" "rows installed"
}

t_a_channel_that_reads_stdin_does_not_swallow_the_remaining_rows() {
    # brew and the vendor installers read stdin; the row list must not be on it.
    setup_cli; as_macos
    cat >>"${CLI_CHANNELS_DIR}/brew.sh" <<'EOF'
channel_install() {
    printf 'install %s dry=%s\n' "$1" "${MANAGE_DRY_RUN}" >>"${CLI_LOG}"
    cat >/dev/null
}
EOF
    manifest 'a|brew||apt|' 'b|brew||apt|' 'c|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_eq $'a\nb\nc' "$(logged install)" "rows installed"
}

t_uninstall_and_upgrade_only_touch_installed_rows() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'b|brew||apt|'
    touch "${CLI_STATE}/b"
    run bash "${RUN_CLI}" --upgrade
    assert_status 0
    assert_eq "b" "$(logged upgrade)" "rows upgraded"
    run bash "${RUN_CLI}" --uninstall
    assert_status 0
    assert_eq "b" "$(logged uninstall)" "rows uninstalled"
    assert_missing "${CLI_STATE}/b"
}

# ---------------------------------------------------------------- bootstrap rows

t_a_missing_bootstrap_row_fails_the_run_naming_initialise() {
    setup_cli; as_macos
    manifest 'boot|brew|boot;bootstrap|apt|' 'other|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 1
    assert_out_has "initialise.sh"
    assert_out_has "boot"
    assert_eq "other" "$(logged install)" "only the non-bootstrap row is installed"
}

t_a_present_bootstrap_row_is_never_installed_or_removed_but_is_upgraded() {
    setup_cli; as_macos
    manifest 'boot|brew|boot;bootstrap|apt|'
    touch "${CLI_STATE}/boot"
    run bash "${RUN_CLI}" --install
    assert_status 0
    run bash "${RUN_CLI}" --uninstall
    assert_status 0
    assert_eq "" "$(cat "${CLI_LOG}")" "channel calls for a bootstrap row"
    run bash "${RUN_CLI}" --upgrade
    assert_status 0
    assert_eq "boot" "$(logged upgrade)" "bootstrap row upgraded"
    assert_exists "${CLI_STATE}/boot"
}

t_a_missing_bootstrap_row_is_not_upgraded() {
    setup_cli; as_macos
    manifest 'boot|brew|boot;bootstrap|apt|'
    run bash "${RUN_CLI}" --upgrade
    assert_status 1
    assert_out_has "initialise.sh"
    assert_eq "" "$(cat "${CLI_LOG}")" "channel calls for a missing bootstrap row"
}

t_a_system_bootstrap_row_is_left_to_the_os_update() {
    setup_cli; as_macos
    stub systool 'echo 9.9'
    manifest 'systool|system|systool;bootstrap|apt|'
    run bash "${RUN_CLI}" --upgrade
    assert_status 0
    assert_out_cols systool "Comes with the OS, nothing to upgrade" "9.9"
    assert_eq "" "$(cat "${CLI_LOG}")" "no channel call for a system bootstrap row"
}

t_uninstall_never_removes_a_missing_or_present_bootstrap_row() {
    setup_cli; as_macos
    manifest 'boot|brew|boot;bootstrap|apt|'
    run bash "${RUN_CLI}" --uninstall
    assert_status 0
    assert_eq "" "$(cat "${CLI_LOG}")" "channel calls for a bootstrap row"
}

# ---------------------------------------------------------------- failures

t_a_failing_row_does_not_stop_the_others_and_is_listed() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'bad1|brew||apt|' 'z|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 1
    assert_eq $'a\nbad1\nz' "$(logged install)" "rows attempted"
    assert_exists "${CLI_STATE}/a"
    assert_exists "${CLI_STATE}/z"
    assert_out_has "bad1"
}

t_a_missing_channel_script_fails_that_row_only() {
    setup_cli; as_macos
    manifest 'a|nochannel||apt|' 'b|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 1
    assert_out_has "nochannel"
    assert_eq "b" "$(logged install)" "rows installed"
}

# ---------------------------------------------------------------- dry run

t_dry_run_changes_nothing_and_channels_see_the_flag() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'b|brew||apt|'
    run bash "${RUN_CLI}" --install --dry-run
    assert_status 0
    assert_eq $'install a dry=1\ninstall b dry=1' "$(cat "${CLI_LOG}")" "channel calls"
    assert_missing "${CLI_STATE}/a"
    assert_missing "${CLI_STATE}/b"

    touch "${CLI_STATE}/a"
    : >"${CLI_LOG}"
    run bash "${RUN_CLI}" --uninstall --dry-run
    assert_status 0
    assert_eq "uninstall a dry=1" "$(cat "${CLI_LOG}")" "channel calls"
    assert_exists "${CLI_STATE}/a"
}

# ---------------------------------------------------------------- skipped rows, key refresh

t_a_channel_returning_10_skips_the_row_without_failing_or_reporting_it() {
    setup_cli; as_macos
    cat >"${CLI_CHANNELS_DIR}/skipper.sh" <<'EOF'
channel_installed() { [[ -e "${CLI_STATE}/$1" ]]; }
channel_install() { warning "$1 cannot be installed here"; return 10; }
channel_uninstall() { warning "$1 has nothing to remove"; return 10; }
EOF
    manifest 'a|skipper||skipper|' 'b|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_out_has "a cannot be installed here"
    assert_out_no_row a Installed
    assert_out_lacks "Failed"
    assert_out_row b Installed
    assert_out_has "CLI tools installation complete."
    touch "${CLI_STATE}/a"
    run bash "${RUN_CLI}" --uninstall
    assert_status 0
    assert_out_has "a has nothing to remove"
    assert_out_no_row a Removed
    assert_out_lacks "Failed"
    assert_out_row b Removed
}

t_install_ends_by_asking_to_run_sys_symlinks_while_any_dotfile_link_is_missing() {
    setup_cli; as_macos
    manifest 'b|brew||apt|'
    local script="${HOME}/.dotfiles/symlinks/home/bin/sys-symlinks.sh"
    # no dotfiles clone: nothing to remind about
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_out_lacks "sys-symlinks.sh"
    # stand-in for `sys-symlinks.sh --check`: lists a missing link until $HOME/linked exists
    mkdir -p "$(dirname "${script}")"
    printf '%s\n' '#!/usr/bin/env bash' '[[ -e "$HOME/linked" ]] && exit 0' 'echo "~/.zshrc"' 'exit 1' > "${script}"
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_out_has "dotfile link(s) are missing or point elsewhere"
    assert_out_has "bash ~/.dotfiles/symlinks/home/bin/sys-symlinks.sh"
    run bash "${RUN_CLI}" --install --dry-run
    assert_out_lacks "sys-symlinks.sh"
    run bash "${RUN_CLI}" --upgrade
    assert_out_lacks "sys-symlinks.sh"
    touch "${HOME}/linked"
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_out_has "CLI tools installation complete."
    assert_out_lacks "sys-symlinks.sh"
}

t_refresh_keys_asks_installed_rows_of_channels_that_support_it_and_fails_closed() {
    setup_cli; as_debian
    stub sudo
    cat >"${CLI_CHANNELS_DIR}/apt.sh" <<'EOF'
channel_installed() { [[ -e "${CLI_STATE}/$1" ]]; }
channel_install() {
    printf 'install %s refresh=%s frontend=%s\n' "$1" "${CLI_REFRESH_KEYS}" "${DEBIAN_FRONTEND:-unset}" >>"${CLI_LOG}"
    cli_run touch "${CLI_STATE}/$1"
}
channel_refresh() { printf 'refresh %s\n' "$1" >>"${CLI_LOG}"; [[ "$1" != badrefresh ]]; }
EOF
    manifest 'a|-||apt|' 'badrefresh|-||apt|' 'c|-||npm|' 'd|-||apt|'
    touch "${CLI_STATE}/a" "${CLI_STATE}/badrefresh" "${CLI_STATE}/c"
    run bash "${RUN_CLI}" --install
    assert_status 0
    assert_eq $'install d refresh=0 frontend=noninteractive' "$(cat "${CLI_LOG}")" "without the flag nothing is refreshed"
    rm -f "${CLI_STATE}/d"; : >"${CLI_LOG}"
    run bash "${RUN_CLI}" --install --refresh-keys
    assert_status 1
    assert_eq $'refresh a\nrefresh badrefresh\ninstall d refresh=1 frontend=noninteractive' "$(cat "${CLI_LOG}")" "a channel without channel_refresh (npm) is left alone"
    assert_out_row a "Already installed"
    assert_out_row badrefresh "Failed to refresh the apt key - continuing..."
    assert_out_has "finished with failures: badrefresh"
}

t_refresh_keys_is_only_accepted_with_install_on_debian() {
    setup_cli; as_macos
    manifest 'a|brew||apt|'
    run bash "${RUN_CLI}" --install --refresh-keys
    assert_status 1
    assert_out_has "Usage: "
    assert_eq "" "$(cat "${CLI_LOG}")" "nothing may run"
    as_debian
    stub sudo
    local mode
    for mode in --upgrade --uninstall --check --list; do
        run bash "${RUN_CLI}" "${mode}" --refresh-keys
        assert_status 1
        assert_out_has "Usage: "
    done
    assert_eq "" "$(cat "${CLI_LOG}")" "nothing may run"
}

t_uninstall_and_install_on_debian_need_sudo_but_a_dry_run_does_not() {
    setup_cli; as_debian
    manifest 'a|-||apt|'
    local bare="${TEST_TMP}/bare" t; mkdir -p "${bare}"
    for t in bash env dirname sed cat grep tr awk sort mktemp rm; do ln -s "$(command -v "${t}")" "${bare}/${t}"; done
    ln -s "${STUB_DIR}/uname" "${bare}/uname"
    run env PATH="${bare}" "${bare}/bash" "${RUN_CLI}" --install
    assert_status 1
    assert_out_has "sudo is required but not installed"
    run env PATH="${bare}" "${bare}/bash" "${RUN_CLI}" --install --dry-run
    assert_status 0
}

# ---------------------------------------------------------------- --bump

# pinned_channel NAME — a channel with a bump hook: its spec's v=<n> moves to <n>+1 (a row with "failbump" fails);
# install, upgrade and uninstall only log, so a bump that installed anything shows in $CLI_LOG.
pinned_channel() {
    stub_channel "$1"
    cat >>"${CLI_CHANNELS_DIR}/$1.sh" <<'EOF'
_pinned_bump() {
    local spec="$1" v
    [[ "${spec}" != *failbump* ]] || return 1
    v="$(spec_opt "${spec}" v)" || return 1
    spec_set "${spec}" v "$((v + 1))"
}
EOF
    sed -i.bak "s/^_pinned_bump/_${1//-/_}_bump/" "${CLI_CHANNELS_DIR}/$1.sh" && rm -f "${CLI_CHANNELS_DIR}/$1.sh.bak"
}

t_spec_set_replaces_an_option_in_place_or_appends_it() {
    load_function "${RUN_CLI}" spec_main
    load_function "${RUN_CLI}" spec_opt
    load_function "${RUN_CLI}" spec_set
    assert_eq "a/b;tag=2;x=1;y" "$(spec_set 'a/b;tag=1;x=1;y' tag 2)"
    assert_eq "a/b;x=1;tag=2" "$(spec_set 'a/b;x=1' tag 2)"
    assert_eq "a/b;tag=2" "$(spec_set 'a/b' tag 2)"
    assert_eq "a/b;amd64=;tag=2;arm64=-arm64" "$(spec_set 'a/b;amd64=;tag=1;arm64=-arm64' tag 2)"
    assert_eq "a/b;sha256-amd64=2;sha256=x" "$(spec_set 'a/b;sha256-amd64=1;sha256=x' sha256-amd64 2)"
}

t_bump_rewrites_the_pins_in_both_os_manifests_prints_the_diff_and_installs_nothing() {
    setup_cli; as_macos; pinned_channel pinned
    manifest '# keep this comment' 'a|pinned|a;v=1|pinned|a;v=5' 'b|brew|b|apt|b' '' 'c|pinned|c;x;v=9|-|'
    run "${RUN_CLI}" --bump
    assert_status 0
    assert_out_has "-a|pinned|a;v=1"
    assert_out_has "+a|pinned|a;v=2"
    assert_file_is "${CLI_MANIFEST_DIR}/macos.cli.manifest" $'# keep this comment\na|pinned|a;v=2\nb|brew|b\n\nc|pinned|c;x;v=10'
    assert_file_is "${CLI_MANIFEST_DIR}/debian.cli.manifest" $'# keep this comment\na|pinned|a;v=6\nb|apt|b'
    assert_eq "" "$(<"${CLI_LOG}")" "no channel action ran"
    assert_eq "" "$(ls -A "${CLI_STATE}")" "nothing installed"
}

t_bump_reports_that_nothing_changed_when_every_pin_is_current() {
    setup_cli; as_macos; stub_channel pinned
    manifest 'a|pinned|a;v=1|-|'
    printf '_pinned_bump() { printf "%%s\\n" "$1"; }\n' >>"${CLI_CHANNELS_DIR}/pinned.sh"
    run "${RUN_CLI}" --bump
    assert_status 0
    assert_out_has "Every pin is already the newest"
    assert_file_is "${CLI_MANIFEST_DIR}/macos.cli.manifest" 'a|pinned|a;v=1'
}

t_bump_only_touches_the_named_rows_and_dry_run_writes_nothing() {
    setup_cli; as_macos; pinned_channel pinned
    manifest 'a|pinned|a;v=1|-|' 'b|pinned|b;v=1|-|'
    run "${RUN_CLI}" --bump --only b --dry-run
    assert_status 0
    assert_out_has "+b|pinned|b;v=2"
    assert_out_lacks "+a|pinned"
    assert_out_has "Would rewrite"
    assert_file_is "${CLI_MANIFEST_DIR}/macos.cli.manifest" $'a|pinned|a;v=1\nb|pinned|b;v=1'
    run "${RUN_CLI}" --bump --only b
    assert_status 0
    assert_file_is "${CLI_MANIFEST_DIR}/macos.cli.manifest" $'a|pinned|a;v=1\nb|pinned|b;v=2'
}

t_bump_keeps_the_old_pin_of_a_row_whose_lookup_fails_bumps_the_others_and_exits_1() {
    setup_cli; as_macos; pinned_channel pinned
    manifest 'a|pinned|a;v=1;failbump|-|' 'b|pinned|b;v=1|-|' 'c|brew|c|-|'
    run "${RUN_CLI}" --bump
    assert_status 1
    assert_out_has "a: could not look up the newest pin"
    assert_out_has "Not bumped: a"
    assert_file_is "${CLI_MANIFEST_DIR}/macos.cli.manifest" $'a|pinned|a;v=1;failbump\nb|pinned|b;v=2\nc|brew|c'
}

t_bump_writes_through_a_link_to_the_checkout_and_keeps_the_link() {
    setup_cli; as_macos; pinned_channel pinned
    manifest 'a|pinned|a;v=1|-|'
    mv "${CLI_MANIFEST_DIR}" "${TEST_TMP}/checkout-install"
    ln -s "${TEST_TMP}/checkout-install" "${CLI_MANIFEST_DIR}"
    run "${RUN_CLI}" --bump
    assert_status 0
    assert_file_is "${TEST_TMP}/checkout-install/macos.cli.manifest" 'a|pinned|a;v=2'
    assert_symlink "${CLI_MANIFEST_DIR}" "${TEST_TMP}/checkout-install"
    assert_out_has "${TEST_TMP}/checkout-install/macos.cli.manifest"
}

t_bump_with_gui_acts_on_the_gui_manifests_only() {
    setup_cli; as_macos; pinned_channel pinned
    manifest 'a|pinned|a;v=1|-|'
    printf '%s\n' 'g|pinned|g;v=1' >"${CLI_MANIFEST_DIR}/macos.gui.manifest"
    printf '%s\n' 'g|pinned|g;v=1' >"${CLI_MANIFEST_DIR}/debian.gui.manifest"
    run "${RUN_CLI}" --bump --gui
    assert_status 0
    assert_file_is "${CLI_MANIFEST_DIR}/macos.gui.manifest" 'g|pinned|g;v=2'
    assert_file_is "${CLI_MANIFEST_DIR}/debian.gui.manifest" 'g|pinned|g;v=2'
    assert_file_is "${CLI_MANIFEST_DIR}/macos.cli.manifest" 'a|pinned|a;v=1'
}

t_bump_asks_the_apt_channel_only_for_deb_rows_and_leaves_channels_without_a_hook_alone() {
    setup_cli; as_macos; stub_channel apt; stub_channel npm
    cat >>"${CLI_CHANNELS_DIR}/apt.sh" <<'EOF'
_apt_deb_bump() { spec_set "$1" sha 2; }
EOF
    manifest 'a|-||apt|a;deb=https://example.test/a.deb;sha=1' 'b|-||apt|b' 'c|-||npm|c'
    : >"${CLI_MANIFEST_DIR}/macos.cli.manifest"
    stub uname 'echo Darwin'
    run "${RUN_CLI}" --bump
    assert_status 0
    assert_file_is "${CLI_MANIFEST_DIR}/debian.cli.manifest" $'a|apt|a;deb=https://example.test/a.deb;sha=2\nb|apt|b\nc|npm|c'
}

t_bump_is_not_combined_with_other_modes_or_the_apt_only_flags() {
    setup_cli; as_macos
    manifest 'a|brew|a|-|'
    run "${RUN_CLI}" --bump --install
    assert_status 1
    run "${RUN_CLI}" --bump --skip-pkg-manager
    assert_status 1
    run "${RUN_CLI}" --bump --refresh-keys
    assert_status 1
    assert_eq "" "$(<"${CLI_LOG}")"
}

# ---------------------------------------------------------------- --check

t_check_prints_name_channel_and_version() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'b|npm||apt|'
    touch "${CLI_STATE}/a" "${CLI_STATE}/b"
    run bash "${RUN_CLI}" --check
    assert_status 0
    assert_out_has "a  1.0-a"
    assert_out_has "b  1.0-b"
    assert_out_has "Channel: brew"
    assert_out_has "Channel: npm"
    assert_eq "" "$(cat "${CLI_LOG}")" "check must not change anything"
}

t_check_exits_1_when_any_row_is_missing() {
    setup_cli; as_macos
    manifest 'a|brew||apt|' 'b|brew||apt|'
    touch "${CLI_STATE}/a"
    run bash "${RUN_CLI}" --check
    assert_status 1
    assert_out_has "a  1.0-a"
    assert_out_has "b  Missing"
}

# ---------------------------------------------------------------- malformed manifests

t_a_row_with_the_wrong_field_count_aborts() {
    setup_cli; as_macos
    manifest_raw 'a|brew'
    run bash "${RUN_CLI}" --list
    [[ "${STATUS}" -ne 0 ]] || fail "short row must abort"
    assert_out_has "a"
    manifest_raw 'a|brew||extra'
    run bash "${RUN_CLI}" --list
    [[ "${STATUS}" -ne 0 ]] || fail "long row must abort"
}

t_a_row_with_a_bad_name_aborts() {
    setup_cli; as_macos
    manifest_raw '-bad|brew|'
    run bash "${RUN_CLI}" --list
    [[ "${STATUS}" -ne 0 ]] || fail "bad name must abort"
    manifest_raw 'has space|brew|'
    run bash "${RUN_CLI}" --list
    [[ "${STATUS}" -ne 0 ]] || fail "name with a space must abort"
}

t_a_missing_manifest_aborts() {
    setup_cli; as_macos
    CLI_MANIFEST_DIR="${TEST_TMP}/absent" run bash "${RUN_CLI}" --list
    [[ "${STATUS}" -ne 0 ]] || fail "missing manifest must abort"
}

# ---------------------------------------------------------------- system channel

t_system_channel_accepts_a_tool_on_path() {
    setup_cli; as_macos
    stub systool 'echo 9.9'
    manifest 'systool|system|-|apt|'
    run bash "${RUN_CLI}" --install
    assert_status 0
    run bash "${RUN_CLI}" --upgrade
    assert_status 0
    assert_out_cols systool "Comes with the OS, nothing to upgrade" "9.9"   # the only run: a --version lookup
    run bash "${RUN_CLI}" --uninstall
    assert_status 0
    assert_eq "" "$(calls systool | grep -vxF -e --version || true)" "systool is only ever asked for its version"
    assert_eq "" "$(cat "${CLI_LOG}")" "stub channels are not used for system rows"
    run bash "${RUN_CLI}" --check
    assert_status 0
    assert_out_has "systool  9.9"
}

t_system_channel_fails_for_a_tool_missing_from_path() {
    setup_cli; as_macos
    manifest 'nosuchtool-xyz|system|-|apt|' 'other|brew||apt|'
    run bash "${RUN_CLI}" --install
    assert_status 1
    assert_out_has "nosuchtool-xyz"
    assert_eq "other" "$(logged install)" "later rows still run"
    run bash "${RUN_CLI}" --check
    assert_status 1
}

run_tests "$@"
