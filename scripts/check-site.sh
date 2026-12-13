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
from urllib.parse import unquote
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

for n in ["index.html", "404.html", "copy.js", "_headers"] + [s + "/index.html" for s, _, _ in people]:
    if not (dist / n).is_file():
        errs.append("missing dist/" + n)
if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)

hdr = (dist / "_headers").read_text().splitlines()
csp_lines = [l for l in hdr if l.strip().lower().startswith("content-security-policy:")]
if len(csp_lines) != 1:
    errs.append("_headers must have exactly one Content-Security-Policy line")
csp = csp_lines[0] if csp_lines else ""
# /copy.js must revalidate on every load (a path rule adds to the /* rule, so it
# carries only Cache-Control; the CSP stays in the /* rule, once).
blocks, cur = {}, None
for l in hdr:
    if l.strip() and not l[0].isspace():
        cur = l.strip(); blocks[cur] = []
    elif cur is not None and l.strip():
        blocks[cur].append(l.strip().lower())
if "no-cache" not in " ".join(h.split(":", 1)[1] for h in blocks.get("/copy.js", []) if h.startswith("cache-control:")):
    errs.append("_headers must have a /copy.js rule with Cache-Control: no-cache")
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

# Reviewed URL prefix lists. Hosts alone allow any path on an allowed host
# (github.com/attacker/repo); allowed-links.txt narrows <a href> links and
# allowed-images.txt narrows <img src> and CSS url() values to the intended pages.
def load_prefixes(name):
    out = []
    f = root / "scripts" / name
    if not f.is_file():
        errs.append("missing scripts/" + name)
        return out
    for l in f.read_text().splitlines():
        l = l.strip()
        if not l or l.startswith("#"):
            continue
        m = HTTPS.match(l)
        if not m or CTRL.search(l) or "\\" in l:
            errs.append("scripts/%s: %r is not a plain https URL prefix" % (name, l[:60]))
        elif m.group(1).lower() not in allowed:
            errs.append("scripts/%s: host of %r is not in allowed-hosts.txt" % (name, l[:60]))
        else:
            p = normalization_problem("scripts/" + name + " entry", l)
            if p:
                errs.append(p)
            else:
                out.append(l)
    if not out:
        errs.append("scripts/%s lists no URL" % name)
    return out

ENCODED_DOT_SLASH = re.compile(r"%(2e|2f|5c)", re.I)

def browser_normalize(v):
    """What a browser makes of an http(s) URL path: backslash is a slash, percent
    escapes are decoded, dot segments are removed. Percent escapes are decoded everywhere; the rest only in the path."""
    head, rest = re.match(r"([^?#]*)(.*)$", v, re.S).groups()
    head = unquote(head.replace("\\", "/"))
    out = []
    for seg in head.split("/"):
        if seg == "..":
            if len(out) > 3:
                out.pop()
        elif seg != ".":
            out.append(seg)
    return "/".join(out) + unquote(rest)

def normalization_problem(what, v):
    """None when the browser would read the URL exactly as written."""
    if "\\" in v:
        return "%s URL %s holds a backslash (a browser reads it as a slash)" % (what, v[:60])
    if ENCODED_DOT_SLASH.search(v):
        return "%s URL %s holds a percent-encoded dot, slash or backslash" % (what, v[:60])
    if any(seg in (".", "..") for seg in re.split(r"[?#]", v, maxsplit=1)[0].split("/")[3:]):
        return "%s URL %s holds a dot segment" % (what, v[:60])
    if browser_normalize(v) != v:
        return "%s URL %s is changed by browser normalization" % (what, v[:60])
    return None

def prefix_problem(what, v, prefixes, listname):
    """Why this URL is not on the reviewed list, or None. v is already a plain https URL on an allowed host."""
    p = normalization_problem(what, v)
    if p:
        return p
    for pre in prefixes:
        if v.startswith(pre) and (pre.endswith("/") or len(v) == len(pre) or v[len(pre)] in "/?#"):
            return None
    return "%s %s is not under any prefix in scripts/%s" % (what, v[:60], listname)

def link_problem(v):
    return prefix_problem("link", v, links, "allowed-links.txt")

def image_problem(what, v):
    """An image URL must EQUAL a listed entry: no query, fragment or extra path."""
    p = normalization_problem(what, v)
    if p:
        return p
    if v in images:
        return None
    return "%s %s is not exactly an entry in scripts/allowed-images.txt" % (what, v[:60])

links = load_prefixes("allowed-links.txt")
images = load_prefixes("allowed-images.txt")

def url_problem(k, v, relative_ok):
    """Why this src/href value is not acceptable, or None."""
    squeezed = CTRL.sub("", v)
    if BAD_SCHEME.match(squeezed):
        return "%s URL with a %s scheme" % (k, squeezed.split(":", 1)[0].lower())
    if squeezed != v:
        return "%s URL with whitespace or control characters" % k
    if URL_ANY.match(v):
        m = HTTPS.match(v)
        if not m:
            return "%s URL %s is not a plain https URL" % (k, v[:60])
        if m.group(1).lower() not in allowed:
            return "disallowed host %s in %s" % (m.group(1).lower(), k)
        return normalization_problem(k, v)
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
        p = url_problem("css url", u, False) or image_problem("css url", u)
        if p:
            return p
    return None

