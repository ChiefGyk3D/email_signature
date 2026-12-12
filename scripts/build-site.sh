#!/usr/bin/env bash
# Build the static signature copy page into dist/ (or $DIST).
# The signature is read from mobile_signature.html at build time, never duplicated.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="${DIST:-$ROOT/dist}"
SRC="$ROOT/mobile_signature.html"
[ -f "$SRC" ] || { echo "missing $SRC" >&2; exit 1; }
rm -f "$DIST/index.html" "$DIST/copy.js" "$DIST/_headers"
mkdir -p "$DIST"

python3 -I - "$SRC" "$DIST" <<'PY'
import sys, pathlib
src, dist = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
sig = src.read_bytes()
head = """<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark">
<title>Copy my mobile email signature</title>
<style>
  html { background: #0F0F0F; color-scheme: dark; }
  body { margin: 0; padding: 20px 16px 48px; background: #0F0F0F; color: #E8E8E8; font: 18px/1.5 -apple-system, "Helvetica Neue", Arial, sans-serif; }
  main { max-width: 640px; margin: 0 auto; }
  h1 { font-size: 26px; line-height: 1.25; color: #FFFFFF; margin: 0 0 12px; }
  ol { padding-left: 24px; margin: 0 0 20px; }
  li { margin: 0 0 8px; }
  button { display: block; width: 100%; min-height: 56px; margin: 0 0 12px; padding: 12px 16px; font-size: 20px; line-height: 1.2; font-weight: bold; font-family: inherit; color: #000000; background: #FBB03B; border: 0; border-radius: 8px; }
  button:focus-visible { outline: 3px solid #FFFFFF; outline-offset: 3px; }
  #status { min-height: 28px; margin: 0 0 20px; color: #FBB03B; font-weight: bold; }
  #signature { overflow-x: auto; padding: 4px 0; }
</style>
</head>
<body>
<main>
<h1>Copy the mobile signature</h1>
<ol>
<li>Tap Copy signature below.</li>
<li>In Outlook mobile, open Settings, then your account, then Signature.</li>
<li>Clear the box, press and hold, and tap Paste.</li>
</ol>
<button type="button" id="copy">Copy signature</button>
<p id="status" role="status" aria-live="polite"></p>
<div id="signature">""".encode()
tail = b"""</div><!--/signature-->
</main>
<script src="/copy.js" defer></script>
</body>
</html>
"""
(dist / "index.html").write_bytes(head + sig + tail)
PY

cat > "$DIST/copy.js" <<'JS'
(function () {
  'use strict';
  var button = document.getElementById('copy');
  var sig = document.getElementById('signature');
  var status = document.getElementById('status');
  var FAIL = 'Select the signature and copy it by hand';

  function say(msg) { status.textContent = msg; }

  function fallback() {
    try {
      var range = document.createRange();
      range.selectNodeContents(sig);
      var sel = window.getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
      say(document.execCommand('copy') ? 'Copied' : FAIL);
    } catch (e) {
      say(FAIL);
    }
  }

  button.addEventListener('click', function () {
    var html = sig.innerHTML;
    var text = sig.innerText || sig.textContent;
    if (navigator.clipboard && window.ClipboardItem && navigator.clipboard.write) {
      navigator.clipboard.write([new ClipboardItem({
        'text/html': new Blob([html], { type: 'text/html' }),
        'text/plain': new Blob([text], { type: 'text/plain' })
      })]).then(function () { say('Copied'); }, fallback);
    } else {
      fallback();
    }
  });
}());
JS

cat > "$DIST/_headers" <<'H'
/*
  Content-Security-Policy: default-src 'none'; img-src https://raw.githubusercontent.com; style-src 'unsafe-inline'; script-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
  X-Content-Type-Options: nosniff
  Referrer-Policy: no-referrer
  Permissions-Policy: camera=(), microphone=(), geolocation=()
H
echo "built $DIST"
