#!/usr/bin/env bash
# The one definition of what a built site may contain.
#   site-manifest.sh list            print the expected files, one per line
#   site-manifest.sh verify <dir>    require EXACTLY that set under <dir>
# Expected: index.html, 404.html, copy.js, _headers and <slug>/index.html for each person in
# scripts/people.txt ($PEOPLE_FILE overrides). Nothing else: no other file, no
# other directory, no symlink, no device or pipe, and <dir> itself is no symlink.
# Used by check-site.sh (CI, verify job, deploy re-check) and smoke-site.sh.
set -euo pipefail
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PEOPLE="${PEOPLE_FILE:-$SELF/people.txt}"

slugs() {
    [ -f "$PEOPLE" ] || {
        echo "FAIL: people file not found: $PEOPLE" >&2
        exit 2
    }
    local line slug n=0
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        slug="${line%%|*}"
        [[ "$slug" =~ ^[a-z0-9-]+$ ]] || {
            echo "FAIL: bad slug in $PEOPLE: $slug" >&2
            exit 2
        }
        printf '%s\n' "$slug"
        n=$((n + 1))
    done <"$PEOPLE"
    [ "$n" -gt 0 ] || {
        echo "FAIL: no people in $PEOPLE" >&2
        exit 2
    }
}

list() {
    printf '%s\n' index.html 404.html copy.js _headers
    slugs | sed 's#$#/index.html#'
}

verify() {
    local dir="$1" want_files want_dirs have bad=0 t p
    if [ -L "$dir" ] || [ ! -d "$dir" ]; then
        echo "FAIL: $dir is not a plain directory" >&2
        exit 1
    fi
    want_files="$(list | LC_ALL=C sort)"
    want_dirs="$(slugs | LC_ALL=C sort)"
    have="$(find "$dir" -mindepth 1 -printf '%y %P\n' | LC_ALL=C sort)"
    while IFS=' ' read -r t p; do
        [ -n "$t" ] || continue
        case "$t" in
            f) grep -Fxq -- "$p" <<<"$want_files" || {
                echo "FAIL: unexpected file $p"
                bad=1
            } ;;
            d) grep -Fxq -- "$p" <<<"$want_dirs" || {
                echo "FAIL: unexpected directory $p"
                bad=1
            } ;;
            *)
                echo "FAIL: $p is type '$t' (only plain files and the person directories are allowed)"
                bad=1
                ;;
        esac
    done <<<"$have"
    while IFS= read -r p; do
        grep -Fxq -- "f $p" <<<"$have" || {
            echo "FAIL: missing $p"
            bad=1
        }
    done <<<"$want_files"
    [ "$bad" = 0 ] || exit 1
    echo "OK: $dir holds exactly the $(printf '%s\n' "$want_files" | wc -l) expected files"
}

case "${1:-}" in
    list) list ;;
    verify)
        [ $# -eq 2 ] || {
            echo "usage: site-manifest.sh verify <dir>" >&2
            exit 2
        }
        verify "$2"
        ;;
    *)
        echo "usage: site-manifest.sh list | verify <dir>" >&2
        exit 2
        ;;
esac
