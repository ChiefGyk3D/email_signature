#!/usr/bin/env bash
# Generate a server signature from a mobile signature file.
# Removes line breaks and the whitespace between tags; text content is untouched.
# Usage: scripts/make-server-signature.sh MOBILE.html SERVER.html
# Refuses output over 4800 characters (Exchange rule limit is 5000).
set -euo pipefail
limit=4800
if [ "$#" -ne 2 ]; then
    echo "usage: $0 MOBILE.html SERVER.html" >&2
    exit 2
fi
in="$1"
out="$2"
[ -f "$in" ] || {
    echo "error: $in not found" >&2
    exit 1
}
html="$(tr -d '\r\n' <"$in" | sed -E 's/>[[:space:]]+</></g')"
len="${#html}"
if [ "$len" -gt "$limit" ]; then
    echo "error: result is $len characters, limit is $limit (Exchange allows 5000); not writing $out" >&2
    exit 1
fi
printf '%s' "$html" >"$out"
echo "wrote $out: $len characters (limit $limit)" >&2
