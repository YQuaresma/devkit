#!/usr/bin/env bash
# Usage: sys-remove-dsstore.sh [options] [directory]
#   -r, --recursive   Search subdirectories (default: current dir only)
#   -d, --dry-run     Preview files without deleting
#   -h, --help        Show this help

set -euo pipefail

# Resolve symlinks first: ~/bin links to this file, and functions.sh sits beside the real one.
SCRIPT_PATH="${BASH_SOURCE[0]}"
while [[ -L "$SCRIPT_PATH" ]]; do
    link_dir="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
    SCRIPT_PATH="$(readlink "$SCRIPT_PATH")"
    [[ "$SCRIPT_PATH" == /* ]] || SCRIPT_PATH="$link_dir/$SCRIPT_PATH"
done
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd -P)"
source "${SCRIPT_DIR}/functions.sh"

usage() {
    printf "Usage: %s [-r] [-d] [directory]\n" "$(basename "$0")"
    printf "  -r, --recursive   Search subdirectories\n"
    printf "  -d, --dry-run     Preview without deleting\n"
    printf "  -h, --help        Show this help\n"
    exit "${1:-0}"
}

RECURSIVE=false
DRY_RUN=false
TARGET="."

while [[ $# -gt 0 ]]; do
    case "$1" in
        -r|--recursive) RECURSIVE=true ;;
        -d|--dry-run)   DRY_RUN=true ;;
        -h|--help)      usage ;;
        -*) warning "Unknown option: $1"; usage 1 ;;
        *)  TARGET="$1" ;;
    esac
    shift
done

# NUL-delimited enumeration: a directory name may contain newlines, which a
# line-based read would split into arbitrary paths that `rm -f` then deletes.
# (No `mapfile -d` — macOS ships bash 3.2.) The basename check is defence in
# depth: only a file literally named .DS_Store is ever listed or removed.
find_args=("$TARGET")
$RECURSIVE || find_args+=(-maxdepth 1)
files=()
while IFS= read -r -d '' f; do
    [[ "${f##*/}" == ".DS_Store" ]] || continue
    files+=("$f")
done < <(find "${find_args[@]}" -name ".DS_Store" -type f -print0)

if [[ ${#files[@]} -eq 0 ]]; then
    success "No .DS_Store files found in ${TARGET}"
    exit 0
fi

info "Found ${#files[@]} .DS_Store file(s) in ${TARGET}:"
for f in "${files[@]}"; do
    printf "  %s\n" "$f"
done

if $DRY_RUN; then
    warning "Dry run — no files deleted."
    exit 0
fi

if confirm "Delete ${#files[@]} .DS_Store file(s)?"; then
    printf '%s\0' "${files[@]}" | xargs -0 rm -f --
    success "Removed ${#files[@]} .DS_Store file(s)."
else
    warning "Aborted — no files deleted."
fi
