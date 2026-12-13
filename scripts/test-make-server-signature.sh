#!/usr/bin/env bash
# Tests make-server-signature.sh on synthetic input, including a refusal case.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GEN="$ROOT/scripts/make-server-signature.sh"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
fail=0
check() { # name, command...
    local n="$1"
    shift
    if "$@"; then echo "PASS: $n"; else
        echo "FAIL: $n"
        fail=1
    fi
}
no_newline() { [ "$(wc -l <"$1")" -eq 0 ] && ! grep -q "$(printf '\r')" "$1"; }
no_gap() { ! grep -Eq '>[[:space:]]+<' "$1"; }
under_limit() { [ "$(wc -c <"$1")" -lt 4800 ]; }
no_style() { ! grep -q '<style' "$1"; }
refs() { grep -Eo '(href|src)="[^"]*"' "$1"; }
same_refs() {
    local a b
    a="$(refs "$1")"
    b="$(refs "$2")"
    [ -n "$a" ] && [ "$a" = "$b" ]
}

cat >"$W/mobile.html" <<'HTML'
<table bgcolor="#0F0F0F" width="600">
  <tr>
    <td bgcolor="#0F0F0F">
      <img src="https://example.com/a.png" alt="A  b" width="60" />
      <p style="margin: 0;">Sent from Mobile, apologies for any typos</p>
      <div><a href="https://example.com/1"><img src="https://example.com/i1.png" alt="One" /></a><a href="https://example.com/2"><img src="https://example.com/i2.png" alt="Two" /></a></div>
    </td>
  </tr>
</table>
HTML
"$GEN" "$W/mobile.html" "$W/server.html" 2>/dev/null
check "generator exits 0" test $? -eq 0
check "no newline in output" no_newline "$W/server.html"
check "no '>  <' gap" no_gap "$W/server.html"
check "length under 4800" under_limit "$W/server.html"
check "no <style element" no_style "$W/server.html"
check "hrefs and img srcs kept in order" same_refs "$W/mobile.html" "$W/server.html"
check "text content kept" grep -q 'Sent from Mobile, apologies for any typos' "$W/server.html"
check "text spacing kept" grep -q 'alt="A  b"' "$W/server.html"

# oversize input must be refused and must not write the output file
{
    printf '<p>'
    head -c 5000 /dev/zero | tr '\000' x
    printf '</p>\n'
} >"$W/big.html"
"$GEN" "$W/big.html" "$W/big-out.html" >/dev/null 2>"$W/err"
rc=$?
check "oversize input refused (non-zero)" test "$rc" -ne 0
check "refusal says limit" grep -q 'limit is 4800' "$W/err"
check "refusal writes no file" test ! -e "$W/big-out.html"

exit "$fail"
