#!/usr/bin/env bash
# Build the static signature site into dist/ (or $DIST):
#   index.html (landing), 404.html, <slug>/index.html per person, copy.js, _headers.
# People come from scripts/people.txt. Signatures are read from the source files
# at build time and inserted verbatim, never duplicated.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="${DIST:-$ROOT/dist}"
PEOPLE="${PEOPLE_FILE:-$ROOT/scripts/people.txt}"
[ -f "$PEOPLE" ] || {
    echo "missing $PEOPLE" >&2
    exit 1
}
rm -f -- "$DIST/index.html" "$DIST/404.html" "$DIST/copy.js" "$DIST/_headers"
mkdir -p "$DIST"

python3 -I - "$ROOT" "$DIST" "$PEOPLE" <<'PY'
import sys, pathlib, re, html
root, dist, people_file = (pathlib.Path(a) for a in sys.argv[1:4])
people = []
for line in people_file.read_text().splitlines():
    if not line.strip() or line.lstrip().startswith("#"):
        continue
    f = line.split("|")
    if len(f) not in (5, 6) or not re.fullmatch(r"[a-z0-9-]+", f[0]):
        sys.exit("bad people line: %r" % line)
    # optional 6th field: the word "light" flags a light signature, shown in a gray preview box
    if len(f) == 6 and f[5] != "light":
        sys.exit("bad people line (sixth field must be 'light' or absent): %r" % line)
    people.append(dict(slug=f[0], name=f[1], desktop=f[2], mobile=f[3], blurb=f[4], light=len(f) == 6))
if not people:
    sys.exit("no people in %s" % people_file)

CSS = """
  html { background: #0F0F0F; color-scheme: dark; }
  body { margin: 0; padding: 20px 16px 48px; background: #0F0F0F; color: #E8E8E8; font: 18px/1.5 -apple-system, "Helvetica Neue", Arial, sans-serif; }
  main { max-width: 640px; margin: 0 auto; }
  h1 { font-size: 26px; line-height: 1.25; color: #FFFFFF; margin: 0 0 12px; }
  h2 { font-size: 22px; line-height: 1.25; color: #FFFFFF; margin: 28px 0 12px; }
  ol { padding-left: 24px; margin: 0 0 20px; }
  li { margin: 0 0 8px; }
  a { color: #FBB03B; }
  .card { border: 1px solid #3A3A3A; border-radius: 8px; padding: 16px; margin: 0 0 16px; background: #1A1A1A; }
  .card h2 { margin-top: 0; }
  .card p { margin: 0 0 12px; }
  .btn, .copy { display: block; box-sizing: border-box; width: 100%; min-height: 56px; margin: 0 0 12px; padding: 14px 16px; font-size: 20px; line-height: 1.2; font-weight: bold; font-family: inherit; text-align: center; text-decoration: none; color: #000000; background: #FBB03B; border: 0; border-radius: 8px; }
  .copy.source { color: #FBB03B; background: #1A1A1A; border: 2px solid #FBB03B; }
  .btn:focus-visible, .copy:focus-visible, a:focus-visible { outline: 3px solid #FFFFFF; outline-offset: 3px; }
  .status { min-height: 28px; margin: 0 0 20px; color: #FBB03B; font-weight: bold; }
  #signature-desktop, #signature-mobile { overflow-x: auto; padding: 4px 0; }
  .light-preview { background: #D9D9D9; padding: 16px; border-radius: 8px; margin: 0 0 20px; }
  .note { margin: 0 0 20px; }
  .back { display: inline-block; min-height: 56px; line-height: 56px; margin: 0 0 8px; }
"""

def page(title, body, script=True):
    """body is bytes; returns the full page as bytes. script=False leaves out the /copy.js tag."""
    head = ("""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark">
<title>%s</title>
<style>%s</style>
</head>
<body>
<main>
""" % (html.escape(title), CSS)).encode()
    tail = b"</main>\n"
    if script:
        tail += b'<script src="/copy.js" defer></script>\n'
    tail += b"</body>\n</html>\n"
    return head + body + tail

# landing
cards = ""
for p in people:
    cards += ('<section class="card">\n<h2>%s</h2>\n<p>%s</p>\n'
              '<a class="btn" href="/%s/">Open %s signatures</a>\n</section>\n'
              % (html.escape(p["name"]), html.escape(p["blurb"]), p["slug"], html.escape(p["name"])))
landing = """<h1>Email signatures</h1>
<ol>
<li>Pick your name below.</li>
<li>Tap Copy on the version you need.</li>
<li>Paste it into your email app signature box.</li>
</ol>
%s<p>Source on <a href="https://github.com/ChiefGyk3D/email_signature">GitHub</a>.</p>
""" % cards
(dist / "index.html").write_bytes(page("Email signatures", landing.encode()))

# 404 (Cloudflare Pages serves a root 404.html, with status 404, for an unknown path)
not_found = """<h1>Page not found</h1>
<p>That page does not exist.</p>
<p><a class="btn" href="/">Back to the signatures</a></p>
"""
(dist / "404.html").write_bytes(page("Page not found", not_found.encode(), script=False))

