#!/usr/bin/env bash
# Post-deploy smoke check for the static signature page.
# Usage: smoke-site.sh <base-url> <artifact-dir>   (or set SITE_URL, SMOKE_ARTIFACT_DIR)
# <artifact-dir> is the verified build that was deployed. It must hold exactly the
# files site-manifest.sh expects. Each page, copy.js and the 404 body served for an
# unknown path must be byte for byte (sha256) the artifact's file (404.html for the
# unknown path), so stale or altered live content fails.
# SMOKE_PEOPLE_FILE: people list (default scripts/people.txt) naming the person pages to expect.
# SMOKE_HEADERS_FILE: the _headers file holding the expected CSP (default ./_headers).
# https only, except 127.0.0.1 and localhost (for the local test). No redirects followed.
set -uo pipefail

URL="${1:-${SITE_URL:-}}"
if [ -z "$URL" ]; then
    echo "usage: smoke-site.sh <base-url> <artifact-dir>   (or set SITE_URL, SMOKE_ARTIFACT_DIR)" >&2
    exit 2
fi
URL="${URL%/}"
HTTP_RE='^http://(127\.0\.0\.1|localhost)(:[0-9]{1,5})?(/[^@]*)?$'
HTTPS_RE='^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[^@\\ ]*)?$'
if [[ "$URL" == *[@\\[:space:]]* ]] || { ! [[ "$URL" =~ $HTTP_RE ]] && ! [[ "$URL" =~ $HTTPS_RE ]]; }; then
    echo "usage: smoke-site.sh https://host[:port][/path] (http only for 127.0.0.1 and localhost; no userinfo, backslash or whitespace)" >&2
    exit 2
fi
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ART="${2:-${SMOKE_ARTIFACT_DIR:-}}"
if [ -z "$ART" ]; then
    echo "usage: smoke-site.sh <base-url> <artifact-dir>   (the verified artifact is required)" >&2
    exit 2
fi
PEOPLE="${SMOKE_PEOPLE_FILE:-$SELF/people.txt}"
[ -f "$PEOPLE" ] || {
    echo "people file not found: $PEOPLE" >&2
    exit 2
}
if ! m="$(PEOPLE_FILE="$PEOPLE" bash "$SELF/site-manifest.sh" verify "$ART" 2>&1)"; then
    printf '%s\n' "$m" >&2
    echo "artifact directory $ART is not the expected file set" >&2
    exit 2
fi
HDRS="${SMOKE_HEADERS_FILE:-$ART/_headers}"
[ -f "$HDRS" ] || {
    echo "headers file not found: $HDRS" >&2
    exit 2
}
EXPECT_CSP="$(sed -n 's/^[[:space:]]*[Cc]ontent-[Ss]ecurity-[Pp]olicy:[[:space:]]*//p' "$HDRS" | head -n1 | tr -d '\r')"
[ -n "$EXPECT_CSP" ] || {
    echo "no Content-Security-Policy line in $HDRS" >&2
    exit 2
}

W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
fail=0
pass() { echo "PASS: $1"; }
bad() {
    echo "FAIL: $1"
    fail=1
}

# fetch <name> <path>: sets CODE; headers in $W/<name>.h, body in $W/<name>.b
fetch() {
    CODE="$(curl -sS --max-time 10 --connect-timeout 5 -o "$W/$1.b" -D "$W/$1.h" -w '%{http_code}' "$URL$2" 2>"$W/$1.err")" || CODE="000"
    tr -d '\r' <"$W/$1.h" >"$W/$1.hh" 2>/dev/null || : >"$W/$1.hh"
}
# hdr <name> <header-name>: prints values, one per line
hdr() { sed -n "s/^$2:[[:space:]]*//Ip" "$W/$1.hh"; }
ctype() { hdr "$1" content-type | head -n1; }
# same_bytes <name> <artifact-relative-path>: the served body is the artifact file
same_bytes() {
    local a b
    a="$(sha256sum <"$W/$1.b" | cut -d' ' -f1)"
    b="$(sha256sum <"$ART/$2" | cut -d' ' -f1)"
    [ -n "$a" ] && [ "$a" = "$b" ]
}

# slugs from the people file
SLUGS="$(grep -v '^[[:space:]]*#' "$PEOPLE" | grep -v '^[[:space:]]*$' | cut -d'|' -f1)"
[ -n "$SLUGS" ] || {
    echo "no people in $PEOPLE" >&2
    exit 2
}

fetch root /
rc="$(ctype root)"
if [ "$CODE" = 200 ] && [[ "$rc" == [Tt]ext/html* ]]; then
    pass "1 GET / is 200 text/html"
else bad "1 GET / status=$CODE content-type=${rc:-none} (want 200 text/html)"; fi

if same_bytes root index.html; then
    pass "1b / is byte for byte the verified index.html"
else bad "1b / differs from the verified artifact (sha256)"; fi

ncsp="$(hdr root content-security-policy | grep -c .)"
gotcsp="$(hdr root content-security-policy | head -n1)"
if [ "$ncsp" != 1 ]; then
    bad "2 CSP header count=$ncsp (want exactly 1)"
elif [ "$gotcsp" != "$EXPECT_CSP" ]; then
    bad "2 CSP differs from $HDRS"
else pass "2 exactly one CSP, matches $HDRS"; fi

if hdr root x-content-type-options | head -n1 | grep -qix 'nosniff'; then
    pass "3 X-Content-Type-Options nosniff on /"
else bad "3 X-Content-Type-Options: nosniff missing on /"; fi

