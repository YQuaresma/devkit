#!/usr/bin/env bash
# Usage: tests/run.sh [--debian] [-h|--help] [file-substring...]
#   Runs every tests/test-*.sh (in parallel, output printed per file in order) and prints a
#   total. Exit status is 1 if any test fails or any file crashes.
#   --debian         Run the whole suite inside a debian:bookworm Docker container, as a normal
#                    user, so the Debian-only tests run for real on a GNU userland
#                    (needs a running Docker daemon; installs git, jq, sqlite3, shellcheck,
#                    dig, gpg first, ~30s). Other arguments are passed through.
#   -h, --help       Show this help
#   file-substring   Only run test files whose name contains it (e.g. "pi-" or "symlinks")
# Environment:
#   TEST_DEBIAN_IMAGE  image for --debian (default: debian:bookworm)
#   TEST_BASH        interpreter for the test files (default: bash). On macOS,
#                    TEST_BASH=/bin/bash runs everything under the system bash 3.2.
#   TEST_FILTER      only run tests whose function name contains this text.
# Single file: bash tests/test-functions.sh [test-name-substring...]

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BASH_BIN="${TEST_BASH:-bash}"
DEBIAN=false
FILTERS=()
PASSTHROUGH=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debian) DEBIAN=true ;;
        -h|--help) sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) echo "Unknown option: $1" >&2; exit 2 ;;
        *) FILTERS+=("$1"); PASSTHROUGH+=("$1") ;;
    esac
    shift
done

# --debian: re-run this script inside a Debian container, as an unprivileged user (root would
# hide permission checks), with the repo mounted read-only.
if ${DEBIAN}; then
    if ! command -v docker &>/dev/null || ! docker info &>/dev/null; then
        echo "--debian needs a running Docker daemon." >&2
        exit 2
    fi
    inner_args=""
    if [[ ${#PASSTHROUGH[@]} -gt 0 ]]; then inner_args="$(printf '%q ' "${PASSTHROUGH[@]}")"; fi
    exec docker run --rm -v "$(cd "${TESTS_DIR}/.." && pwd -P):/repo:ro" "${TEST_DEBIAN_IMAGE:-debian:bookworm}" bash -c '
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq >/dev/null
        apt-get install -y -qq --no-install-recommends git jq sqlite3 curl gnupg dnsutils shellcheck python3 \
            ca-certificates sudo procps file xz-utils >/dev/null
        # gitleaks for the pre-commit tests: the release binary (bookworm'"'"'s apt package predates `gitleaks git`)
        gl_tag="$(curl -fsSLI -o /dev/null -w "%{url_effective}" https://github.com/gitleaks/gitleaks/releases/latest)"
        gl_tag="${gl_tag##*/}"
        gl_arch="$(dpkg --print-architecture)"; [[ "${gl_arch}" == amd64 ]] && gl_arch=x64
        curl -fsSL "https://github.com/gitleaks/gitleaks/releases/download/${gl_tag}/gitleaks_${gl_tag#v}_linux_${gl_arch}.tar.gz" \
            | tar -xzf - -C /usr/local/bin gitleaks
        useradd -m tester
        su -s /bin/bash tester -c "cd /repo && bash tests/run.sh '"${inner_args}"'"
    '
fi

files=()
for f in "${TESTS_DIR}"/test-*.sh; do
    if [[ ${#FILTERS[@]} -eq 0 ]]; then
        files+=("${f}")
        continue
    fi
    for pat in "${FILTERS[@]}"; do
        [[ "$(basename "${f}")" == *"${pat}"* ]] && { files+=("${f}"); break; }
    done
done
if [[ ${#files[@]} -eq 0 ]]; then
    echo "No test files match: ${FILTERS[*]}" >&2
    exit 2
fi

out_dir="$(mktemp -d)"
trap 'rm -rf "${out_dir}"' EXIT

pids=()
for i in "${!files[@]}"; do
    "${BASH_BIN}" "${files[i]}" > "${out_dir}/${i}.out" 2>&1 &
    pids+=("$!")
done

total_pass=0; total_fail=0; total_skip=0; crashed=0
for i in "${!files[@]}"; do
    rc=0
    wait "${pids[i]}" || rc=$?
    printf '\n== %s\n' "$(basename "${files[i]}")"
    cat "${out_dir}/${i}.out"
    summary="$(grep '^# [0-9]* passed' "${out_dir}/${i}.out" | tail -1)"
    if [[ -z "${summary}" ]]; then
        echo "  CRASH: no result line (exit ${rc})"
        crashed=$((crashed + 1))
        continue
    fi
    read -r _ p _ f _ s _ <<< "${summary//,/}"
    total_pass=$((total_pass + p)); total_fail=$((total_fail + f)); total_skip=$((total_skip + s))
done


printf '\n%d passed, %d failed, %d skipped' "${total_pass}" "${total_fail}" "${total_skip}"
(( crashed )) && printf ', %d file(s) crashed' "${crashed}"
printf '\n'


(( total_fail == 0 && crashed == 0 ))
