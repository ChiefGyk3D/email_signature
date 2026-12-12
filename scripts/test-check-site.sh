#!/usr/bin/env bash
# Proves check-site.sh passes on a clean build and fails on each planted defect.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
export DIST="$W/dist"
fail=0
chk() { SKIP_BUILD=1 bash "$ROOT/scripts/check-site.sh" >"$W/out" 2>&1; }
expect_pass() { if chk; then echo "PASS: $1"; else echo "FAIL: $1"; cat "$W/out"; fail=1; fi; }
expect_fail() { if chk; then echo "FAIL: $1 was not detected"; fail=1; else echo "PASS: $1 detected ($(grep -m1 '^FAIL' "$W/out"))"; fi; }
rebuild() { bash "$ROOT/scripts/build-site.sh" >/dev/null; }

rebuild; expect_pass "clean build"
# also the full build+check entry point
if bash "$ROOT/scripts/check-site.sh" >"$W/out" 2>&1; then echo "PASS: check-site.sh builds and passes"; else echo "FAIL: build+check"; cat "$W/out"; fail=1; fi

# each case: mutate, expect fail, rebuild, expect pass. Run on every page.
for PG in index.html chiefgyk3d/index.html jxstdev/index.html; do
  F="$DIST/$PG"
  sed -i 's#<script src="/copy.js" defer></script>#<script>alert(1)</script>#' "$F"
  expect_fail "$PG planted inline script"; rebuild; expect_pass "restored after inline script"

  sed -i 's#<script src="/copy.js" defer></script>#<script src="https://evil.example/x.js"></script>#' "$F"
  expect_fail "$PG planted evil.example script src"; rebuild; expect_pass "restored after evil src"

  sed -i 's#<main>#<main><a href="https://evil.example/">x</a>#' "$F"
  expect_fail "$PG planted evil.example link"; rebuild; expect_pass "restored after evil link"

  sed -i 's#<main>#<main><a onclick="x()" href="/">x</a>#' "$F"
  expect_fail "$PG planted on* handler"; rebuild; expect_pass "restored after handler"

  sed -i 's#<main>#<main><a href="javascript:alert(1)">x</a>#' "$F"
  expect_fail "$PG planted javascript: URL"; rebuild; expect_pass "restored after javascript: URL"
done

sed -i '/Content-Security-Policy/d' "$DIST/_headers"
expect_fail "missing CSP"; rebuild; expect_pass "restored after missing CSP"

echo "  Content-Security-Policy: default-src 'none'" >> "$DIST/_headers"
expect_fail "duplicate CSP"; rebuild; expect_pass "restored after duplicate CSP"

for PG in chiefgyk3d jxstdev; do
  for K in desktop mobile; do
    # alter one byte inside the block (first closing </td> becomes </TD>)
    python3 -I - "$DIST/$PG/index.html" "$K" <<'PY'
import sys
p, k = sys.argv[1], sys.argv[2]
d = open(p, "rb").read()
i = d.index(b'<div id="signature-%s">' % k.encode())
j = d.index(b"</td>", i)
open(p, "wb").write(d[:j] + b"</TD>" + d[j + 5:])
PY
    expect_fail "$PG altered $K signature"; rebuild; expect_pass "restored after altered $PG $K"
  done
  sed -i 's#<div id="signature-mobile">#<div id="signature-mobile"></div><!--/signature-mobile--><div id="signature-mobile">#' "$DIST/$PG/index.html"
  expect_fail "$PG duplicated mobile block"; rebuild; expect_pass "restored after duplicated block"
  rm -f "$DIST/$PG/index.html"
  expect_fail "missing $PG page"; rebuild; expect_pass "restored after missing $PG page"
done

sed -i 's#<main>#<main><div id="signature-desktop"></div><!--/signature-desktop-->#' "$DIST/index.html"
expect_fail "signature block on landing"; rebuild; expect_pass "restored after landing block"

rm -f "$DIST/copy.js"
expect_fail "missing copy.js"; rebuild; expect_pass "restored after missing copy.js"

printf 'x' >"$DIST/_worker.js"
expect_fail "extra _worker.js in the build"; rm -f "$DIST/_worker.js"; expect_pass "restored after extra _worker.js"
mkdir "$DIST/functions"
expect_fail "extra functions/ directory in the build"; rmdir "$DIST/functions"; expect_pass "restored after extra functions/"
ln -s index.html "$DIST/alias.html"
expect_fail "symlink in the build"; rm -f "$DIST/alias.html"; expect_pass "restored after symlink"

# source-file guards, using a copy of the repo sources and a people file
S="$W/src"; mkdir -p "$S/scripts"
cp "$ROOT"/*.html "$S/" ; cp "$ROOT/scripts/"*.sh "$ROOT/scripts/people.txt" "$S/scripts/"
sdist="$W/sdist"
run_src() { DIST="$sdist" bash "$S/scripts/check-site.sh" >"$W/out" 2>&1; }
printf '<script>alert(1)</script>\n' >>"$S/mobile_signature.html"
if run_src; then echo "FAIL: <script> in a source file not detected"; fail=1; else echo "PASS: <script> in a source file detected ($(grep -m1 FAIL "$W/out"))"; fi
cp "$ROOT/mobile_signature.html" "$S/mobile_signature.html"
printf '<style>p{color:red}</style>\n' >>"$S/mobile_signature.html"
if run_src; then echo "PASS: <style> in a source file is allowed by the CSP but noted ($(grep -m1 NOTE "$W/out"))"; else echo "FAIL: allowed <style> rejected"; cat "$W/out"; fail=1; fi
sed -i "s/style-src 'unsafe-inline'; //" "$S/scripts/build-site.sh"
if run_src; then echo "FAIL: <style> without CSP allowance not detected"; fail=1; else echo "PASS: <style> without CSP allowance detected ($(grep -m1 FAIL "$W/out"))"; fi

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
