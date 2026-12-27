#!/usr/bin/env bash
# Tests for the update stages in bin/sys-update.sh other than the repo gate
# (see test-sys-update-repos.sh): brew/apt/firmware, the CLI tier, main().
# The script runs main() on load, so each function is copied out verbatim (load_function) and
# run against stubbed brew/apt commands. PATH is cut down to system dirs plus the
# stubs so a real brew/apt on the developer's machine can never be picked up.
# Run: bash tests/test-sys-update-stages.sh [name-substring...]
# OS is read by the functions copied out of sys-update.sh, not by this file.
# shellcheck disable=SC2034
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=../bin/functions.sh
source "${BIN_DIR}/functions.sh"
SRC="${BIN_DIR}/sys-update.sh"

for fn in update_brew update_debian upgrade_debian cleanup_debian update_firmware update_system_packages \
          update_cli upgrade_system_packages cleanup_system_packages update_gui zed_handlers show_zed_defaults set_zed_defaults main; do
    load_function "${SRC}" "${fn}"
done

# isolate — only the stubs and the system dirs are on PATH; sets OS (default macos).
isolate() {
    PATH="${STUB_DIR}:/usr/bin:/bin:/usr/sbin:/sbin"
    OS="${1:-macos}"
}

# -------------------------------------------------------------- brew / apt / firmware

t_brew_refreshes_the_index_only_and_fails_when_update_fails() {
    isolate
    stub brew 'exit 0'
    run update_brew
    assert_status 0
    assert_eq "update" "$(calls brew)"
    : > "${TEST_TMP}/calls-brew"
    stub brew 'exit 1'
    run update_brew
    assert_status 1
}

t_debian_stage_refreshes_the_index_only() {
    isolate debian
    stub sudo 'exit 0'
    run update_debian
    assert_status 0
    assert_eq "apt update" "$(calls sudo)"
    : > "${TEST_TMP}/calls-sudo"
    stub sudo 'exit 1'
    run update_debian
    assert_status 1
}

t_debian_upgrade_is_non_interactive_and_keeps_existing_config() {
    isolate debian
    stub sudo 'exit 0'
    run upgrade_debian
    assert_status 0
    local c; c="$(calls sudo)"
    assert_eq "DEBIAN_FRONTEND=noninteractive apt full-upgrade -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold" "${c}" "the only sudo call"
}

t_debian_upgrade_stops_when_a_step_fails() {
    isolate debian
    stub sudo '[[ "$*" == *full-upgrade* ]] && exit 1; exit 0'
    run upgrade_debian
    assert_status 1
}

t_debian_cleanup_removes_orphans_then_clears_the_cache_and_only_warns_on_failure() {
    isolate debian
    stub sudo 'exit 0'
    run cleanup_system_packages
    assert_status 0
    assert_eq $'apt autoremove -y\napt clean' "$(calls sudo)"
    : > "${TEST_TMP}/calls-sudo"
    stub sudo '[[ "$*" == *autoremove* ]] && exit 1; exit 0'
    run cleanup_system_packages
    assert_status 1
    assert_out_has "Problem cleaning up Debian packages."
    assert_eq "apt autoremove -y" "$(calls sudo)" "clean must not run after a failed autoremove"
    isolate macos
    : > "${TEST_TMP}/calls-sudo"
    stub sudo 'exit 1'
    run cleanup_system_packages
    assert_status 0
    assert_eq "" "$(calls sudo)" "macOS must not touch apt"
}

t_the_system_upgrade_stage_is_debian_only_and_fatal_on_failure() {
    isolate macos
    stub sudo 'exit 1'
    run upgrade_system_packages
    assert_status 0
    assert_eq "" "$(calls sudo)" "macOS must not touch apt"
    isolate debian
    run upgrade_system_packages
    assert_status 1
    assert_out_has "Problem upgrading Debian."
}

