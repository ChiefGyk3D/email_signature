#!/usr/bin/env bash
# Proves check-site.sh passes on a clean build and fails on each planted defect.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
export DIST="$W/dist"
fail=0
chk() { SKIP_BUILD=1 bash "$ROOT/scripts/check-site.sh" >"$W/out" 2>&1; }
expect_pass() { if chk; then echo "PASS: $1"; else
    echo "FAIL: $1"
    cat "$W/out"
    fail=1
fi; }
expect_fail() { if chk; then
    echo "FAIL: $1 was not detected"
    fail=1
else echo "PASS: $1 detected ($(grep -m1 '^FAIL' "$W/out"))"; fi; }
rebuild() { bash "$ROOT/scripts/build-site.sh" >/dev/null; }

rebuild
expect_pass "clean build"
# also the full build+check entry point
if bash "$ROOT/scripts/check-site.sh" >"$W/out" 2>&1; then echo "PASS: check-site.sh builds and passes"; else
    echo "FAIL: build+check"
    cat "$W/out"
    fail=1
fi

# each case: mutate, expect fail, rebuild, expect pass. Run on every page.
for PG in index.html chiefgyk3d/index.html jxstdev/index.html; do
    F="$DIST/$PG"
    sed -i 's#<script src="/copy.js" defer></script>#<script>alert(1)</script>#' "$F"
    expect_fail "$PG planted inline script"
    rebuild
    expect_pass "restored after inline script"

    sed -i 's#<script src="/copy.js" defer></script>#<script src="https://evil.example/x.js"></script>#' "$F"
    expect_fail "$PG planted evil.example script src"
    rebuild
    expect_pass "restored after evil src"

    sed -i 's#<main>#<main><a href="https://evil.example/">x</a>#' "$F"
    expect_fail "$PG planted evil.example link"
    rebuild
    expect_pass "restored after evil link"

    sed -i 's#<main>#<main><a onclick="x()" href="/">x</a>#' "$F"
    expect_fail "$PG planted on* handler"
    rebuild
    expect_pass "restored after handler"

    sed -i 's#<main>#<main><a href="javascript:alert(1)">x</a>#' "$F"
    expect_fail "$PG planted javascript: URL"
    rebuild
    expect_pass "restored after javascript: URL"
done

# an image host missing from the CSP img-src must fail, naming the page and host
sed -i 's#img-src https://raw.githubusercontent.com#img-src https://img.example#' "$DIST/_headers"
expect_fail "img host raw.githubusercontent.com removed from CSP img-src"
grep -q 'jxstdev/index.html: <img src> host raw.githubusercontent.com' "$W/out" || {
    echo "FAIL: img-src failure did not name page and host"
    fail=1
}
rebuild
expect_pass "restored after img-src removal"

sed -i '/Cache-Control/d' "$DIST/_headers"
expect_fail "missing /copy.js no-cache rule"
rebuild
expect_pass "restored after missing /copy.js rule"

sed -i 's#Cache-Control: no-cache#Cache-Control: max-age=14400#' "$DIST/_headers"
expect_fail "/copy.js rule without no-cache"
rebuild
expect_pass "restored after /copy.js cache change"

sed -i '/Content-Security-Policy/d' "$DIST/_headers"
expect_fail "missing CSP"
rebuild
expect_pass "restored after missing CSP"

echo "  Content-Security-Policy: default-src 'none'" >>"$DIST/_headers"
expect_fail "duplicate CSP"
rebuild
expect_pass "restored after duplicate CSP"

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
        expect_fail "$PG altered $K signature"
        rebuild
        expect_pass "restored after altered $PG $K"
    done
    sed -i 's#<div id="signature-mobile">#<div id="signature-mobile"></div><!--/signature-mobile--><div id="signature-mobile">#' "$DIST/$PG/index.html"
    expect_fail "$PG duplicated mobile block"
    rebuild
    expect_pass "restored after duplicated block"
    rm -f "$DIST/$PG/index.html"
    expect_fail "missing $PG page"
    rebuild
    expect_pass "restored after missing $PG page"
done

