#!/usr/bin/env bash
# jetbrains-plugin channel for run-manifest.sh, sourced in a subshell by cli_dispatch (never executed).
# spec: "<Marketplace plugin id>;ide=<product>", e.g. "com.mallowigi;ide=WebStorm". The IDE itself comes from
# JetBrains Toolbox (the jetbrains-toolbox row); this channel only runs the IDE's own `installPlugins <id>`.
#
# The IDE must be closed (a running instance owns its plugin directory) and must have been started once (until then
# there is no <product><version> config directory). Either way install returns 10, skipped, after saying why, so a
# first run on a fresh machine (Toolbox installed, the IDE not yet) is not a failure.
# Plugins live in <config dir>/plugins on macOS, and directly in ~/.local/share/JetBrains/<product><version> on Linux
# (jetbrains.com/help/idea/directories-used-by-the-ide-to-store-settings-caches-plugins-and-logs.html). A plugin is
# found by the <id> in its jar's META-INF/plugin.xml, not by its directory name, which the plugin author chooses.
# --upgrade does nothing: the IDE updates its plugins itself.

# _jbp_parse NAME SPEC — set JBP_ID, JBP_IDE (the product, "WebStorm") and JBP_CMD (its launcher name, "webstorm").
_jbp_parse() {
    JBP_ID="$(spec_main "$2")"
    JBP_IDE="$(spec_opt "$2" ide)" || JBP_IDE=""
    if ! [[ "${JBP_ID}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        error "$1: invalid plugin id: $(printf '%q' "${JBP_ID}")" >&2
        return 1
    fi
    if ! [[ "${JBP_IDE}" =~ ^[A-Za-z][A-Za-z0-9]*$ ]]; then
        error "$1: the spec needs ide=<product>, e.g. ide=WebStorm" >&2
        return 1
    fi
    JBP_CMD="$(printf '%s' "${JBP_IDE}" | tr '[:upper:]' '[:lower:]')"
}

# _jbp_config_dirs — the IDE's config directories (one per installed version), one per line, oldest first.
_jbp_config_dirs() {
    local base d
    if [[ "$(detect_os)" == macos ]]; then base="${HOME}/Library/Application Support/JetBrains"; else base="${HOME}/.config/JetBrains"; fi
    for d in "${base}/${JBP_IDE}"[0-9]*/; do
        if [[ -d "${d}" ]]; then printf '%s\n' "${d%/}"; fi
    done
}

# _jbp_plugins_dir CONFIG_DIR — the plugins directory that belongs to that version.
_jbp_plugins_dir() {
    if [[ "$(detect_os)" == macos ]]; then
        printf '%s\n' "$1/plugins"
    else
        printf '%s\n' "${HOME}/.local/share/JetBrains/${1##*/}"
    fi
}

# _jbp_find PLUGINS_DIR — set JBP_DIR to the plugin directory whose jar declares JBP_ID, and JBP_VERSION to its
# <version>; return 1 when no plugin there has that id.
_jbp_find() {
    local jar xml
    for jar in "$1"/*/lib/*.jar; do
        [[ -f "${jar}" ]] || continue
        xml="$(unzip -p "${jar}" META-INF/plugin.xml 2>/dev/null)" || continue
        if [[ "${xml}" == *"<id>${JBP_ID}</id>"* ]]; then
            JBP_DIR="${jar%/lib/*}"
            JBP_VERSION="$(sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' <<<"${xml}" | sed -n 1p)"
            return 0
        fi
    done
    return 1
}

# _jbp_latest — the plugins directory of the newest installed version; fails when the IDE was never started.
_jbp_latest() {
    local cfg
    cfg="$(_jbp_config_dirs | sed -n '$p')"
    [[ -n "${cfg}" ]] || return 1
    _jbp_plugins_dir "${cfg}"
}

# _jbp_bin — the IDE's launcher: the binary inside the app bundle on macOS (Toolbox's own script only opens a window
# and returns before the command ran), Toolbox's launcher script on Linux.
_jbp_bin() {
    local app
    if [[ "$(detect_os)" == macos ]]; then
        for app in "${HOME}/Applications/${JBP_IDE}.app" "/Applications/${JBP_IDE}.app"; do
            if [[ -x "${app}/Contents/MacOS/${JBP_CMD}" ]]; then printf '%s\n' "${app}/Contents/MacOS/${JBP_CMD}"; return 0; fi
        done
    elif [[ -x "${HOME}/.local/share/JetBrains/Toolbox/scripts/${JBP_CMD}" ]]; then
        printf '%s\n' "${HOME}/.local/share/JetBrains/Toolbox/scripts/${JBP_CMD}"
        return 0
    fi
    return 1
}

_jbp_running() {
    pgrep -f "${JBP_IDE}\.app/Contents/MacOS/${JBP_CMD}|JetBrains/Toolbox/apps/(${JBP_IDE}|${JBP_CMD})" >/dev/null 2>&1
}

channel_installed() {
    local plugins
    _jbp_parse "$1" "$2" 2>/dev/null || return 1
    plugins="$(_jbp_latest)" || return 1
    _jbp_find "${plugins}"
}

channel_install() {
    local bin plugins
    _jbp_parse "$1" "$2" || return 1
    if ! bin="$(_jbp_bin)"; then
        cli_say warning "$1" "" "${JBP_IDE} is not installed - install it from JetBrains Toolbox, then run --install again"
        return 10
    fi
    if ! plugins="$(_jbp_latest)"; then
        cli_say warning "$1" "" "${JBP_IDE} was never started - start it once, then run --install again"
        return 10
    fi
    if _jbp_running; then
        cli_say warning "$1" "" "${JBP_IDE} is running - quit it, then run --install again"
        return 10
    fi
    cli_run "${bin}" installPlugins "${JBP_ID}" </dev/null || return 1
    if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then return 0; fi
    if ! _jbp_find "${plugins}"; then
        error "$1: ${JBP_IDE} finished but no plugin with id ${JBP_ID} is in ${plugins}" >&2
        return 1
    fi
}

channel_upgrade() {
    cli_say info "$1" "" "Updated by the IDE itself"
}

# channel_uninstall NAME SPEC — delete the plugin from every installed version of the IDE.
channel_uninstall() {
    local cfg plugins
    _jbp_parse "$1" "$2" || return 1
    if _jbp_running; then
        cli_say warning "$1" "" "${JBP_IDE} is running - quit it, then run --uninstall again"
        return 10
    fi
    while IFS= read -r cfg; do
        plugins="$(_jbp_plugins_dir "${cfg}")"
        while _jbp_find "${plugins}"; do
            cli_run rm -rf "${JBP_DIR:?}" || return 1
            if [[ "${MANAGE_DRY_RUN:-0}" -eq 1 ]]; then break; fi
        done
    done < <(_jbp_config_dirs)
}

channel_check() {
    local plugins
    _jbp_parse "$1" "$2" || return 1
    plugins="$(_jbp_latest)" || return 1
    _jbp_find "${plugins}" || return 1
    printf '%s (%s)\n' "${JBP_VERSION:-installed}" "${JBP_DIR}"
}
