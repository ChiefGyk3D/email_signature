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

URL_ANY = re.compile(r"^[a-z][a-z0-9+.-]*:|^//|\\", re.I)
HTTPS = re.compile(r"^https://([a-z0-9.-]+)(?::443)?(?:[/?#].*)?$", re.I)
BAD_SCHEME = re.compile(r"^(javascript|data|vbscript):", re.I)
CTRL = re.compile(r"[\x00-\x20\x7f]")

# The reviewed host list is the only authority. A host found in a source file is
# never added to it, so a source edit cannot approve its own host.
allowed = set()
ah = root / "scripts" / "allowed-hosts.txt"
if not ah.is_file():
    errs.append("missing scripts/allowed-hosts.txt")
else:
    for l in ah.read_text().splitlines():
        l = l.strip().lower()
        if l and not l.startswith("#"):
            allowed.add(l)
    if not allowed:
        errs.append("scripts/allowed-hosts.txt lists no host")

def url_problem(k, v, relative_ok):
    """Why this src/href value is not acceptable, or None."""
    squeezed = CTRL.sub("", v)
    if BAD_SCHEME.match(squeezed):
        return "%s URL with a %s scheme" % (k, squeezed.split(":", 1)[0].lower())
    if squeezed != v.strip():
        return "%s URL with whitespace or control characters" % k
    v = v.strip()
    if URL_ANY.match(v):
        m = HTTPS.match(v)
        if not m:
            return "%s URL %s is not a plain https URL" % (k, v[:60])
        if m.group(1).lower() not in allowed:
            return "disallowed host %s in %s" % (m.group(1).lower(), k)
        return None
    return None if relative_ok else "%s URL %s is not an https URL" % (k, v[:60])

# Elements and attributes a source signature may use. Everything else fails.
OK_TAGS = set("table thead tbody tfoot tr td th div span p a img br hr strong b em i ul ol li h1 h2 h3 h4 style".split())
OK_ATTRS = set("style class href src alt width height role border cellpadding cellspacing valign align bgcolor target rel title".split())
STYLE_BAD = re.compile(r"image-set\s*\(|cross-fade\s*\(|element\s*\(|expression\s*\(|behaviou?r|-moz-binding|javascript:|vbscript:|\bsrc\s*\(", re.I)

def style_problem(text):
    # No CSS escapes, no at-rules and no comments: with those a token can be
    # spelled so that a browser reads something other than what a regex saw.
    if "\\" in text:
        return "style holds a CSS escape (backslash)"
    # @media is the one at-rule the sources use (it cannot load anything); any
    # other @ (@import, @font-face, @namespace, ...) fails.
    if re.search(r"@(?!media\b)", text, re.I):
        return "style holds an at-rule other than @media"
    # A comment is allowed only between rules (after start, { } or ;) and only as
    # plain words. It is removed before anything else is looked at, and any /*
    # left over (inside a token, a value or a url) fails.
    text = re.sub(r"(^|[{};])(\s*)/\*[A-Za-z0-9 ,._-]*\*/", r"\1\2", text)
    if "/*" in text:
        return "style holds a CSS comment inside a rule or with other than plain words"
    if STYLE_BAD.search(text):
        return "style holds image-set, cross-fade, element, expression, behavior, -moz-binding or a script URL"
    # Every url() token and every quoted string that looks like a URL is a URL.
    urls = re.findall(r"url\(\s*['\"]?([^'\")]*)", text, re.I)
    for dq, sq in re.findall(r"\"([^\"]*)\"|'([^']*)'", text):
        q = dq or sq
        if re.match(r"\s*[a-z][a-z0-9+.-]*:|\s*//", q, re.I):
            urls.append(q)
    for u in urls:
        p = url_problem("css url", u, False)
        if p:
            return p
    return None

class Allow(HTMLParser):
    def __init__(s, name):
        super().__init__(convert_charrefs=True)
        s.name, s.in_style, s.parsed = name, False, 0
    def bad(s, msg):
        errs.append("%s: %s" % (s.name, msg))
    def handle_starttag(s, tag, attrs):
        s.parsed += 1
        if tag not in OK_TAGS:
            s.bad("element <%s> is not allowed" % tag)
        s.in_style = tag == "style"
        for k, v in attrs:
            k = k.lower()
            if k.startswith("on") or k not in OK_ATTRS:
                s.bad("attribute %s on <%s> is not allowed" % (k, tag))
                continue
            v = v or ""
            if BAD_SCHEME.match(CTRL.sub("", v)):
                s.bad("attribute %s holds a script or data URL" % k)
            elif k in ("src", "href"):
                p = url_problem(k, v, False)
                if p:
                    s.bad(p)
            elif k == "style":
                p = style_problem(v)
                if p:
                    s.bad(p)
    def handle_startendtag(s, tag, attrs):
        s.handle_starttag(tag, attrs)
        s.in_style = False
    def handle_endtag(s, tag):
        s.parsed += 1
        if tag == "style":
            s.in_style = False
    def handle_data(s, data):
        if "<" in data:
            s.bad("text holds an unparsed '<' (unclosed tag at the end of the input?)")
        if s.in_style:
            p = style_problem(data)
            if p:
                s.bad(p)
    def handle_comment(s, data):
        s.parsed += 1
        if "<" in data or "[if" in data.lower() or "]>" in data:
            s.bad("comment holds markup or a conditional block")
    def handle_decl(s, decl):
        s.parsed += 1
        s.bad("declaration <!%s> is not allowed" % decl[:20])
    def handle_pi(s, data):
        s.parsed += 1
        s.bad("processing instruction is not allowed")
    def unknown_decl(s, data):
        s.parsed += 1
        s.bad("CDATA or conditional section is not allowed")

def check_html(label, text):
    """Run the element and attribute allowlist over text, as a browser would parse it."""
    al = Allow(label)
    al.feed(text)
    al.close()
    if al.rawdata:
        al.bad("unparsed input left at the end (an unclosed tag?)")
    if text.count("<!--") != text.count("-->"):
        al.bad("a comment is not closed (or a stray --> is present)")
    if text.count("<") != al.parsed:
        al.bad("%d '<' characters but %d tags or comments parsed" % (text.count("<"), al.parsed))

sources = {}
for slug, d, m in people:
    for kind, name in (("desktop", d), ("mobile", m)):
        p = root / name
        if not p.is_file():
            errs.append("missing source file " + name); continue
        data = p.read_bytes()
        sources[(slug, kind)] = data
        check_html("source " + name, data.decode("utf-8", "replace"))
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
                p = url_problem(k, v, True)
                if p:
                    errs.append(p)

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
        else:
            region = page[i + len(a):j]
            check_html("%s %s page signature" % (slug, kind), region.decode("utf-8", "replace"))
            if (slug, kind) in sources and region != sources[(slug, kind)]:
                errs.append("%s: signature-%s differs from its source file" % (slug, kind))
        if ('data-copy-target="signature-%s"' % kind).encode() not in page:
            errs.append("%s: no copy button for signature-%s" % (slug, kind))

for n in notes:
    print("NOTE: " + n)
if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)
print("OK: site check passed (%d pages, %d allowed hosts)" % (len(pages), len(allowed)))
PY
