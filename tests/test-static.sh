#!/usr/bin/env bash
# Repo-wide checks over every shell script: they parse, lint clean, are executable, keep to
# the bash 3.2 subset macOS ships (initialise.sh runs on a fresh Mac with only the system bash), reference
# only scripts that exist.
# Channel scripts are sourced by run-manifest.sh (it sources functions.sh) and are documented in install/channels/README.md.
# Run: bash tests/test-static.sh [name-substring...]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# all_scripts — every shell script this repo ships or tests, as repo-relative paths.
all_scripts() {
    ( cd "${REPO_ROOT}" && ls bin/*.sh install/*.sh install/channels/*.sh tests/*.sh )
}

# scan_scripts — all_scripts minus this file, whose own patterns would match themselves.
scan_scripts() { all_scripts | grep -vx 'tests/test-static.sh'; }

# code_lines REL_PATH — "REL_PATH:line:text" for every non-comment line (path relative to the repo root).
code_lines() { ( cd "${REPO_ROOT}" && grep -n '' "$1" | grep -vE '^[0-9]+:[[:space:]]*#' | sed "s|^|$1:|" ); }

t_every_script_parses() {
    local f bad=""
    while IFS= read -r f; do
        bash -n "${REPO_ROOT}/${f}" 2>/dev/null || bad+=" ${f}"
    done < <(all_scripts)
    assert_eq "" "${bad}" "scripts with syntax errors"
}

t_shellcheck_reports_no_warnings() {
    need_cmd shellcheck
    local out
    # SC2088: the "~/.devkit" in user-facing messages is display text, never expanded.
    out="$(cd "${REPO_ROOT}" && all_scripts | xargs shellcheck -x -S warning -e SC2088 -e SC2120 2>&1)" || fail "shellcheck:"$'\n'"${out}"
}

t_every_script_has_the_env_bash_shebang_and_is_executable() {
    local f first bad=""
    while IFS= read -r f; do
        first="$(head -1 "${REPO_ROOT}/${f}")"
        [[ "${first}" == '#!/usr/bin/env bash' ]] || bad+=" ${f}(shebang: ${first})"
        [[ -x "${REPO_ROOT}/${f}" ]] || bad+=" ${f}(not executable)"
    done < <(all_scripts)
    assert_eq "" "${bad}"
}

t_nothing_needs_bash_newer_than_3_2() {
    # mapfile/readarray (4.0), associative arrays (4.0), case-conversion expansions (4.0), |& (4.0).
    local hits=""
    local f
    while IFS= read -r f; do
        hits+="$(code_lines "${f}" | grep -E 'mapfile|readarray|declare -A|typeset -A|\$\{[A-Za-z_0-9]+(\^\^|,,|\^|,)\}|\|&' || true)"
    done < <(scan_scripts)
    assert_eq "" "${hits}" "bash 4+ constructs"
}

t_every_script_sources_functions_sh_by_a_path_that_resolves() {
    local f src line dir bad=""
    while IFS= read -r f; do
        [[ "${f}" == install/channels/* || "${f}" == bin/functions.sh || "${f}" == install/initialise.sh || "${f}" == install/library.sh || "${f}" == tests/* ]] && continue
        line="$(code_lines "${f}" | grep -E ':[0-9]+:[[:space:]]*source .*functions\.sh' | head -1)"
        [[ -n "${line}" ]] || { bad+=" ${f}(does not source functions.sh)"; continue; }
        dir="$(dirname "${REPO_ROOT}/${f}")"
        case "${line}" in
            *'${SCRIPT_DIR}/functions.sh'*)                    src="${dir}/functions.sh" ;;
            *'${SCRIPT_DIR}/../bin/functions.sh'*)             src="${dir}/../bin/functions.sh" ;;
            *) bad+=" ${f}(unrecognised source path: ${line##*:})"; continue ;;
        esac
        [[ -f "${src}" ]] || bad+=" ${f}(${src} missing)"
    done < <(all_scripts)
    assert_eq "" "${bad}"
}

t_scripts_referenced_by_other_scripts_exist() {
    local f ref rel dir bad=""
    while IFS= read -r f; do
        dir="$(dirname "${REPO_ROOT}/${f}")"
        while IFS= read -r ref; do
            [[ -n "${ref}" ]] || continue
            rel="${ref#*/}"
            [[ -f "${dir}/${rel}" ]] || bad+=" ${f}->${rel}"
        done < <(code_lines "${f}" | grep -oE '\$\{?SCRIPT_DIR\}?/[A-Za-z0-9_./-]+\.sh')
    done < <(scan_scripts)
    assert_eq "" "${bad}" "references to scripts that do not exist"
}