sed -i 's#<main>#<main><div id="signature-desktop"></div><!--/signature-desktop-->#' "$DIST/index.html"
expect_fail "signature block on landing"
rebuild
expect_pass "restored after landing block"

rm -f "$DIST/copy.js"
expect_fail "missing copy.js"
rebuild
expect_pass "restored after missing copy.js"

# The 404 page: plain, no script, no signature region, links back to the landing page.
rm -f "$DIST/404.html"
expect_fail "missing 404.html"
rebuild
expect_pass "restored after missing 404.html"
F404="$DIST/404.html"
for m in \
    's#</main>#</main><script src="/copy.js" defer></script>#' \
    's#</main>#</main><script>alert(1)</script>#' \
    's#</main>#<script src="https://evil.example/x.js"></script></main>#' \
    's#<main>#<main><div id="signature-desktop"></div><!--/signature-desktop-->#' \
    's#<main>#<main><p id="signature-mobile">x</p>#' \
    's#<main>#<main><button type="button" data-copy-target="signature-desktop">x</button>#' \
    's#<main>#<main><a onclick="x()" href="/">x</a>#' \
    's#<main>#<main><a href="https://evil.example/">x</a>#' \
    's#<main>#<main><a href="javascript:alert(1)">x</a>#' \
    's#<main>#<main><img src="https://evil.example/x.png" alt="x">#' \
    's#href="/"#href="/elsewhere/"#' \
    's#</main>#</main><p>#'; do
    sed -i "$m" "$F404"
    expect_fail "404.html changed by sed $m"
    rebuild
    expect_pass "restored after 404.html sed"
done
if grep -q '<script' "$F404"; then
    echo "FAIL: built 404.html holds a script"
    fail=1
else echo "PASS: built 404.html holds no script"; fi

# the allowlist also runs over the signature regions of the BUILT pages
python3 -I - "$DIST/chiefgyk3d/index.html" <<'PY'
import sys
p = sys.argv[1]
d = open(p, "rb").read()
i = d.index(b'<div id="signature-desktop">') + len(b'<div id="signature-desktop">')
open(p, "wb").write(d[:i] + b'<meta http-equiv="refresh" content="0;url=https://attacker.example/">' + d[i:])
PY
chk || true
if grep -q "chiefgyk3d desktop.*<meta> is not allowed" "$W/out"; then echo "PASS: planted <meta> in a built signature region detected by the allowlist"; else
    echo "FAIL: built-page allowlist did not name the <meta>"
    cat "$W/out"
    fail=1
fi
rebuild
expect_pass "restored after built-region meta"
python3 -I - "$DIST/jxstdev/index.html" <<'PY'
import sys
p = sys.argv[1]
d = open(p, "rb").read()
j = d.index(b'</div><!--/signature-mobile-->')
open(p, "wb").write(d[:j] + b'<img src=https://attacker.example/x' + d[j:])
PY
chk || true
if grep -q "jxstdev mobile" "$W/out"; then echo "PASS: unclosed tag in a built signature region detected"; else
    echo "FAIL: unclosed tag in built region not named"
    cat "$W/out"
    fail=1