# Element handling shared by the source check and the built-page check.
VOID = set("area base br col embed hr img input link meta param source track wbr".split())
HEADINGS = set("h1 h2 h3 h4 h5 h6".split())
P_CLOSERS = set("address article aside blockquote details div dl fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr main menu nav ol p pre section table ul".split())

def pop_matching(s, tag):
    """End tag: it must close the innermost open element."""
    if tag in VOID:
        s.bad("end tag </%s> for a void element" % tag)
    elif not s.stack:
        s.bad("stray end tag </%s>" % tag)
    elif s.stack[-1] == tag:
        s.stack.pop()
    else:
        s.bad("end tag </%s> does not match the open <%s>" % (tag, s.stack[-1]))
        if tag in s.stack:
            while s.stack.pop() != tag:
                pass

class Allow(HTMLParser):
    def __init__(s, name):
        super().__init__(convert_charrefs=True)
        s.name, s.in_style, s.parsed, s.stack = name, False, 0, []
    def bad(s, msg):
        errs.append("%s: %s" % (s.name, msg))
    def nearest(s, names):
        for e in reversed(s.stack):
            if e in names:
                return e
        return None
    def structure(s, tag):
        """Start tags a browser would nest differently from the written order
        (it closes an open <p>, <li>, <td>... on its own): fail them, so the DOM
        a browser builds is the tree this stack sees."""
        if tag == "a" and "a" in s.stack:
            s.bad("<a> nested inside an open <a>")
        if tag in P_CLOSERS and "p" in s.stack:
            s.bad("<%s> inside an open <p> (a browser closes the <p> first)" % tag)
        if tag in HEADINGS and s.stack and s.stack[-1] in HEADINGS:
            s.bad("<%s> directly inside an open <%s>" % (tag, s.stack[-1]))
        if tag == "li" and s.nearest(("ul", "ol", "li")) == "li":
            s.bad("<li> inside an open <li> (no list between)")
        if tag in ("td", "th") and s.nearest(("tr", "td", "th", "table")) != "tr":
            s.bad("<%s> not directly inside a <tr>" % tag)
        if tag == "tr" and s.nearest(("table", "thead", "tbody", "tfoot", "tr", "td", "th")) not in ("table", "thead", "tbody", "tfoot"):
            s.bad("<tr> not directly inside a table section")
        if tag in ("thead", "tbody", "tfoot") and s.nearest(("table", "thead", "tbody", "tfoot", "tr", "td", "th")) != "table":
            s.bad("<%s> not directly inside a <table>" % tag)
    def handle_starttag(s, tag, attrs):
        s.parsed += 1
        if tag not in OK_TAGS:
            s.bad("element <%s> is not allowed" % tag)
        s.structure(tag)
        if tag not in VOID:
            s.stack.append(tag)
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
                if not p and k == "href":
                    p = link_problem(v)
                if not p and k == "src":
                    p = image_problem("src", v)
                if p:
                    s.bad(p)
            elif k == "style":
                p = style_problem(v)
                if p:
                    s.bad(p)
    def handle_startendtag(s, tag, attrs):
        # HTML5 ignores the slash on a non-void element: it stays open.
        s.handle_starttag(tag, attrs)
        if tag in VOID:
            s.in_style = False
    def handle_endtag(s, tag):
        s.parsed += 1
        if tag == "style":
            s.in_style = False
        pop_matching(s, tag)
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
    for open_tag in reversed(al.stack):
        al.bad("unclosed <%s> at the end of the input" % open_tag)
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

