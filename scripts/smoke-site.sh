#!/usr/bin/env bash
# Post-deploy smoke check for the static signature page.
# Usage: smoke-site.sh <base-url>   (or set SITE_URL)
# SMOKE_HEADERS_FILE: the _headers file holding the expected CSP (default ./_headers).
# https only, except 127.0.0.1 and localhost (for the local test). No redirects followed.
set -uo pipefail

URL="${1:-${SITE_URL:-}}"
if [ -z "$URL" ]; then
  echo "usage: smoke-site.sh <base-url>   (or set SITE_URL)" >&2
  exit 2
fi
URL="${URL%/}"
HTTP_RE='^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?(/[^@]*)?$'
HTTPS_RE='^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[^@\\ ]*)?$'
if [[ "$URL" == *[@\\[:space:]]* ]] || { ! [[ "$URL" =~ $HTTP_RE ]] && ! [[ "$URL" =~ $HTTPS_RE ]]; }; then
  echo "usage: smoke-site.sh https://host[:port][/path] (http only for 127.0.0.1 and localhost; no userinfo, backslash or whitespace)" >&2
  exit 2
fi
HDRS="${SMOKE_HEADERS_FILE:-./_headers}"
[ -f "$HDRS" ] || { echo "headers file not found: $HDRS" >&2; exit 2; }
EXPECT_CSP="$(sed -n 's/^[[:space:]]*[Cc]ontent-[Ss]ecurity-[Pp]olicy:[[:space:]]*//p' "$HDRS" | head -n1 | tr -d '\r')"
[ -n "$EXPECT_CSP" ] || { echo "no Content-Security-Policy line in $HDRS" >&2; exit 2; }

W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
fail=0
pass() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; fail=1; }

# fetch <name> <path>: sets CODE; headers in $W/<name>.h, body in $W/<name>.b
fetch() {
  CODE="$(curl -sS --max-time 10 --connect-timeout 5 -o "$W/$1.b" -D "$W/$1.h" -w '%{http_code}' "$URL$2" 2>"$W/$1.err")" || CODE="000"
  tr -d '\r' <"$W/$1.h" >"$W/$1.hh" 2>/dev/null || : >"$W/$1.hh"
}
# hdr <name> <header-name>: prints values, one per line
hdr() { sed -n "s/^$2:[[:space:]]*//Ip" "$W/$1.hh"; }
ctype() { hdr "$1" content-type | head -n1; }

fetch root /
rc="$(ctype root)"
if [ "$CODE" = 200 ] && [[ "$rc" == [Tt]ext/html* ]]; then pass "1 GET / is 200 text/html"
else bad "1 GET / status=$CODE content-type=${rc:-none} (want 200 text/html)"; fi

ncsp="$(hdr root content-security-policy | grep -c .)"
gotcsp="$(hdr root content-security-policy | head -n1)"
if [ "$ncsp" != 1 ]; then bad "2 CSP header count=$ncsp (want exactly 1)"
elif [ "$gotcsp" != "$EXPECT_CSP" ]; then bad "2 CSP differs from $HDRS"
else pass "2 exactly one CSP, matches $HDRS"; fi

if hdr root x-content-type-options | head -n1 | grep -qix 'nosniff'; then pass "3 X-Content-Type-Options nosniff on /"
else bad "3 X-Content-Type-Options: nosniff missing on /"; fi

msg="$(python3 -I - "$W/root.b" <<'PY'
import sys, re
from html.parser import HTMLParser
raw = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
errs = []
n = raw.count('id="signature"')
if n != 1: errs.append('id="signature" count=%d (want 1)' % n)
scripts = []
class P(HTMLParser):
    def handle_starttag(s, tag, attrs):
        if tag == "script":
            scripts.append(dict(attrs).get("src"))
        for k, v in attrs:
            if k.lower().startswith("on"):
                errs.append("event handler attribute " + k)
            if k.lower() in ("src", "href") and v and v.strip().lower().startswith("javascript:"):
                errs.append("javascript: URL")
P().feed(raw)
if scripts != ["/copy.js"]: errs.append("script tags=%r (want exactly ['/copy.js'])" % (scripts,))
print(errs[0] if errs else "")
PY
)"
if [ -z "$msg" ]; then pass "4 body: one signature id, only /copy.js script, no javascript: or on* handler"
else bad "4 body: $msg"; fi

fetch js /copy.js
jc="$(ctype js)"
if [ "$CODE" = 200 ] && [[ "$jc" =~ [Jj]ava[Ss]cript|ecmascript ]] && hdr js x-content-type-options | head -n1 | grep -qix 'nosniff'; then
  pass "5 GET /copy.js is 200, javascript type, nosniff"
else bad "5 GET /copy.js status=$CODE content-type=${jc:-none} nosniff=$(hdr js x-content-type-options | head -n1)"; fi

fetch nf /this-page-does-not-exist
if [ "$CODE" = 404 ]; then pass "6 unknown path is 404"
else bad "6 unknown path status=$CODE (want 404)"; fi

[ "$fail" = 0 ] && echo "SMOKE OK" || echo "SMOKE FAILED"
exit "$fail"
