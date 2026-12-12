#!/usr/bin/env bash
# Build (unless SKIP_BUILD=1) and check dist/ (or $DIST). Exit non-zero on any failure.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DIST="${DIST:-$ROOT/dist}"
if [ "${SKIP_BUILD:-0}" != 1 ]; then bash "$ROOT/scripts/build-site.sh" >/dev/null; fi
exec python3 -I - "$ROOT/mobile_signature.html" "$DIST" <<'PY'
import sys, re, pathlib
from html.parser import HTMLParser
from urllib.parse import urlparse
src, dist = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
errs = []
for n in ("index.html", "copy.js", "_headers"):
    if not (dist / n).is_file():
        errs.append("missing dist/" + n)
if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)
sigb = src.read_bytes()
page = (dist / "index.html").read_bytes()

def hosts(data):
    out = set()
    class P(HTMLParser):
        def handle_starttag(s, tag, attrs):
            for k, v in attrs:
                if k in ("src", "href") and v and re.match(r"[a-z][a-z0-9+.-]*:|//", v, re.I):
                    h = urlparse(v).hostname
                    out.add(h or v)
    P().feed(data.decode("utf-8"))
    return out
allowed = hosts(sigb) | {"raw.githubusercontent.com", "chiefgyk3d.com", "links.chiefgyk3d.com"}

class Q(HTMLParser):
    def handle_starttag(s, tag, attrs):
        d = dict(attrs)
        if tag == "script" and not d.get("src"):
            errs.append("inline <script")
        for k, v in attrs:
            if k.startswith("on"):
                errs.append("event handler attribute " + k)
            if k in ("src", "href") and v:
                if v.strip().lower().startswith("javascript:"):
                    errs.append("javascript: URL")
                if re.match(r"[a-z][a-z0-9+.-]*:|//", v.strip(), re.I) and not v.lower().startswith("javascript:"):
                    h = urlparse(v.strip()).hostname
                    if h not in allowed:
                        errs.append("disallowed host %s in %s" % (h or v, k))
Q().feed(page.decode("utf-8"))

hdr = (dist / "_headers").read_text().splitlines()
if sum(1 for l in hdr if l.strip().lower().startswith("content-security-policy:")) != 1:
    errs.append("_headers must have exactly one Content-Security-Policy line")

a, b = b'<div id="signature">', b'</div><!--/signature-->'
i, j = page.find(a), page.find(b)
if i < 0 or j < 0 or page.count(a) != 1 or page.count(b) != 1:
    errs.append("signature block markers not found exactly once")
elif page[i + len(a):j] != sigb:
    errs.append("signature block differs from mobile_signature.html")

if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)
print("OK: site check passed (%d allowed hosts)" % len(allowed))
PY
