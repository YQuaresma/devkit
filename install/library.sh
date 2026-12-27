#!/usr/bin/env bash
#
# library.sh — the command-line helpers of install/run-manifest.sh, sourced (never executed) after
# bin/functions.sh (it uses warning, error and error_abort).
#
# The command line it parses:
#   <--install | --uninstall | --upgrade | --list | -h> [--only NAME]... [--dry-run]
# A script may accept further modes by listing them (without "--", space-separated) in
# MANAGE_EXTRA_MODES before calling manage_parse_args; MANAGE_MODE then holds that name.
# The script defines usage() (printing its help and exiting with its argument) and fills
# MANAGE_ITEMS with every valid name before calling manage_parse_args. Provides:
#   manage_parse_args manage_item_valid manage_flag_given manage_selected


MANAGE_MODE=""        # install | uninstall | upgrade | list
MANAGE_ONLY=()        # names given with --only
MANAGE_DRY_RUN=0      # 1 with --dry-run
MANAGE_FLAGS=()       # script-specific flags that were given
MANAGE_ITEMS=()       # every valid name, in the order the script acts on them
MANAGE_EXTRA_MODES="" # extra modes this script accepts, e.g. "check" for --check

# manage_parse_args "EXTRA-FLAGS" ARG... — parse the shared options into MANAGE_*. EXTRA-FLAGS is
# a space-separated list of additional flags the script accepts (recorded in MANAGE_FLAGS).
# Any misuse prints the script's usage and exits 1; an unknown --only name aborts.
manage_parse_args() {
    local extra="$1" arg known
    shift
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --install|--uninstall|--upgrade|--list)
                [[ -z "${MANAGE_MODE}" ]] || usage 1
                MANAGE_MODE="${1#--}" ;;
            --only)
                [[ $# -ge 2 ]] || { warning "--only needs a name"; usage 1; }
                manage_item_valid "$2" || error_abort "Unknown name: $(printf '%q' "$2") (see --list)"
                MANAGE_ONLY+=("$2")
                shift ;;
            --dry-run) MANAGE_DRY_RUN=1 ;;
            -h|--help) usage ;;
            *)
                known=0
                for arg in ${MANAGE_EXTRA_MODES}; do
                    if [[ "$1" == "--${arg}" ]]; then
                        [[ -z "${MANAGE_MODE}" ]] || usage 1
                        MANAGE_MODE="${arg}"
                        known=2
                    fi
                done
                if [[ "${known}" -eq 0 ]]; then
                    for arg in ${extra}; do
                        if [[ "$1" == "${arg}" ]]; then known=1; fi
                    done
                fi
                if [[ "${known}" -eq 1 ]]; then
                    MANAGE_FLAGS+=("$1")
                elif [[ "${known}" -eq 0 ]]; then
                    if [[ "$1" == -* ]]; then warning "Unknown option: $(printf '%q' "$1")"; fi
                    usage 1
                fi ;;
        esac
        shift
    done
    [[ -n "${MANAGE_MODE}" ]] || usage 1
    if [[ "${MANAGE_MODE}" == list ]]; then
        if [[ ${#MANAGE_ONLY[@]} -gt 0 || "${MANAGE_DRY_RUN}" -eq 1 ]]; then usage 1; fi
    fi
    return 0
}

# manage_item_valid NAME — true if NAME is one of MANAGE_ITEMS.
manage_item_valid() {
    local item
    for item in "${MANAGE_ITEMS[@]}"; do
        if [[ "${item}" == "$1" ]]; then return 0; fi
    done
    return 1
}

# manage_flag_given FLAG — true if the script-specific FLAG was on the command line.
manage_flag_given() {
    local flag
    for flag in ${MANAGE_FLAGS[@]+"${MANAGE_FLAGS[@]}"}; do
        if [[ "${flag}" == "$1" ]]; then return 0; fi
    done
    return 1
}

# manage_selected — print the names to act on, one per line, in MANAGE_ITEMS order: all of
# them, or only those given with --only.
manage_selected() {
    local item sel
    for item in "${MANAGE_ITEMS[@]}"; do
        if [[ ${#MANAGE_ONLY[@]} -eq 0 ]]; then
            echo "${item}"
            continue
        fi
        for sel in "${MANAGE_ONLY[@]}"; do
            if [[ "${sel}" == "${item}" ]]; then echo "${item}"; break; fi
        done
    done
    return 0
}