fi
rebuild
expect_pass "restored after built-region unclosed tag"
# Structure of the BUILT pages: nothing unclosed, both Copy buttons and the
# /copy.js script outside every source-signature region.
mutate() { # mutate <page> <old> <new> [<old> <new>]: replace the first occurrence of each old string
    python3 -I - "$DIST/$1" "${@:2}" <<'PY'
import sys
p, pairs = sys.argv[1], sys.argv[2:]
d = open(p, "rb").read()
for old, new in zip(pairs[::2], pairs[1::2]):
    assert old.encode() in d, old
    d = d.replace(old.encode(), new.encode(), 1)
open(p, "wb").write(d)
PY
}
built_fail() { # built_fail <label> <page> <old> <new> [<old> <new>]
    mutate "${@:2}"
    chk || true
    if grep -q "$2: structure:" "$W/out"; then echo "PASS: $1 detected by the page structure check ($(grep -m1 'structure:' "$W/out"))"; else
        echo "FAIL: $1 not reported by the page structure check"
        cat "$W/out"
        fail=1
    fi
    rebuild
    expect_pass "restored after $1"
}
A='<a href="https://github.com/ChiefGyk3D">'
built_fail "unclosed <a> before the Copy button (landing)" index.html '<main>' "<main>$A"
built_fail "unclosed <a> before the Copy button (person page)" chiefgyk3d/index.html '<h1>' "$A<h1>"
built_fail "unclosed <style> in the head" jxstdev/index.html '</style>' ''
built_fail "Copy button inside the desktop region" jxstdev/index.html '<div id="signature-desktop">' '<div id="signature-desktop"><button type="button" data-copy-target="signature-desktop">x</button>'
built_fail "Copy HTML code button missing (desktop)" chiefgyk3d/index.html 'data-source-target="signature-desktop"' 'data-x="signature-desktop"'
built_fail "Copy HTML code button inside the mobile region" jxstdev/index.html '<div id="signature-mobile">' '<div id="signature-mobile"><button type="button" data-source-target="signature-mobile">x</button>'
built_fail "Copy HTML code button targeting the wrong block" jxstdev/index.html 'data-source-target="signature-mobile"' 'data-source-target="signature-desktop"'
built_fail "/copy.js script inside the mobile region" chiefgyk3d/index.html '<script src="/copy.js" defer></script>' '' '<div id="signature-mobile">' '<div id="signature-mobile"><script src="/copy.js" defer></script>'
built_fail "region end marker not directly after its closing div" chiefgyk3d/index.html '</div><!--/signature-desktop-->' '</div> <!--/signature-desktop-->'
printf 'x' >"$DIST/_worker.js"
expect_fail "extra _worker.js in the build"
rm -f "$DIST/_worker.js"
expect_pass "restored after extra _worker.js"
mkdir "$DIST/functions"
expect_fail "extra functions/ directory in the build"
rmdir "$DIST/functions"
expect_pass "restored after extra functions/"
ln -s index.html "$DIST/alias.html"
expect_fail "symlink in the build"
rm -f "$DIST/alias.html"
expect_pass "restored after symlink"