t_no_script_hardcodes_a_home_directory() {
    local hits="" f
    while IFS= read -r f; do
        [[ "${f}" == tests/* ]] && continue
        hits+="$(code_lines "${f}" | grep -E '(^|[ "=:(])/(Users|home)/[A-Za-z]' || true)"
    done < <(scan_scripts)
    assert_eq "" "${hits}" "hardcoded home paths (use \$HOME / the script's own location)"
}

# gui_names OS — the app names of install/OS.gui.manifest normalized for comparison with the README:
# lowercase, letters and digits only ("jetbrains-toolbox" -> "jetbrainstoolbox"), plus the two names the
# README spells differently (VS Code, Helium Browser).
gui_names() {
    sed -e '/^#/d' -e '/^$/d' -e 's/|.*//' "${REPO_ROOT}/install/$1.gui.manifest" | tr -cd 'a-z0-9\n' \
        | sed -e 's/^visualstudiocode$/vscode/' -e 's/^heliumbrowser$/helium/' | sort
}

t_the_readme_app_table_lists_exactly_the_apps_of_both_gui_manifests() {
    local rows readme_mac readme_deb mac deb
    rows="$(awk -F'|' '
        /^\| Name \| macOS .*\| Debian .*\|$/ { t = 1; next }
        t && /^\|---/ { next }
        t && /^\|/ { n = $2; gsub(/[^A-Za-z0-9]/, "", n); print tolower(n) "|" ($3 !~ /^ *— *$/) "|" ($4 !~ /^ *— *$/); next }
        t { exit }' "${REPO_ROOT}/README.md" | sed 's/^heliumbrowser|/helium|/')"
    [[ -n "${rows}" ]] || fail "could not find the '| Name | macOS (…) | Debian (…) |' table in README.md"
    readme_mac="$(printf '%s\n' "${rows}" | awk -F'|' '$2 == 1 { print $1 }' | sort)"
    readme_deb="$(printf '%s\n' "${rows}" | awk -F'|' '$3 == 1 { print $1 }' | sort)"
    mac="$(gui_names macos)"
    deb="$(gui_names debian)"
    [[ -n "${mac}" && -n "${deb}" ]] || fail "could not read macos.gui.manifest / debian.gui.manifest"
    assert_eq "${mac}" "${readme_mac}" "README macOS column vs macos.gui.manifest (diff: $(diff <(echo "${mac}") <(echo "${readme_mac}") | tr '\n' ' '))"
    assert_eq "${deb}" "${readme_deb}" "README Debian column vs debian.gui.manifest (diff: $(diff <(echo "${deb}") <(echo "${readme_deb}") | tr '\n' ' '))"
}

# cli_names OS — the tool names of install/OS.cli.manifest normalized like gui_names, plus the two names the README
# spells differently (".NET SDK", "Go").
cli_names() {
    sed -e '/^#/d' -e '/^$/d' -e 's/|.*//' "${REPO_ROOT}/install/$1.cli.manifest" | tr -cd 'a-z0-9\n' \
        | sed -e 's/^dotnetcore$/netsdk/' -e 's/^golang$/go/' | sort
}

t_the_readme_cli_table_lists_exactly_the_tools_of_both_cli_manifests() {
    local rows readme_mac readme_deb mac deb
    rows="$(awk -F'|' '
        /^\| Tool \| macOS .*\| Debian .*\|$/ { t = 1; next }
        t && /^\|---/ { next }
        t && /^\|/ { n = $2; gsub(/[^A-Za-z0-9]/, "", n); print tolower(n) "|" ($3 !~ /^ *— *$/) "|" ($4 !~ /^ *— *$/); next }
        t { exit }' "${REPO_ROOT}/README.md")"
    [[ -n "${rows}" ]] || fail "could not find the '| Tool | macOS (…) | Debian (…) |' table in README.md"
    readme_mac="$(printf '%s\n' "${rows}" | awk -F'|' '$2 == 1 { print $1 }' | sort)"
    readme_deb="$(printf '%s\n' "${rows}" | awk -F'|' '$3 == 1 { print $1 }' | sort)"
    mac="$(cli_names macos)"
    deb="$(cli_names debian)"
    assert_eq "${mac}" "${readme_mac}" "README macOS column vs macos.cli.manifest (diff: $(diff <(echo "${mac}") <(echo "${readme_mac}") | tr '\n' ' '))"
    assert_eq "${deb}" "${readme_deb}" "README Debian column vs debian.cli.manifest (diff: $(diff <(echo "${deb}") <(echo "${readme_deb}") | tr '\n' ' '))"
}

# The asdf and nodejs pins of initialise.sh (it runs before the repo exists, so it cannot read the manifests) must be the
# manifests' pins, or the bootstrap would install a different asdf or Node plugin than run-manifest.sh keeps.
t_initialise_pins_the_same_asdf_and_nodejs_plugin_as_the_manifests() {
    local init="${REPO_ROOT}/install/initialise.sh" row want got
    row="$(grep '^asdf|github-release|' "${REPO_ROOT}/install/debian.cli.manifest")"
    for want in "tag=$(sed -n 's/^ASDF_TAG="\(.*\)"/\1/p' "${init}")" \
                "sha256-amd64=$(sed -n 's/^ASDF_SHA256_AMD64="\(.*\)"/\1/p' "${init}")" \
                "sha256-arm64=$(sed -n 's/^ASDF_SHA256_ARM64="\(.*\)"/\1/p' "${init}")"; do
        [[ "${row}" == *";${want}"* && "${want}" != *= && "${want}" != tag=v ]] || fail "initialise.sh pin ${want} is not in the debian asdf row"
    done
    want="repo=$(sed -n 's/^ASDF_NODEJS_REPO="\(.*\)"/\1/p' "${init}");ref=$(sed -n 's/^ASDF_NODEJS_REF="\(.*\)"/\1/p' "${init}")"
    for got in macos debian; do
        grep -q "^nodejs|asdf|nodejs;${want}\$" "${REPO_ROOT}/install/${got}.cli.manifest" || fail "initialise.sh nodejs plugin pin differs from ${got}.cli.manifest"
    done
}

t_every_script_is_documented() {
    local f name bad=""
    while IFS= read -r f; do
        name="$(basename "${f}")"
        case "${f}" in tests/*|install/channels/*|bin/functions.sh) continue ;; esac
        grep -qF "${name}" "${REPO_ROOT}/README.md" "${REPO_ROOT}/AGENTS.md" || bad+=" ${name}"
    done < <(all_scripts)
    assert_eq "" "${bad}" "scripts mentioned in neither README.md nor AGENTS.md"
}

# manifest_problems — one line per violation in the four manifests install/{macos,debian}.{cli,gui}.manifest
# (format: install/channels/README.md). Channel files starting with "_" are helpers, not channels,
# so none of them is a valid channel name.
manifest_problems() {
    local side manifest line seps name channel spec seen
    for side in macos.cli debian.cli macos.gui debian.gui; do
        manifest="${REPO_ROOT}/install/${side}.manifest"
        [[ -r "${manifest}" ]] || { printf '%s: manifest missing\n' "${side}"; continue; }
        seen=$'\n'
        while IFS= read -r line || [[ -n "${line}" ]]; do
            case "${line}" in ""|"#"*) continue ;; esac
            seps="${line//[^|]/}"
            IFS='|' read -r name channel spec <<<"${line}"
            if [[ ${#seps} -ne 2 ]]; then
                printf '%s: %s: not exactly 3 fields\n' "${side}" "${name:-${line}}"
                continue
            fi
            case "${seen}" in
                *$'\n'"${name}"$'\n'*) printf '%s: %s: appears twice\n' "${side}" "${name}" ;;
            esac
            seen+="${name}"$'\n'
            case "${channel}" in
                system) ;;
                brew|apt|npm|asdf|uv|github-release|download-zip|vendor-script|git-clone|app-tarball|jetbrains-plugin|symlinks|login-shell)
                    [[ -f "${REPO_ROOT}/install/channels/${channel}.sh" ]] \
                        || printf '%s: %s: no install/channels/%s.sh\n' "${side}" "${name}" "${channel}" ;;
                *) printf '%s: %s: unknown channel: %s\n' "${side}" "${name}" "${channel}"; continue ;;
            esac
            if [[ "${channel}" == npm ]]; then
                case "${spec%%;*}" in
                    "") printf '%s: %s: npm row has no explicit package name\n' "${side}" "${name}" ;;
                    gh|asdf|uv|azure-cli) printf '%s: %s: npm package name is a known squatting trap: %s\n' "${side}" "${name}" "${spec%%;*}" ;;
                esac
            fi
        done <"${manifest}"
    done
    # Parity is by tool, not by version or channel: both OSes install the same set of tools, except the Debian build
    # toolchain rows (macOS has no apt packages to match).
    diff <(manifest_names macos.cli) <(manifest_names debian.cli | grep -vxE 'build-essential|ca-certificates|software-properties-common') | sed -n 's/^< \(.*\)/debian.cli.manifest lacks: \1/p; s/^> \(.*\)/macos.cli.manifest lacks: \1/p'
    # The Debian GUI manifest is a subset of the macOS one (same row names; Debian has no counterpart for some apps),
    # except docker-engine (the macOS docker-desktop cask bundles its engine) and flameshot/solaar (no macOS row: disabled cask, Linux-only).
    comm -13 <(manifest_names macos.gui) <(manifest_names debian.gui | grep -vxE 'docker-engine|flameshot|solaar') | sed 's/^/debian.gui.manifest has an app macos.gui.manifest lacks: /'
    return 0
}

# manifest_names OS — the tool names of install/OS.manifest, sorted.
manifest_names() {
    sed -e '/^#/d' -e '/^$/d' -e 's/|.*//' "${REPO_ROOT}/install/$1.manifest" | LC_ALL=C sort
}

t_the_cli_manifests_are_well_formed_have_the_same_tools_and_every_channel_has_a_script() {
    assert_exists "${REPO_ROOT}/install/macos.cli.manifest"
    assert_exists "${REPO_ROOT}/install/debian.cli.manifest"
    local problems
    problems="$(manifest_problems)"
    assert_eq "" "${problems}" "manifest problems"
}

run_tests "$@"