class Page(HTMLParser):
    """The whole built page as a stack: every element closed in order, and the
    Copy buttons and the /copy.js script outside every source-signature region
    (the regions the build delimits with <div id="signature-K"> ... </div><!--/signature-K-->)."""
    def __init__(s, name):
        super().__init__(convert_charrefs=True)
        s.name, s.stack, s.region, s.depth, s.pending = name, [], None, 0, None
        s.opened, s.closed, s.buttons, s.scripts = [], [], [], []
    def bad(s, msg):
        errs.append("%s: structure: %s" % (s.name, msg))
    def gap(s):
        if s.pending:
            s.bad("the end marker of signature-%s does not directly follow its closing </div>" % s.pending)
            s.pending = None
    def handle_starttag(s, tag, attrs):
        s.gap()
        d = dict(attrs)
        ident = d.get("id")
        if s.region is None:
            if tag == "div" and ident in ("signature-desktop", "signature-mobile"):
                s.region, s.depth = ident[len("signature-"):], len(s.stack)
                s.opened.append(s.region)
        elif tag in ("button", "script") or "data-copy-target" in d or "data-source-target" in d:
            s.bad("<%s> inside the %s signature region" % (tag, s.region))
        if tag == "button" or "data-copy-target" in d or "data-source-target" in d:
            s.buttons.append((tag, d.get("data-copy-target"), d.get("data-source-target"), s.region, [e for e in s.stack if e in ("a", "button")]))
        if tag == "script":
            s.scripts.append((d.get("src"), s.region, list(s.stack)))
        if tag not in VOID:
            s.stack.append(tag)
    def handle_startendtag(s, tag, attrs):
        s.handle_starttag(tag, attrs)
    def handle_endtag(s, tag):
        s.gap()
        pop_matching(s, tag)
        if s.region and len(s.stack) == s.depth:
            s.pending, s.region = s.region, None
    def handle_data(s, data):
        s.gap()
    def handle_comment(s, data):
        if s.pending:
            if data == "/signature-" + s.pending:
                s.closed.append(s.pending)
                s.pending = None
                return
            s.gap()
        if data.startswith("/signature-"):
            s.bad("end marker <!--%s--> without the region it closes" % data)
    def finish(s, want_regions, want_script=True):
        s.close()
        s.gap()
        for open_tag in reversed(s.stack):
            s.bad("unclosed <%s> at the end of the page" % open_tag)
        if s.region:
            s.bad("the signature-%s region is never closed" % s.region)
        if sorted(s.opened) != sorted(want_regions) or sorted(s.closed) != sorted(want_regions):
            s.bad("signature regions opened %s, end markers %s (want exactly %s)" % (sorted(s.opened), sorted(s.closed), sorted(want_regions)))
        for tag, target, source, region, inside in s.buttons:
            if tag != "button" or inside or region or (target is None) == (source is None):
                s.bad("Copy control <%s data-copy-target=%s data-source-target=%s> is inside %s or is not exactly one kind of copy button" % (tag, target, source, ", ".join(inside + ([region] if region else [])) or "other markup"))
        want_targets = sorted("signature-" + k for k in want_regions)
        targets = sorted(b[1] for b in s.buttons if b[1] is not None)
        if targets != want_targets:
            s.bad("Copy buttons target %s (want one per signature: %s)" % (targets, want_targets))
        sources = sorted(b[2] for b in s.buttons if b[2] is not None)
        if sources != want_targets:
            s.bad("Copy HTML code buttons target %s (want one per signature: %s)" % (sources, want_targets))
        if not want_script:
            if s.scripts:
                s.bad("script tags %s (this page takes no script)" % [x[0] for x in s.scripts])
        elif [x[0] for x in s.scripts] != ["/copy.js"]:
            s.bad("script tags %s (want exactly /copy.js)" % [x[0] for x in s.scripts])
        else:
            src, region, stack = s.scripts[0]
            if region or stack != ["html", "body"]:
                s.bad("/copy.js script is not a direct child of <body> outside the signature regions (inside %s)" % "/".join(stack + ([region] if region else [])))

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
nf = (dist / "404.html").read_bytes()
for slug, _, _ in people:
    pages[slug + "/index.html"] = (dist / slug / "index.html").read_bytes()
for name, page in pages.items():
    q = Q(); q.feed(page.decode("utf-8"))
    pg = Page(name)
    pg.feed(page.decode("utf-8"))
    pg.finish([] if name == "index.html" else ["desktop", "mobile"])
    if page.count(b'<script') != 1 or page.count(b'<script src="/copy.js" defer></script>') != 1:
        errs.append("%s: want exactly the one /copy.js script" % name)

# Every <img src> host on every built page must be named in the page CSP img-src,
# otherwise the browser shows the image as alt text.
csp_img = set()
for d in csp.split(";"):
    t = d.strip().split()
    if t and t[0].lower() == "img-src":
        csp_img = set(x.lower() for x in t[1:])
class ImgHosts(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.srcs = []
    def handle_starttag(self, tag, attrs):
        if tag == "img":
            self.srcs.append(dict(attrs).get("src") or "")
for name, page in pages.items():
    ih = ImgHosts(); ih.feed(page.decode("utf-8"))
    for src in ih.srcs:
        m = HTTPS.match(src)
        origin = "https://" + m.group(1).lower() if m else ""
        if origin not in csp_img:
            errs.append("%s: <img src> host %s is not in the CSP img-src" % (name, (m.group(1) if m else src[:60])))

# The 404 page: parsed whole like the others, but plain. No script of any kind,
# no signature region or Copy control, and a way back to the landing page.
q = Q(); q.feed(nf.decode("utf-8"))
pg = Page("404.html")
pg.feed(nf.decode("utf-8"))
pg.finish([], want_script=False)
low404 = nf.lower()
if b"<script" in low404:
    errs.append("404.html: must hold no script")
if re.search(rb"id\s*=\s*[\"']?signature|data-copy-target|data-source-target|<button", low404):
    errs.append("404.html: must hold no signature region and no Copy control")
if b'href="/"' not in nf:
    errs.append('404.html: must link back to the landing page (href="/")')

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
        if ('data-source-target="signature-%s"' % kind).encode() not in page:
            errs.append("%s: no Copy HTML code button for signature-%s" % (slug, kind))

for n in notes:
    print("NOTE: " + n)
if errs:
    print("\n".join("FAIL: " + e for e in errs)); sys.exit(1)
print("OK: site check passed (%d pages, %d allowed hosts)" % (len(pages), len(allowed)))
PY
