#!/usr/bin/env bash
# Tests for install/channels/jetbrains-plugin.sh (the atom-material-icons-webstorm row of the GUI manifests).
# Run: bash tests/test-manifest-jetbrains-plugin.sh [name-substring...]
# The channel runs in a child bash (a "driver") with the run-manifest.sh helpers copied in, as cli_dispatch would
# source it. WebStorm is a stub launcher that, like the real `installPlugins`, drops a plugin directory whose jar
# declares the plugin id; unzip is a stub that prints the "jar" (a plain plugin.xml file), pgrep says whether
# WebStorm runs.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SPEC='com.mallowigi;ide=WebStorm'

# driver — write $DRIVER, which sources the channel the way cli_dispatch does and runs "$@".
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
        echo "source '${REPO_ROOT}/install/channels/jetbrains-plugin.sh'"
        echo '"$@"'
    } >"${DRIVER}"
}

ch() { run bash "${DRIVER}" "$@"; }

# plugin_xml ID VERSION — a plugin.xml declaring that plugin.
plugin_xml() { printf '<idea-plugin>\n  <id>%s</id>\n  <name>x</name>\n  <version>%s</version>\n</idea-plugin>\n' "$1" "$2"; }

# put_plugin PLUGINS_DIR DIR_NAME ID VERSION — a plugin as the IDE unpacks it: <dir>/lib/<jar>.
put_plugin() {
    mkdir -p "$1/$2/lib"
    plugin_xml "$3" "$4" > "$1/$2/lib/plugin.jar"
}

# setup_macos — macOS with WebStorm in ~/Applications, started once (config dir WebStorm2026.2), not running.
# Sets PLUGINS to that version's plugins directory and LAUNCHER to the app's binary.
setup_macos() {
    driver
    stub uname 'echo Darwin'
    stub pgrep 'exit 1'
    stub unzip '[ "$1" = -p ] && cat "$2"'
    CFG="${HOME}/Library/Application Support/JetBrains/WebStorm2026.2"
    PLUGINS="${CFG}/plugins"
    mkdir -p "${CFG}"
    LAUNCHER="${HOME}/Applications/WebStorm.app/Contents/MacOS/webstorm"
    mkdir -p "${LAUNCHER%/*}"
    {
        echo '#!/usr/bin/env bash'
        printf 'printf "%%s\\n" "$*" >> %q\n' "${TEST_TMP}/calls-webstorm"
        printf 'mkdir -p %q\n' "${PLUGINS}/Atom Material Icons/lib"
        printf 'printf "<id>com.mallowigi</id><version>99.1</version>\\n" > %q\n' "${PLUGINS}/Atom Material Icons/lib/atom.jar"
    } > "${LAUNCHER}"
    chmod +x "${LAUNCHER}"
}

t_install_runs_the_ides_own_installplugins_and_finds_the_plugin_by_its_id() {
    setup_macos
    ch channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 0
    assert_eq "installPlugins com.mallowigi" "$(calls webstorm)"
    bash "${DRIVER}" channel_installed atom-material-icons-webstorm "${SPEC}" || fail "installed once the plugin is there"
    ch channel_check atom-material-icons-webstorm "${SPEC}"
    assert_eq "99.1 (${PLUGINS}/Atom Material Icons)" "${OUT}"
}

t_install_is_skipped_not_failed_while_webstorm_cannot_take_it() {
    setup_macos
    stub pgrep 'exit 0'
    ch channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 10
    assert_out_has "WebStorm is running - quit it"
    rm -rf "${CFG}"
    ch channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 10
    assert_out_has "WebStorm was never started - start it once"
    rm -rf "${HOME}/Applications/WebStorm.app"
    ch channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 10
    assert_out_has "WebStorm is not installed - install it from JetBrains Toolbox"
    [[ ! -s "${TEST_TMP}/calls-webstorm" ]] || fail "WebStorm must not run: $(calls webstorm)"
}

t_install_fails_when_the_plugin_never_appears() {
    setup_macos
    printf '#!/usr/bin/env bash\nexit 0\n' > "${LAUNCHER}"
    ch channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 1
    assert_out_has "no plugin with id com.mallowigi"
}

t_only_a_plugin_declaring_the_id_counts_whatever_its_directory_is_called() {
    setup_macos
    put_plugin "${PLUGINS}" "Atom Material Icons" com.example.other 1.0
    ! bash "${DRIVER}" channel_installed atom-material-icons-webstorm "${SPEC}" || fail "another plugin's directory name must not match"
    put_plugin "${PLUGINS}" "atom-icons" com.mallowigi 12.3
    bash "${DRIVER}" channel_installed atom-material-icons-webstorm "${SPEC}" || fail "the id decides, not the directory"
}