t_firmware_is_skipped_without_fwupd_and_a_failed_update_only_warns() {
    isolate debian
    # a real fwupdmgr in /usr/bin (a host with fwupd) must not count as installed: only the stubs are on PATH here
    update_firmware_without_host_tools() { PATH="${STUB_DIR}"; update_firmware; }
    run update_firmware_without_host_tools
    assert_status 0
    assert_out_has "fwupd not installed"
    stub fwupdmgr 'exit 0'
    stub sudo '[[ "$2" == update ]] && exit 2; exit 0'
    run update_firmware
    assert_status 0
    assert_out_has "No firmware updates or update failed."
    assert_eq $'fwupdmgr refresh\nfwupdmgr get-updates\nfwupdmgr update --no-reboot-check' "$(calls sudo)"
}

t_a_failed_package_manager_upgrade_is_fatal_but_firmware_is_not() {
    isolate macos
    stub brew 'exit 1'
    run update_system_packages
    assert_status 1
    assert_out_has "Problem updating Homebrew."

    isolate debian
    stub sudo '[[ "$*" == "apt update" ]] && exit 1; exit 0'
    run update_system_packages
    assert_status 1
    assert_out_has "Problem updating Debian."

    stub sudo '[[ "$1" == fwupdmgr ]] && exit 1; exit 0'
    stub fwupdmgr 'exit 0'
    run update_system_packages
    assert_status 0
    assert_out_has "No firmware updates or update failed."
}

t_an_unsupported_os_aborts_the_package_stage() {
    isolate freebsd
    run update_system_packages
    assert_status 1
    assert_out_has "Unsupported OS: freebsd"
}

# -------------------------------------------------------------- CLI tier

t_cli_stage_upgrades_through_run_cli_from_devkit_and_reports_failure() {
    isolate
    mkdir -p "${HOME}/.devkit/install"
    printf '#!/usr/bin/env bash\necho "$*" >> %q\n' "${TEST_TMP}/cli-ran" > "${HOME}/.devkit/install/run-manifest.sh"
    chmod +x "${HOME}/.devkit/install/run-manifest.sh"
    run update_cli
    assert_status 0
    assert_file_is "${TEST_TMP}/cli-ran" "--upgrade"
    printf '#!/usr/bin/env bash\nexit 3\n' > "${HOME}/.devkit/install/run-manifest.sh"
    run update_cli
    assert_status 1
    assert_out_has "CLI tier upgrade failed."
}

# -------------------------------------------------------------- GUI apps

t_gui_stage_upgrades_only_installed_apps_through_run_manifest_on_both_oses_and_reports_failure() {
    isolate
    mkdir -p "${HOME}/.devkit/install"
    printf '#!/usr/bin/env bash\necho "run-manifest.sh $*" >> %q\n' "${TEST_TMP}/gui-ran" > "${HOME}/.devkit/install/run-manifest.sh"
    chmod +x "${HOME}/.devkit/install/run-manifest.sh"
    OS=macos; run update_gui
    assert_status 0
    OS=debian; run update_gui
    assert_status 0
    assert_file_is "${TEST_TMP}/gui-ran" $'run-manifest.sh --gui --upgrade\nrun-manifest.sh --gui --upgrade'
    printf '#!/usr/bin/env bash\nexit 3\n' > "${HOME}/.devkit/install/run-manifest.sh"
    run update_gui
    assert_status 1
    assert_out_has "GUI apps upgrade failed."
}
t_zed_defaults_set_only_the_types_not_already_on_zed_through_xdg_mime_on_debian_and_skip_without_zed() {
    isolate debian
    stub xdg-mime '[[ "$1" == default ]] && { echo "$3" >> "'"${TEST_TMP}"'/zed-set"; exit 0; }
if grep -qx "$3" "'"${TEST_TMP}"'/zed-set" 2>/dev/null || [[ "$3" == text/plain ]]; then echo dev.zed.Zed.desktop; else echo org.old.Editor.desktop; fi'
    run set_zed_defaults
    assert_status 0
    assert_not_called xdg-mime
    assert_out_has "Zed File Associations"
    assert_out_has "Zed not installed"
    mkdir -p "${HOME}/.local/share/applications"; : > "${HOME}/.local/share/applications/dev.zed.Zed.desktop"
    run set_zed_defaults
    assert_status 0
    assert_out_has "${ICON_SUCCESS} application/json -> dev.zed.Zed.desktop (new)"
    assert_out_has "${ICON_SUCCESS} text/yaml -> dev.zed.Zed.desktop (new)"
    assert_out_has "${ICON_INFO} text/plain -> dev.zed.Zed.desktop"
    assert_out_lacks "text/plain -> dev.zed.Zed.desktop (new)"
    assert_eq "" "$(calls xdg-mime | grep '^default text/plain$' || true)" "a type already on Zed is not set again"
    rm -f "${TEST_TMP}/calls-xdg-mime"
    run set_zed_defaults
    assert_status 0
    assert_out_lacks "(new)"
    assert_out_has "application/json -> dev.zed.Zed.desktop"
    assert_eq "" "$(calls xdg-mime | grep '^default' || true)" "a run with everything on Zed only reads the associations"
}