def block(kind, label, src, p):
    sig = (root / src).read_bytes()
    head = ('<h2>%s signature</h2>\n'
            '<button type="button" class="copy" data-copy-target="signature-%s" data-status-target="status-%s">Copy %s signature</button>\n'
            '<p class="status" id="status-%s" role="status" aria-live="polite"></p>\n'
            '<button type="button" class="copy source" data-source-target="signature-%s" data-status-target="status-source-%s">Copy HTML code (Thunderbird, Betterbird)</button>\n'
            '<p class="status" id="status-source-%s" role="status" aria-live="polite"></p>\n'
            % (label, kind, kind, kind, kind, kind, kind, kind))
    # The light preview box wraps the signature div from outside: copy.js reads only
    # the inner #signature-K div, so the box is never copied.
    open_box, close_box = ('<div class="light-preview">', '</div>') if p["light"] else ("", "")
    return ((head + open_box + '<div id="signature-%s">' % kind).encode() + sig
            + ('</div><!--/signature-%s-->%s\n' % (kind, close_box)).encode())

for p in people:
    pre = ('<a class="back" href="/">All people</a>\n<h1>%s</h1>\n'
           '<p class="note">On a phone, paste the MOBILE version into Outlook mobile. '
           'Outlook mobile may flatten some styling.</p>\n' % html.escape(p["name"])).encode()
    body = pre + block("desktop", "Desktop", p["desktop"], p) + block("mobile", "Mobile", p["mobile"], p)
    d = dist / p["slug"]
    d.mkdir(parents=True, exist_ok=True)
    (d / "index.html").write_bytes(page(p["name"] + " email signatures", body))
PY

cat >"$DIST/copy.js" <<'JS'
(function () {
  'use strict';
  var FAIL = 'Select the signature and copy it by hand';

  function wire(button) {
    var sig = document.getElementById(button.getAttribute('data-copy-target'));
    var status = document.getElementById(button.getAttribute('data-status-target'));
    if (!sig || !status) { return; }

    function say(msg) { status.textContent = msg; }

    // Put the clean source HTML on the clipboard, not the browser's styled serialization of the selection.
    function onCopy(e) {
      e.clipboardData.setData('text/html', sig.innerHTML);
      e.clipboardData.setData('text/plain', sig.innerText || sig.textContent);
      e.preventDefault();
    }

    function selectCopy() {
      try {
        var range = document.createRange();
        range.selectNodeContents(sig);
        var sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(range);
        document.addEventListener('copy', onCopy);
        try {
          return document.execCommand('copy') === true;
        } finally {
          document.removeEventListener('copy', onCopy);
        }
      } catch (e) {
        return false;
      }
    }

    function clipboardCopy() {
      var html = sig.innerHTML;
      var text = sig.innerText || sig.textContent;
      if (!(navigator.clipboard && window.ClipboardItem && navigator.clipboard.write)) {
        say(FAIL);
        return;
      }
      try {
        navigator.clipboard.write([new ClipboardItem({
          'text/html': new Blob([html], { type: 'text/html' }),
          'text/plain': new Blob([text], { type: 'text/plain' })
        })]).then(function () { say('Copied'); }, function () { say(FAIL); });
      } catch (e) {
        say(FAIL);
      }
    }

    button.addEventListener('click', function () {
      if (selectCopy()) {
        say('Copied');
      } else {
        clipboardCopy();
      }
    });
  }

  // Thunderbird and Betterbird take HTML SOURCE in a plain text box: copy the
  // signature's innerHTML as text/plain only.
  function wireSource(button) {
    var sig = document.getElementById(button.getAttribute('data-source-target'));
    var status = document.getElementById(button.getAttribute('data-status-target'));
    if (!sig || !status) { return; }

    function say(msg) { status.textContent = msg; }

    function onCopy(e) {
      e.clipboardData.setData('text/plain', sig.innerHTML);
      e.preventDefault();
    }

    function selectCopy() {
      try {
        var range = document.createRange();
        range.selectNodeContents(sig);
        var sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(range);
        document.addEventListener('copy', onCopy);
        try {
          return document.execCommand('copy') === true;
        } finally {
          document.removeEventListener('copy', onCopy);
        }
      } catch (e) {
        return false;
      }
    }

    function clipboardCopy() {
      if (!(navigator.clipboard && navigator.clipboard.writeText)) {
        say(FAIL);
        return;
      }
      try {
        navigator.clipboard.writeText(sig.innerHTML).then(function () { say('Copied HTML code'); }, function () { say(FAIL); });
      } catch (e) {
        say(FAIL);
      }
    }

    button.addEventListener('click', function () {
      if (selectCopy()) {
        say('Copied HTML code');
      } else {
        clipboardCopy();
      }
    });
  }

  var buttons = document.querySelectorAll('button[data-copy-target]');
  for (var i = 0; i < buttons.length; i++) { wire(buttons[i]); }
  var sources = document.querySelectorAll('button[data-source-target]');
  for (var j = 0; j < sources.length; j++) { wireSource(sources[j]); }
}());
JS

cat >"$DIST/_headers" <<'H'
/*
  Content-Security-Policy: default-src 'none'; img-src https://raw.githubusercontent.com; style-src 'unsafe-inline'; script-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
  X-Content-Type-Options: nosniff
  Referrer-Policy: no-referrer
  Permissions-Policy: camera=(), microphone=(), geolocation=()

/copy.js
  Cache-Control: no-cache
H
echo "built $DIST"
