#!/usr/bin/env bash
# Checks each hand-built server signature against its mobile signature.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# SERVER_DIR lets the self-test point at a modified copy.
DIR="${SERVER_DIR:-$ROOT}"
fail=0
check() {
    local n="$1"
    shift
    if "$@"; then echo "PASS: $n"; else
        echo "FAIL: $n"
        fail=1
    fi
}
refs() { grep -Eo '(href|src)="[^"]*"' "$1"; }
# Visible text: drop style blocks and comments, split on tags, trim, drop empties.
text() {
    python3 -I -c '
import re, sys
h = open(sys.argv[1], encoding="utf-8").read()
h = re.sub(r"<style.*?</style>|<!--.*?-->", "", h, flags=re.S)
for t in re.split(r"<[^>]*>", h):
    t = " ".join(t.split())
    if t:
        print(t)
' "$1"
}
same_refs() {
    local a b
    a="$(refs "$1")"
    b="$(refs "$2")"
    [ -n "$a" ] && [ "$a" = "$b" ]
}
same_text() {
    local a b
    a="$(text "$1")"
    b="$(text "$2")"
    [ -n "$a" ] && [ "$a" = "$b" ]
}
no_newline() { [ "$(wc -l <"$1")" -eq 0 ] && ! grep -q "$(printf '\r')" "$1"; }
under_limit() { [ "$(wc -c <"$1")" -lt 4800 ]; }
no_style() { ! grep -q '<style' "$1"; }
has_bgcolor() { grep -q 'bgcolor="#' "$1"; }
# The server file must not add a bgcolor the mobile file lacks.
no_added_bgcolor() { [ "$(grep -o 'bgcolor=' "$2" | wc -l)" -le "$(grep -o 'bgcolor=' "$1" | wc -l)" ]; }

n=0
for pair in "mobile_signature.html server_signature.html" "jxstdev_mobile_signature.html jxstdev_server_signature.html"; do
    set -- $pair
    m="$ROOT/$1"
    s="$DIR/$2"
    if [ ! -f "$s" ] || [ ! -f "$m" ]; then
        echo "FAIL: $2 or $1 missing"
        fail=1
        continue
    fi
    n=$((n + 1))
    check "$2: same hrefs and img srcs in order" same_refs "$m" "$s"
    check "$2: same visible text" same_text "$m" "$s"
    check "$2: no <style" no_style "$s"
    check "$2: no newline" no_newline "$s"
    check "$2: under 4800 characters" under_limit "$s"
    if [ "$2" = "server_signature.html" ]; then
        check "$2: bgcolor present (dark card)" has_bgcolor "$s"
    else
        check "$2: adds no bgcolor the mobile file lacks" no_added_bgcolor "$m" "$s"
    fi
    check "$2: has the mobile line" grep -q 'Sent from Mobile, apologies for any typos' "$s"
done
[ "$n" -eq 2 ] || {
    echo "FAIL: expected 2 pairs, checked $n"
    fail=1
}
exit "$fail"
