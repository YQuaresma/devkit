#!/usr/bin/env bash
# lib.sh — minimal test harness, sourced (never executed) by tests/test-*.sh.
# Pure bash 3.2+ (macOS /bin/bash included): no bats or other dependency.
#
# A test file sources this, defines functions named t_<what_it_checks>, and ends
# with `run_tests "$@"`. Every test runs in its own subshell inside a fresh
# sandbox: a temp dir ($TEST_TMP), HOME=$TEST_TMP/home, git isolated from the
# user's config, and $STUB_DIR first on PATH (see `stub`). Real $HOME is never
# touched.
#
# Assertions end the test with `exit 1` on mismatch, so call them directly in
# the test body (not inside $(...)). Exit 77 = skipped (see `skip`).
#
#   run CMD...              run CMD (stdin from /dev/null); sets STATUS and OUT
#                           (stdout+stderr, ANSI colors stripped)
#   run_stdin TEXT CMD...   same, with TEXT (printf %b escapes) on stdin
#   assert_status N         STATUS == N
#   assert_out_has TEXT     OUT contains TEXT (fixed string);  assert_out_lacks: it doesn't
#   assert_eq WANT GOT [label]
#   assert_exists P / assert_missing P / assert_symlink P TARGET / assert_mode P MODE
#   assert_file_is P TEXT   file content equals TEXT exactly
#   stub NAME [BODY]        PATH command NAME that logs its args and runs BODY (default: exit 0)
#   calls NAME              args of each call to a stub, one line per call
#   assert_not_called NAME
#
# Filter by test name with TEST_FILTER=<substring> (or arguments to run_tests).

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "${TESTS_DIR}/.." && pwd -P)"
BIN_DIR="${REPO_ROOT}/bin"
export REPO_ROOT BIN_DIR

STATUS=0
OUT=""

fail() {
    printf '    FAIL: %s\n' "$*" >&2
    exit 1
}

skip() {
    printf '    SKIP: %s\n' "$*"
    exit 77
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || skip "$1 is not installed"; }

strip_ansi() { sed $'s/\x1b\\[[0-9;]*m//g'; }

run() {
    OUT="$("$@" 2>&1 </dev/null | strip_ansi; exit "${PIPESTATUS[0]}")"
    STATUS=$?
}

run_stdin() {
    local text="$1"
    shift
    OUT="$(printf '%b' "${text}" | "$@" 2>&1 | strip_ansi; exit "${PIPESTATUS[1]}")"
    STATUS=$?
}

assert_status() {
    [[ "${STATUS}" == "$1" ]] || fail "exit status ${STATUS}, wanted $1. Output:"$'\n'"${OUT}"
}

assert_out_has() {
    [[ "${OUT}" == *"$1"* ]] || fail "output lacks: $1"$'\n'"--- output ---"$'\n'"${OUT}"
}

assert_out_lacks() {
    [[ "${OUT}" != *"$1"* ]] || fail "output unexpectedly has: $1"$'\n'"--- output ---"$'\n'"${OUT}"
}

# assert_out_cols FIELD... — a per-row line of run-manifest.sh holds the fields in order, whatever the column padding.
assert_out_cols() {
    local want="$*" squeezed
    squeezed="$(tr -s ' ' <<<"${OUT}")"
    [[ "${squeezed}" == *"${want}"* ]] || fail "output has no row: ${want}"$'\n'"--- output ---"$'\n'"${OUT}"
}

# assert_out_row NAME REASON — a per-row line "NAME  [VERSION  ]REASON" of run-manifest.sh is in the output.
assert_out_row() {
    [[ "${OUT}" =~ (^|[[:space:]])"$1"\ +([^[:cntrl:]]*[^[:space:]]\ +)?"$2" ]] || fail "output has no row: $1 $2"$'\n'"--- output ---"$'\n'"${OUT}"
}

assert_out_no_row() {
    [[ ! "${OUT}" =~ (^|[[:space:]])"$1"\ +([^[:cntrl:]]*[^[:space:]]\ +)?"$2" ]] || fail "output unexpectedly has row: $1 $2"$'\n'"--- output ---"$'\n'"${OUT}"
}

assert_eq() {
    [[ "$1" == "$2" ]] || fail "${3:-values differ}: wanted [$1], got [$2]"
}

assert_exists() { [[ -e "$1" || -L "$1" ]] || fail "missing: $1"; }
assert_missing() { [[ ! -e "$1" && ! -L "$1" ]] || fail "should not exist: $1"; }

assert_symlink() {
    [[ -L "$1" ]] || fail "not a symlink: $1"
    assert_eq "$2" "$(readlink "$1")" "symlink target of $1"
}

assert_mode() {
    local mode
    if [[ "$(uname -s)" == Darwin ]]; then mode="$(stat -f %Lp "$1")"; else mode="$(stat -c %a "$1")"; fi
    assert_eq "$2" "${mode}" "mode of $1"
}