# source-file guards, using a copy of the repo sources and a people file
S="$W/src"
mkdir -p "$S/scripts"
cp "$ROOT"/*.html "$S/"
cp "$ROOT/scripts/"*.sh "$ROOT/scripts/people.txt" "$ROOT/scripts/allowed-hosts.txt" "$ROOT/scripts/allowed-links.txt" "$ROOT/scripts/allowed-images.txt" "$S/scripts/"
sdist="$W/sdist"
run_src() { DIST="$sdist" bash "$S/scripts/check-site.sh" >"$W/out" 2>&1; }
printf '<script>alert(1)</script>\n' >>"$S/mobile_signature.html"
if run_src; then
    echo "FAIL: <script> in a source file not detected"
    fail=1
else echo "PASS: <script> in a source file detected ($(grep -m1 FAIL "$W/out"))"; fi
cp "$ROOT/mobile_signature.html" "$S/mobile_signature.html"
printf '<style>p{color:red}</style>\n' >>"$S/mobile_signature.html"
if run_src; then echo "PASS: <style> in a source file is allowed by the CSP but noted ($(grep -m1 NOTE "$W/out"))"; else
    echo "FAIL: allowed <style> rejected"
    cat "$W/out"
    fail=1
fi
sed -i "s/style-src 'unsafe-inline'; //" "$S/scripts/build-site.sh"
if run_src; then
    echo "FAIL: <style> without CSP allowance not detected"
    fail=1
else echo "PASS: <style> without CSP allowance detected ($(grep -m1 FAIL "$W/out"))"; fi

cp "$ROOT/scripts/build-site.sh" "$S/scripts/build-site.sh"
# Reviewed host list: a host a source adds does not approve itself.
reset_src() { cp "$ROOT"/*.html "$S/"; }
reset_src
printf '<a href="https://attacker.example/x">x</a>\n' >>"$S/mobile_signature.html"
if run_src; then
    echo "FAIL: planted attacker.example link in a source not detected"
    fail=1
else echo "PASS: attacker.example link in a source detected ($(grep -m1 FAIL "$W/out"))"; fi
reset_src
printf '<img src="https://attacker.example/p.png" alt="x" width="1" height="1">\n' >>"$S/signature.html"
if run_src; then
    echo "FAIL: planted attacker.example image in a source not detected"
    fail=1
else echo "PASS: attacker.example image in a source detected ($(grep -m1 FAIL "$W/out"))"; fi
reset_src
printf '<a href="http://github.com/x">x</a>\n' >>"$S/signature.html"
if run_src; then
    echo "FAIL: http:// link to an allowed host not detected"
    fail=1
else echo "PASS: http:// link detected ($(grep -m1 FAIL "$W/out"))"; fi
reset_src
printf '<a href="//github.com/x">x</a>\n' >>"$S/signature.html"
if run_src; then
    echo "FAIL: scheme-relative link not detected"
    fail=1
else echo "PASS: scheme-relative link detected ($(grep -m1 FAIL "$W/out"))"; fi
# the same host added to the list is accepted (the list is the only authority)
reset_src
printf '<a href="https://attacker.example/x">x</a>\n' >>"$S/mobile_signature.html"
echo attacker.example >>"$S/scripts/allowed-hosts.txt"
echo https://attacker.example/x >>"$S/scripts/allowed-links.txt"
if run_src; then echo "PASS: a host added to allowed-hosts.txt (and its link to allowed-links.txt) is accepted"; else
    echo "FAIL: listed host rejected"
    cat "$W/out"
    fail=1
fi
# a host alone, without a link entry, does not approve the link
cp "$ROOT/scripts/allowed-links.txt" "$S/scripts/allowed-links.txt"
if run_src; then
    echo "FAIL: a host added without a link prefix was accepted"
    fail=1
else echo "PASS: a listed host without a link prefix is refused ($(grep -m1 FAIL "$W/out"))"; fi
cp "$ROOT/scripts/allowed-hosts.txt" "$S/scripts/allowed-hosts.txt"
rm -f "$S/scripts/allowed-hosts.txt"
if run_src; then
    echo "FAIL: missing allowed-hosts.txt not detected"
    fail=1
else echo "PASS: missing allowed-hosts.txt detected"; fi
cp "$ROOT/scripts/allowed-hosts.txt" "$S/scripts/allowed-hosts.txt"

# Link prefixes (scripts/allowed-links.txt): an anchor must start with a listed
# prefix, on a path or host boundary. The host list alone is not enough. A
# browser reads a backslash as a slash, decodes percent escapes and removes dot
# segments, so a URL that normalization would change is refused outright.
TAB="$(printf '\t')"
CR="$(printf '\r')"
NL='
'
for el in '<a href="https://github.com/attacker/repo">x</a>' '<a href="https://github.com/chiefgyk3d-evil">x</a>' \
    '<a href="https://github.com/chiefgyk3dX/repo">x</a>' '<a href="https://github.com/">x</a>' \
    '<a href="https://chiefgyk3d.com.evil.example/">x</a>' '<a href="https://github.com.evil.example/chiefgyk3d">x</a>' \
    '<a href="https://chiefgyk3d.com:8443/">x</a>' '<a href="https://github.com/chiefgyk3d/../attacker/repo">x</a>' \
    '<a href="https://github.com/chiefgyk3d/%2e%2e/attacker/repo">x</a>' '<a href="https://github.com/chiefgyk3d/%2E%2e/attacker">x</a>' \
    '<a href="https://github.com/chiefgyk3d/./x">x</a>' '<a href="https://github.com/chiefgyk3d%2fx">x</a>' \
    '<a href="https://github.com/chiefgyk3d\\x">x</a>' '<a href="https://www.youtube.com/watch?v=x">x</a>' \
    '<a href="https://github.com/chiefgyk3d\..\attacker/repo">x</a>' '<a href="https://github.com\chiefgyk3d">x</a>' \
    '<a href="https://github.com/chiefgyk3d/%2E%2E/attacker">x</a>' '<a href="https://github.com/chiefgyk3d/%2F%2e%2e/x">x</a>' \
    '<a href="https://github.com/chiefgyk3d/a%5cb">x</a>' '<a href="https://github.com/chiefgyk3d/a%5Cb">x</a>' \
    '<a href="https://github.com/chiefgyk3d/a/..">x</a>' '<a href="https://github.com/chiefgyk3d/a/.">x</a>' \
    '<a href="https://github.com/chiefgyk3d?next=%2e%2e">x</a>' \
    "<a href=\"https://github.com/chiefgyk3d/a${TAB}b\">x</a>" "<a href=\"https://github.com/chiefgyk3d/a${NL}b\">x</a>" \
    "<a href=\"https://github.com/chiefgyk3d/a${CR}b\">x</a>" '<a href="https://github.com/chiefgyk3d/a b">x</a>' \
    '<a href="https://github.com@evil.example/">x</a>' '<a href="https://github.com:pw@evil.example/">x</a>' \
    '<a href="https://github.com/chiefgyk3d ">x</a>' '<a href=" https://github.com/chiefgyk3d">x</a>' \
    '<a href="https://github.com/chiefgyk3d/a%20b">x</a>' '<a href="https://github.com/chiefgyk3d/%61">x</a>' \
    '<img src="https://github.com/x/%2e%2e/y.png" alt="x" width="1" height="1">' '<img src="https://github.com/x\y.png" alt="x" width="1" height="1">' \
    '<img src="https://github.com/x/../y.png" alt="x" width="1" height="1">' '<img src="https://github.com/x/a%2fb.png" alt="x" width="1" height="1">' \
    '<p style="background:url(https://github.com/x/%2e%2e/y.png)">x</p>' '<p style="background:url(https://github.com/x\y.png)">x</p>' \
    '<a href="mailto:someone@example.com">x</a>' '<a href="tel:+15555550100">x</a>'; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then
        echo "FAIL: planted link $el not detected"
        fail=1
    else echo "PASS: planted link $el detected ($(grep -m1 FAIL "$W/out"))"; fi
done
for el in '<a href="https://github.com/chiefgyk3d/some-repo">x</a>' '<a href="https://github.com/chiefgyk3d?tab=repositories">x</a>' \
    '<a href="https://github.com/chiefgyk3d#readme">x</a>' '<a href="https://links.chiefgyk3d.com/socials">x</a>'; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then echo "PASS: $el accepted"; else
        echo "FAIL: $el rejected"
        cat "$W/out"
        fail=1
    fi
done
reset_src
# a prefix added to the reviewed list is accepted; the list is the only authority
printf '<a href="https://github.com/other-org/repo">x</a>\n' >>"$S/mobile_signature.html"
echo "https://github.com/other-org" >>"$S/scripts/allowed-links.txt"
if run_src; then echo "PASS: a prefix added to allowed-links.txt is accepted"; else
    echo "FAIL: listed prefix rejected"
    cat "$W/out"
    fail=1
fi
reset_src
for bad_list in "http://github.com/chiefgyk3d" "https://attacker.example/x" "github.com/chiefgyk3d" "https://github.com/chiefgyk3d x"; do
    cp "$ROOT/scripts/allowed-links.txt" "$S/scripts/allowed-links.txt"
    echo "$bad_list" >>"$S/scripts/allowed-links.txt"
    if run_src; then
        echo "FAIL: allowed-links.txt entry '$bad_list' not rejected"
        fail=1
    else echo "PASS: allowed-links.txt entry '$bad_list' rejected ($(grep -m1 FAIL "$W/out"))"; fi
done
: >"$S/scripts/allowed-links.txt"
if run_src; then
    echo "FAIL: empty allowed-links.txt not detected"
    fail=1
else echo "PASS: empty allowed-links.txt detected ($(grep -m1 FAIL "$W/out"))"; fi
rm -f "$S/scripts/allowed-links.txt"
if run_src; then
    echo "FAIL: missing allowed-links.txt not detected"
    fail=1
else echo "PASS: missing allowed-links.txt detected ($(grep -m1 FAIL "$W/out"))"; fi
cp "$ROOT/scripts/allowed-links.txt" "$S/scripts/allowed-links.txt"

# Image prefixes (scripts/allowed-images.txt): an <img src> or a CSS url() must
# start with a listed prefix, on the same boundary rule as the link list. The
# host list alone would allow any path on an allowed host.
RAW=https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/discord.png
ICO=https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/tiktok.png
for el in '<img src="https://raw.githubusercontent.com/attacker/repo/main/x.png" alt="x" width="1" height="1">' \
    '<img src="https://github.com/attacker/x.png" alt="x" width="1" height="1">' \
    '<img src="https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/other.png" alt="x" width="1" height="1">' \
    '<img src="https://raw.githubusercontent.com/" alt="x" width="1" height="1">' \
    "<img src=\"$RAW?v=2\" alt=\"x\" width=\"1\" height=\"1\">" "<img src=\"$RAW#x\" alt=\"x\" width=\"1\" height=\"1\">" \
    "<img src=\"$RAW/x\" alt=\"x\" width=\"1\" height=\"1\">" "<p style=\"background:url($RAW?v=2)\">x</p>" \
    "<img src=\"${RAW}X\" alt=\"x\" width=\"1\" height=\"1\">" "<img src=\"${RAW}.evil\" alt=\"x\" width=\"1\" height=\"1\">" \
    "<img src=\"${ICO%.png}\" alt=\"x\" width=\"1\" height=\"1\">" \
    '<img src="https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/../../../../attacker/x.png" alt="x" width="1" height="1">' \
    '<p style="background:url(https://raw.githubusercontent.com/attacker/x.png)">x</p>' \
    '<style>p{background:url(https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/other.png)}</style>' \
    '<style>p{background:url("https://github.com/attacker/x.png")}</style>' \
    "<p style=\"background:url(${RAW}X)\">x</p>"; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then
        echo "FAIL: planted image $el not detected"
        fail=1
    else echo "PASS: planted image $el detected ($(grep -m1 FAIL "$W/out"))"; fi
done
for el in "<img src=\"$RAW\" alt=\"x\" width=\"1\" height=\"1\">" "<img src=\"$ICO\" alt=\"x\" width=\"1\" height=\"1\">" \
    "<p style=\"background:url($RAW)\">x</p>" \
    "<style>p{background:url('$ICO')}</style>"; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then echo "PASS: listed image $el accepted"; else
        echo "FAIL: listed image $el rejected"
        cat "$W/out"
        fail=1
    fi
done
reset_src
# a prefix added to the reviewed list is accepted; the list is the only authority
printf '<img src="https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/other.png" alt="x" width="1" height="1">\n' >>"$S/mobile_signature.html"
echo "https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/other.png" >>"$S/scripts/allowed-images.txt"
if run_src; then echo "PASS: a prefix added to allowed-images.txt is accepted"; else
    echo "FAIL: listed image prefix rejected"
    cat "$W/out"
    fail=1
fi
reset_src
# a host alone, without an image entry, does not approve the image
printf '<img src="https://attacker.example/p.png" alt="x" width="1" height="1">\n' >>"$S/mobile_signature.html"
echo attacker.example >>"$S/scripts/allowed-hosts.txt"
if run_src; then
    echo "FAIL: a host added without an image prefix was accepted"
    fail=1
else echo "PASS: a listed host without an image prefix is refused ($(grep -m1 FAIL "$W/out"))"; fi
cp "$ROOT/scripts/allowed-hosts.txt" "$S/scripts/allowed-hosts.txt"
reset_src
for bad_list in "http://raw.githubusercontent.com/x.png" "https://attacker.example/x.png" "raw.githubusercontent.com/x.png" "https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/x y.png" "https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/a/../x.png" "https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/a%2fb.png"; do
    cp "$ROOT/scripts/allowed-images.txt" "$S/scripts/allowed-images.txt"
    echo "$bad_list" >>"$S/scripts/allowed-images.txt"
    if run_src; then
        echo "FAIL: allowed-images.txt entry '$bad_list' not rejected"
        fail=1
    else echo "PASS: allowed-images.txt entry '$bad_list' rejected ($(grep -m1 FAIL "$W/out"))"; fi
done
: >"$S/scripts/allowed-images.txt"
if run_src; then
    echo "FAIL: empty allowed-images.txt not detected"
    fail=1
else echo "PASS: empty allowed-images.txt detected ($(grep -m1 FAIL "$W/out"))"; fi
rm -f "$S/scripts/allowed-images.txt"
if run_src; then
    echo "FAIL: missing allowed-images.txt not detected"
    fail=1
else echo "PASS: missing allowed-images.txt detected ($(grep -m1 FAIL "$W/out"))"; fi
cp "$ROOT/scripts/allowed-images.txt" "$S/scripts/allowed-images.txt"
# the shipped list holds exact https URLs only (no trailing slash, no wildcard)
if python3 -I - "$ROOT/scripts/allowed-images.txt" <<'PY'
import re, sys
n = 0
for l in open(sys.argv[1]).read().splitlines():
    l = l.strip()
    if l and not l.startswith("#"):
        n += 1
        if not re.fullmatch(r"https://[a-z0-9.-]+/[A-Za-z0-9._/-]+\.png", l):
            sys.exit("not an exact image URL: " + l)
sys.exit(0 if n >= 30 else "only %d entries" % n)
PY
then echo "PASS: allowed-images.txt holds exact image URLs"; else
    echo "FAIL: allowed-images.txt entries are not exact image URLs"
    fail=1
fi

# Element and attribute allowlist for source signatures.
for el in '<meta http-equiv="refresh" content="0;url=https://attacker.example/">' '<base href="https://attacker.example/">' \
    '<link rel="stylesheet" href="https://raw.githubusercontent.com/x.css">' '<iframe src="https://github.com/"></iframe>' \
    '<frame src="https://github.com/">' '<object data="https://github.com/x"></object>' '<embed src="https://github.com/x">' \
    '<form action="https://github.com/"><input name="a"></form>' '<input name="a">' '<button>x</button>' \
    '<svg><a href="https://github.com/"><text>x</text></a></svg>' '<math><mi>x</mi></math>' '<template><p>x</p></template>' \
    '<noscript><p>x</p></noscript>' '<script>x()</script>' '<audio src="https://github.com/x"></audio>' \
    '<textarea>x</textarea>' '<title>x</title>' '<p onmouseover="x()">x</p>' '<p ONCLICK="x()">x</p>' \
    '<a href="javascript:alert(1)">x</a>' '<a href="  JaVa&#x73;cript:alert(1)">x</a>' '<a href="java&#9;script:alert(1)">x</a>' \
    '<a href="data:text/html,x">x</a>' '<a href="vbscript:x">x</a>' '<img src="data:image/png;base64,AAAA" alt="x">' \
    '<p formaction="https://github.com/">x</p>' '<p srcdoc="x">x</p>' '<p style="background:url(https://attacker.example/x.png)">x</p>' \
    '<style>@import "https://attacker.example/x.css";</style>' '<style>p{background:url(https://attacker.example/x)}</style>' \
    '<!--[if mso]><meta http-equiv="refresh" content="0"><![endif]-->' '<!DOCTYPE html>' '<?php x ?>'; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then
        echo "FAIL: planted $el not detected"
        fail=1
    else echo "PASS: planted $el detected ($(grep -m1 FAIL "$W/out"))"; fi
done
# CSS bypasses: escapes, comments inside tokens, at-rules, URL-taking functions.
for el in '<p style="background:\75 rl(https://attacker.example/x)">x</p>' '<style>p{background:u\72l(https://attacker.example/x)}</style>' \
    '<style>a{b:\6a avascript:x}</style>' '<p style="background:url(/**/https://attacker.example/x)">x</p>' \
    '<p style="background:url(java/**/script:x)">x</p>' '<p style="b:/**/c">x</p>' '<style>p{color:red/* c */}</style>' '<style>p{color:red}/* url(https://attacker.example/x) */</style>' \
    '<style>\@import "https://attacker.example/x.css";</style>' '<style>@import url(x);</style>' '<style>@media print{p{background:url(https://attacker.example/x)}}</style>' \
    '<style>@font-face{src:url(https://attacker.example/f)}</style>' \
    '<p style="background:image-set(&quot;https://attacker.example/x&quot; 1x)">x</p>' '<p style="background:cross-fade(red, blue)">x</p>' \
    '<p style="background:element(#a)">x</p>' '<p style="width:expression(alert(1))">x</p>' '<p style="behavior:url(x.htc)">x</p>' \
    '<p style="-moz-binding:url(x)">x</p>' '<style>p{content:"https://attacker.example/x"}</style>' \
    '<style>p{background:url("https://attacker.example/x")}</style>' "<style>p{background:URL( 'https://attacker.example/x' )}</style>" \
    '<p style="background:url(data:image/png;base64,AAAA)">x</p>'; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then
        echo "FAIL: planted CSS $el not detected"
        fail=1
    else echo "PASS: planted CSS $el detected ($(grep -m1 FAIL "$W/out"))"; fi