t_a_failed_zed_default_warns_and_the_next_run_retries() {
    isolate debian
    mkdir -p "${HOME}/.local/share/applications"; : > "${HOME}/.local/share/applications/dev.zed.Zed.desktop"
    stub xdg-mime 'exit 1'
    run set_zed_defaults
    assert_status 1
    assert_out_has "Zed File Associations"
    assert_out_has "Could not set Zed as the handler of application/json."
}

t_macos_zed_defaults_set_only_the_types_not_already_on_zed_with_one_swift_call_each_to_read_set_and_read_back() {
    isolate macos
    ZED_APP="${TEST_TMP}/Zed.app"
    run set_zed_defaults
    assert_status 0
    assert_out_has "Zed not installed"
    mkdir -p "${ZED_APP}"
    stub swift 'cat >/dev/null; [[ "$2" == dev.zed.Zed ]] && exit 0
for t in "${@:2}"; do if [[ "$t" == public.json ]]; then echo "$t dev.zed.Zed"; else echo "$t com.microsoft.VSCode"; fi; done'
    run set_zed_defaults
    assert_status 0
    assert_eq $'- public.json public.xml public.yaml com.apple.log net.daringfireball.markdown public.plain-text\n- dev.zed.Zed public.xml public.yaml com.apple.log net.daringfireball.markdown public.plain-text\n- public.json public.xml public.yaml com.apple.log net.daringfireball.markdown public.plain-text' "$(calls swift)" "json is already Zed, so only the other five are set"
}


# -------------------------------------------------------------- main

t_main_runs_the_stages_in_order_and_reports_a_clean_run() {
    local s
    for s in update_repos update_system_packages upgrade_system_packages update_cli update_gui set_zed_defaults cleanup_system_packages check_reboot_required; do
        eval "${s}() { echo ${s} >> '${TEST_TMP}/order'; }"
    done
    run main
    assert_status 0
    assert_eq $'update_repos\nupdate_system_packages\nupgrade_system_packages\nupdate_cli\nupdate_gui\nset_zed_defaults\ncleanup_system_packages\ncheck_reboot_required' "$(<"${TEST_TMP}/order")"
    assert_out_has "All selected updates completed!"
}

t_main_continues_past_soft_failures_but_says_so() {
    local s
    for s in update_repos update_system_packages upgrade_system_packages update_gui set_zed_defaults cleanup_system_packages check_reboot_required; do
        eval "${s}() { echo ${s} >> '${TEST_TMP}/order'; }"
    done
    update_cli() { echo update_cli >> "${TEST_TMP}/order"; return 1; }
    run main
    assert_status 0
    assert_out_has "Updates completed with warnings"
    assert_out_lacks "All selected updates completed!"
    assert_eq 8 "$(wc -l < "${TEST_TMP}/order" | tr -d ' ')" "every stage must still run"
}

t_main_stops_when_the_package_stage_aborts() {
    local s
    for s in update_repos update_cli check_reboot_required; do
        eval "${s}() { echo ${s} >> '${TEST_TMP}/order'; }"
    done
    update_system_packages() { echo update_system_packages >> "${TEST_TMP}/order"; exit 1; }
    run main
    assert_status 1
    assert_eq $'update_repos\nupdate_system_packages' "$(<"${TEST_TMP}/order")"
}

run_tests "$@"