assert_file_is() {
    [[ -f "$1" ]] || fail "missing file: $1"
    assert_eq "$2" "$(<"$1")" "content of $1"
}

# stub NAME [BODY] — executable $STUB_DIR/NAME: logs "$*" to $TEST_TMP/calls-NAME, then runs BODY.
stub() {
    local name="$1" body="${2:-exit 0}"
    {
        echo '#!/usr/bin/env bash'
        printf 'printf "%%s\\n" "$*" >> %q\n' "${TEST_TMP}/calls-${name}"
        printf '%s\n' "${body}"
    } > "${STUB_DIR}/${name}"
    chmod +x "${STUB_DIR}/${name}"
}

calls() { [[ -f "${TEST_TMP}/calls-$1" ]] && cat "${TEST_TMP}/calls-$1"; return 0; }

assert_not_called() {
    [[ ! -s "${TEST_TMP}/calls-$1" ]] || fail "$1 must not run, but was called:"$'\n'"$(calls "$1")"
}

# load_function FILE NAME — define function NAME in this shell, copied verbatim from FILE. For
# scripts that run main() on load and so cannot be sourced. Handles one-line functions
# (`name() { ...; }`) and multi-line ones whose closing brace is at column 0.
load_function() {
    local src
    src="$(awk -v n="$2" '
        !p && index($0, n "() {") == 1 { p = 1; print; if ($0 ~ /\}[[:space:]]*$/) exit; next }
        p { print; if ($0 ~ /^\}/) exit }' "$1")"
    [[ -n "${src}" ]] || fail "could not extract ${2}() from ${1}"
    eval "${src}"
}

# load_array FILE NAME — define the top-level array NAME=( ... ) from FILE (one line or several).
load_array() {
    local src
    src="$(awk -v n="$2" '!p && index($0, n "=(") == 1 { p = 1; print; if ($0 ~ /\)[[:space:]]*$/) exit; next } p { print; if ($0 ~ /^\)/) exit }' "$1")"
    [[ -n "${src}" ]] || fail "could not extract array ${2} from ${1}"
    eval "${src}"
}

# new_sandbox — fresh TEST_TMP/HOME/STUB_DIR and a clean environment for the test.
new_sandbox() {
    TEST_TMP="$(mktemp -d "${SANDBOX_ROOT}/t.XXXXXX")"
    TEST_TMP="$(cd "${TEST_TMP}" && pwd -P)"
    export TEST_TMP
    export HOME="${TEST_TMP}/home"
    export STUB_DIR="${TEST_TMP}/stubs"
    mkdir -p "${HOME}" "${STUB_DIR}"
    PATH="${STUB_DIR}:${PATH}"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
    unset PI_IPS PI_CHECK_CONFIG PI_CHECK_DOMAINS PI_CHECK_CONTROL_DNS PI_YT_GROUP PI_YT_DOMAINS \
          DOTFILES_UPDATE_ASSUME_YES CLI_ASSUME_YES XDG_CONFIG_HOME DEBIAN_FRONTEND
    umask 022
    cd "${TEST_TMP}" || exit 1
}

# run_tests [name-substring...] — run every t_* function (alphabetical) in its own sandbox.
run_tests() {
    local -a filters=("$@")
    [[ -n "${TEST_FILTER:-}" ]] && filters+=("${TEST_FILTER}")
    local fn f match passed=0 failed=0 skipped=0 log rc root
    local -a names=()
    while IFS= read -r fn; do
        names+=("${fn}")
    done < <(declare -F | awk '$3 ~ /^t_/ { print $3 }')

    SANDBOX_ROOT="$(mktemp -d)"
    SANDBOX_ROOT="$(cd "${SANDBOX_ROOT}" && pwd -P)"
    trap 'rm -rf "${SANDBOX_ROOT}"' EXIT
    root="${SANDBOX_ROOT}"
    for fn in "${names[@]}"; do
        match=1
        if [[ ${#filters[@]} -gt 0 ]]; then
            match=0
            for f in "${filters[@]}"; do [[ "${fn}" == *"${f}"* ]] && match=1; done
        fi
        (( match )) || continue

        log="${root}/log"
        ( new_sandbox; "${fn}" ) > "${log}" 2>&1
        rc=$?
        case "${rc}" in
            0)  passed=$((passed + 1));   printf '  ok    %s\n' "${fn#t_}" ;;
            77) skipped=$((skipped + 1)); printf '  skip  %s  (%s)\n' "${fn#t_}" "$(grep -m1 'SKIP:' "${log}" | sed 's/^ *SKIP: //')" ;;
            *)  failed=$((failed + 1));   printf '  FAIL  %s\n' "${fn#t_}"; sed 's/^/        /' "${log}"
                grep -q 'FAIL:' "${log}" || printf '        (no assertion failed: the last command in the test returned %d; end tests with an assertion)\n' "${rc}" ;;
        esac
    done
    printf '# %d passed, %d failed, %d skipped\n' "${passed}" "${failed}" "${skipped}"
    (( failed == 0 ))
}