t_the_newest_version_decides_installed() {
    setup_macos
    put_plugin "${CFG%/*}/WebStorm2026.1/plugins" "Atom Material Icons" com.mallowigi 1.0
    ! bash "${DRIVER}" channel_installed atom-material-icons-webstorm "${SPEC}" || fail "a plugin of an older version is not installed in the one that runs"
}

t_uninstall_removes_the_plugin_from_every_version_and_nothing_else() {
    setup_macos
    put_plugin "${PLUGINS}" "Atom Material Icons" com.mallowigi 12.3
    put_plugin "${PLUGINS}" "Other" com.example.other 1.0
    put_plugin "${CFG%/*}/WebStorm2026.1/plugins" "atom" com.mallowigi 1.0
    ch channel_uninstall atom-material-icons-webstorm "${SPEC}"
    assert_status 0
    assert_missing "${PLUGINS}/Atom Material Icons"
    assert_missing "${CFG%/*}/WebStorm2026.1/plugins/atom"
    assert_exists "${PLUGINS}/Other"
}

t_uninstall_is_skipped_while_webstorm_runs() {
    setup_macos
    put_plugin "${PLUGINS}" "Atom Material Icons" com.mallowigi 12.3
    stub pgrep 'exit 0'
    ch channel_uninstall atom-material-icons-webstorm "${SPEC}"
    assert_status 10
    assert_exists "${PLUGINS}/Atom Material Icons"
}

t_dry_runs_only_report_the_commands() {
    setup_macos
    MANAGE_DRY_RUN=1 run bash "${DRIVER}" channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 0
    assert_out_has "Would run: ${LAUNCHER} installPlugins com.mallowigi"
    assert_not_called webstorm
    put_plugin "${PLUGINS}" "Atom Material Icons" com.mallowigi 12.3
    MANAGE_DRY_RUN=1 run bash "${DRIVER}" channel_uninstall atom-material-icons-webstorm "${SPEC}"
    assert_status 0
    assert_out_has "Would run: rm -rf ${PLUGINS}/Atom Material Icons"
    assert_exists "${PLUGINS}/Atom Material Icons"
}

t_upgrade_leaves_updates_to_webstorm() {
    setup_macos
    put_plugin "${PLUGINS}" "Atom Material Icons" com.mallowigi 12.3
    ch channel_upgrade atom-material-icons-webstorm "${SPEC}"
    assert_status 0
    assert_out_has "Updated by the IDE itself"
    assert_not_called webstorm
}

t_a_spec_without_ide_is_rejected() {
    setup_macos
    ch channel_install atom-material-icons-webstorm 'com.mallowigi'
    assert_status 1
    assert_out_has "needs ide=<product>"
    assert_not_called webstorm
}

t_debian_plugins_live_under_local_share_and_the_toolbox_launcher_installs_them() {
    [[ -r /etc/os-release ]] && grep -Eq '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release \
        || skip "needs a Debian-like /etc/os-release"
    driver
    stub uname 'echo Linux'
    stub pgrep 'exit 1'
    stub unzip '[ "$1" = -p ] && cat "$2"'
    mkdir -p "${HOME}/.config/JetBrains/WebStorm2026.2"
    local plugins="${HOME}/.local/share/JetBrains/WebStorm2026.2" launcher="${HOME}/.local/share/JetBrains/Toolbox/scripts/webstorm"
    mkdir -p "${launcher%/*}"
    {
        echo '#!/usr/bin/env bash'
        printf 'printf "%%s\\n" "$*" >> %q\n' "${TEST_TMP}/calls-webstorm"
        printf 'mkdir -p %q\n' "${plugins}/Atom Material Icons/lib"
        printf 'printf "<id>com.mallowigi</id><version>99.1</version>\\n" > %q\n' "${plugins}/Atom Material Icons/lib/atom.jar"
    } > "${launcher}"
    chmod +x "${launcher}"
    ch channel_install atom-material-icons-webstorm "${SPEC}"
    assert_status 0
    assert_eq "installPlugins com.mallowigi" "$(calls webstorm)"
    ch channel_check atom-material-icons-webstorm "${SPEC}"
    assert_eq "99.1 (${plugins}/Atom Material Icons)" "${OUT}"
    [[ ! -e "${HOME}/.config/JetBrains/WebStorm2026.2/plugins" && ! -e "${plugins}/plugins" ]] || fail "plugins go straight into the data directory on Linux, with no plugins subdirectory"
}

run_tests "$@"
