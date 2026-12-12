#!/usr/bin/env bash
# Build (unless SKIP_BUILD=1) and check dist/ (or $DIST). Exit non-zero on any failure.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DIST="${DIST:-$ROOT/dist}"
PEOPLE="${PEOPLE_FILE:-$ROOT/scripts/people.txt}"
if [ "${SKIP_BUILD:-0}" != 1 ]; then bash "$ROOT/scripts/build-site.sh" >/dev/null; fi
# Exactly the expected files, nothing else (one definition: site-manifest.sh).
if ! m="$(PEOPLE_FILE="$PEOPLE" bash "$ROOT/scripts/site-manifest.sh" verify "$DIST" 2>&1)"; then
  printf '%s\n' "$m"
  exit 1
fi
exec python3 -I - "$ROOT" "$DIST" "$PEOPLE" <<'PY'
import sys, re, pathlib
from html.parser import HTMLParser
from urllib.parse import urlparse
root, dist, people_file = (pathlib.Path(a) for a in sys.argv[1:4])
errs, notes = [], []
people = []
for line in people_file.read_text().splitlines():
    if line.strip() and not line.lstrip().startswith("#"):
        f = line.split("|")
        people.append((f[0], f[2], f[3]))
if not people:
    errs.append("no people in " + str(people_file))

for n in ["index.html", "copy.js", "_headers"] + [s + "/index.html" for s, _, _ in people]:
    if not (dist / n).is_file():
        errs.append("missing dist/" + n)
if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)

hdr = (dist / "_headers").read_text().splitlines()
csp_lines = [l for l in hdr if l.strip().lower().startswith("content-security-policy:")]
if len(csp_lines) != 1:
    errs.append("_headers must have exactly one Content-Security-Policy line")
csp = csp_lines[0] if csp_lines else ""
style_ok = "style-src 'unsafe-inline'" in csp

def hosts(data):
    out = set()
    class P(HTMLParser):
        def handle_starttag(s, tag, attrs):
            for k, v in attrs:
                if k in ("src", "href") and v and re.match(r"[a-z][a-z0-9+.-]*:|//", v, re.I):
                    out.add(urlparse(v).hostname or v)
    P().feed(data.decode("utf-8"))
    return out

allowed = {"raw.githubusercontent.com", "github.com"}
sources = {}
for slug, d, m in people:
    for kind, name in (("desktop", d), ("mobile", m)):
        p = root / name
        if not p.is_file():
            errs.append("missing source file " + name); continue
        data = p.read_bytes()
        sources[(slug, kind)] = data
        allowed |= hosts(data)
        low = data.lower()
        if b"<script" in low:
            errs.append("source %s contains a <script>" % name)
        if b"<style" in low:
            if style_ok:
                notes.append("%s has a <style> block (allowed by CSP; Outlook mobile may strip it)" % name)
            else:
                errs.append("source %s has a <style> block and the CSP does not allow it" % name)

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
                elif re.match(r"[a-z][a-z0-9+.-]*:|//", v.strip(), re.I):
                    h = urlparse(v.strip()).hostname
                    if h not in allowed:
                        errs.append("disallowed host %s in %s" % (h or v, k))

pages = {"index.html": (dist / "index.html").read_bytes()}
for slug, _, _ in people:
    pages[slug + "/index.html"] = (dist / slug / "index.html").read_bytes()
for name, page in pages.items():
    q = Q(); q.feed(page.decode("utf-8"))
    if page.count(b'<script') != 1 or page.count(b'<script src="/copy.js" defer></script>') != 1:
        errs.append("%s: want exactly the one /copy.js script" % name)

if b'id="signature-' in pages["index.html"]:
    errs.append("landing page must not hold a signature block")
for slug, _, _ in people:
    page = pages[slug + "/index.html"]
    if ('href="/%s/"' % slug).encode() not in pages["index.html"]:
        errs.append("landing page does not link to /%s/" % slug)
    for kind in ("desktop", "mobile"):
        a = ('<div id="signature-%s">' % kind).encode()
        b = ('</div><!--/signature-%s-->' % kind).encode()
        i, j = page.find(a), page.find(b)
        if i < 0 or j < 0 or page.count(a) != 1 or page.count(b) != 1 or j < i:
            errs.append("%s: signature-%s markers not found exactly once" % (slug, kind))
        elif (slug, kind) in sources and page[i + len(a):j] != sources[(slug, kind)]:
            errs.append("%s: signature-%s differs from its source file" % (slug, kind))
        if ('data-copy-target="signature-%s"' % kind).encode() not in page:
            errs.append("%s: no copy button for signature-%s" % (slug, kind))

for n in notes:
    print("NOTE: " + n)
if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)
print("OK: site check passed (%d pages, %d allowed hosts)" % (len(pages), len(allowed)))
PY