# body_check <file> <want-signature-blocks 0|1> [noscript]: prints the first problem, or nothing.
# The scripts must be exactly /copy.js, or none at all when the third argument is noscript.
body_check() {
    python3 -I - "$1" "$2" "${3:-}" <<'PY'
import sys
from html.parser import HTMLParser
raw = open(sys.argv[1], "rb").read().decode("utf-8", "replace")
want = int(sys.argv[2])
want_scripts = [] if sys.argv[3] == "noscript" else ["/copy.js"]
errs = []
for kind in ("desktop", "mobile"):
    n = raw.count('id="signature-%s"' % kind)
    if n != want: errs.append('id="signature-%s" count=%d (want %d)' % (kind, n, want))
if raw.count('id="signature"') != 0: errs.append('stray id="signature"')
scripts = []
rich, source = [], []
class P(HTMLParser):
    def handle_starttag(s, tag, attrs):
        if tag == "button":
            for k, v in attrs:
                if k == "data-copy-target": rich.append(v)
                if k == "data-source-target": source.append(v)
        if tag == "script":
            scripts.append(dict(attrs).get("src"))
        for k, v in attrs:
            if k.lower().startswith("on"):
                errs.append("event handler attribute " + k)
            if k.lower() in ("src", "href") and v and v.strip().lower().startswith("javascript:"):
                errs.append("javascript: URL")
P().feed(raw)
want_btn = sorted("signature-" + k for k in ("desktop", "mobile")) if want else []
if sorted(rich) != want_btn: errs.append("Copy buttons=%r (want %r)" % (rich, want_btn))
if sorted(source) != want_btn: errs.append("Copy HTML code buttons=%r (want %r)" % (source, want_btn))
if scripts != want_scripts: errs.append("script tags=%r (want exactly %r)" % (scripts, want_scripts))
print(errs[0] if errs else "")
PY
}

msg="$(body_check "$W/root.b" 0)"
if [ -z "$msg" ]; then
    pass "4 /: no signature block, only the /copy.js script, no javascript: or on* handler"
else bad "4 /: $msg"; fi

n=5
for slug in $SLUGS; do
    fetch "p_$slug" "/$slug/"
    pc="$(ctype "p_$slug")"
    pn="$(hdr "p_$slug" content-security-policy | grep -c .)"
    pcsp="$(hdr "p_$slug" content-security-policy | head -n1)"
    if [ "$CODE" != 200 ] || ! [[ "$pc" == [Tt]ext/html* ]]; then
        bad "$n /$slug/ status=$CODE content-type=${pc:-none} (want 200 text/html)"
    elif [ "$pn" != 1 ] || [ "$pcsp" != "$EXPECT_CSP" ]; then
        bad "$n /$slug/ CSP count=$pn or differs from $HDRS"
    elif ! hdr "p_$slug" x-content-type-options | head -n1 | grep -qix 'nosniff'; then
        bad "$n /$slug/ nosniff missing"
    else
        msg="$(body_check "$W/p_$slug.b" 1)"
        if [ -z "$msg" ]; then
            pass "$n /$slug/ is 200 HTML, CSP, nosniff, one desktop and one mobile block with one Copy and one Copy HTML code button each, only /copy.js"
        else bad "$n /$slug/: $msg"; fi
        if same_bytes "p_$slug" "$slug/index.html"; then
            pass "$n /$slug/ is byte for byte the verified page"
        else bad "$n /$slug/ differs from the verified artifact (sha256)"; fi
    fi
    n=$((n + 1))
done

fetch js /copy.js
jc="$(ctype js)"
if [ "$CODE" = 200 ] && [[ "$jc" =~ [Jj]ava[Ss]cript|ecmascript ]] && hdr js x-content-type-options | head -n1 | grep -qix 'nosniff'; then
    pass "$n GET /copy.js is 200, javascript type, nosniff"
    if same_bytes js copy.js; then
        pass "$n /copy.js is byte for byte the verified copy.js"
    else bad "$n /copy.js differs from the verified artifact (sha256)"; fi
else bad "$n GET /copy.js status=$CODE content-type=${jc:-none} nosniff=$(hdr js x-content-type-options | head -n1)"; fi
n=$((n + 1))

# a browser must revalidate copy.js on every load, or it keeps an old copy after a deploy
if hdr js cache-control | grep -qi 'no-cache'; then
    pass "$n /copy.js Cache-Control has no-cache"
else bad "$n /copy.js Cache-Control lacks no-cache (got: $(hdr js cache-control | head -n1))"; fi
n=$((n + 1))

fetch nf /this-page-does-not-exist
if [ "$CODE" != 404 ]; then
    bad "$n unknown path status=$CODE (want 404)"
elif [ "$(hdr nf content-security-policy | grep -c .)" != 1 ] || [ "$(hdr nf content-security-policy | head -n1)" != "$EXPECT_CSP" ]; then
    bad "$n unknown path 404 CSP count or value differs from $HDRS"
elif ! hdr nf x-content-type-options | head -n1 | grep -qix 'nosniff'; then
    bad "$n unknown path 404 lacks X-Content-Type-Options: nosniff"
elif ! same_bytes nf 404.html; then
    bad "$n unknown path 404 body is not byte for byte the verified 404.html"
elif [ -n "$(body_check "$W/nf.b" 0 noscript)" ]; then
    bad "$n unknown path 404 body: $(body_check "$W/nf.b" 0 noscript)"
else pass "$n unknown path is 404 with the artifact's CSP, nosniff and 404.html body"; fi

[ "$fail" = 0 ] && echo "SMOKE OK" || echo "SMOKE FAILED"
exit "$fail"
