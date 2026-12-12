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
expect_fail() { if chk; then echo "FAIL: $1 was not detected"; fail=1; else echo "PASS: $1 detected ($(head -1 "$W/out"))"; fi; }
rebuild() { bash "$ROOT/scripts/build-site.sh" >/dev/null; }

rebuild; expect_pass "clean build"
# also the full build+check entry point
if bash "$ROOT/scripts/check-site.sh" >"$W/out" 2>&1; then echo "PASS: check-site.sh builds and passes"; else echo "FAIL: build+check"; cat "$W/out"; fail=1; fi

# each case: mutate, expect fail, rebuild, expect pass
sed -i 's#<script src="/copy.js" defer></script>#<script>alert(1)</script>#' "$DIST/index.html"
expect_fail "planted inline script"; rebuild; expect_pass "restored after inline script"

sed -i 's#<script src="/copy.js" defer></script>#<script src="https://evil.example/x.js"></script>#' "$DIST/index.html"
expect_fail "planted evil.example script src"; rebuild; expect_pass "restored after evil src"

sed -i 's#<button type="button"#<button onclick="x()" type="button"#' "$DIST/index.html"
expect_fail "planted on* handler"; rebuild; expect_pass "restored after handler"

sed -i 's#<button type="button"#<a href="javascript:alert(1)">x</a><button type="button"#' "$DIST/index.html"
expect_fail "planted javascript: URL"; rebuild; expect_pass "restored after javascript: URL"

sed -i '/Content-Security-Policy/d' "$DIST/_headers"
expect_fail "missing CSP"; rebuild; expect_pass "restored after missing CSP"

echo "  Content-Security-Policy: default-src 'none'" >> "$DIST/_headers"
expect_fail "duplicate CSP"; rebuild; expect_pass "restored after duplicate CSP"

sed -i 's#Happy Hacking,#Happy Hacking!#' "$DIST/index.html"
expect_fail "altered signature"; rebuild; expect_pass "restored after altered signature"

rm -f "$DIST/copy.js"
expect_fail "missing copy.js"; rebuild; expect_pass "restored after missing copy.js"

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