done
# CSS that is plain still passes (a prose comment between rules, @media)
reset_src
printf '<p style="color:#fff;background-color:#0F0F0F;font-family:Jost, Arial">x</p><style>/* Plain words */ .a{color:red} @media (max-width: 480px) { .a{color:blue} }</style>\n' >>"$S/mobile_signature.html"
if run_src; then echo "PASS: plain CSS accepted"; else
    echo "FAIL: plain CSS rejected"
    cat "$W/out"
    fail=1
fi
# HTML parser differential: input the parser leaves unparsed at end of file.
for el in '<meta http-equiv=refresh content="0;url=https://attacker.example/"' '<img src=https://attacker.example/x' '<a href="https://github.com/x' '<p' '<!-- open' '<'; do
    reset_src
    printf '%s' "$el" >>"$S/mobile_signature.html"
    if run_src; then
        echo "FAIL: unclosed '$el' at end of file not detected"
        fail=1
    else echo "PASS: unclosed '$el' at end of file detected ($(grep -m1 FAIL "$W/out"))"; fi
done
reset_src
printf '<p title="a<b">x</p>\n' >>"$S/mobile_signature.html"
if run_src; then
    echo "FAIL: stray < in an attribute not detected"
    fail=1
else echo "PASS: stray < in an attribute detected ($(grep -m1 FAIL "$W/out"))"; fi
# Balanced markup: every start tag closed, every end tag matching the innermost
# open element, no nesting a browser would rewrite.
for el in '<a href="https://github.com/chiefgyk3d">x' '<style>p{color:red}' '<p><b>x</p></b>' '</div>' '</p>' '</br>' \
    '<a href="https://github.com/chiefgyk3d"><a href="https://github.com/chiefgyk3d">x</a></a>' \
    '<p>x<p>y</p></p>' '<p>x<ul><li>y</li></ul></p>' '<ul><li>a<li>b</li></li></ul>' '<table><tr><td>a<td>b</td></td></tr></table>' \
    '<b><i>x</b></i>' '<span>x' '<div><span>x</div></span>'; do
    reset_src
    printf '%s\n' "$el" >>"$S/mobile_signature.html"
    if run_src; then
        echo "FAIL: unbalanced markup $el not detected"
        fail=1
    else echo "PASS: unbalanced markup $el detected ($(grep -m1 FAIL "$W/out"))"; fi
done
reset_src
# harmless markup from the allowlist still passes
printf '<p class="x" style="color:red" title="t"><span>a</span><br><b>b</b><em>c</em></p><ul><li>d</li></ul><h2>e</h2><p><a href="https://github.com/chiefgyk3d" target="_blank" rel="noopener">f</a></p>\n' >>"$S/mobile_signature.html"
if run_src; then echo "PASS: allowlisted markup accepted"; else
    echo "FAIL: allowlisted markup rejected"
    cat "$W/out"
    fail=1
fi
reset_src

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
