#!/usr/bin/env bash
# Proves site-manifest.sh accepts exactly the expected file set and nothing else.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
DIST="$W/dist" bash "$ROOT/scripts/build-site.sh" >/dev/null || {
    echo "build failed"
    exit 1
}
fail=0
S="$W/dist"
fresh() {
    rm -rf -- "$W/d"
    cp -a "$S" "$W/d"
}
vf() { bash "$ROOT/scripts/site-manifest.sh" verify "$W/d" >"$W/out" 2>&1; }
ok() { if vf; then echo "PASS: $1"; else
    echo "FAIL: $1"
    cat "$W/out"
    fail=1
fi; }
bad() { if vf; then
    echo "FAIL: $1 was not detected"
    fail=1
else echo "PASS: $1 detected ($(grep -m1 '^FAIL' "$W/out"))"; fi; }

# the list is derived from people.txt
want="$(printf '%s\n' 404.html _headers chiefgyk3d/index.html copy.js index.html jxstdev/index.html | LC_ALL=C sort)"
got="$(bash "$ROOT/scripts/site-manifest.sh" list | LC_ALL=C sort)"
if [ "$got" = "$want" ]; then echo "PASS: list is derived from people.txt"; else
    echo "FAIL: list: $got"
    fail=1
fi

fresh
ok "clean build"
fresh
printf 'x' >"$W/d/_worker.js"
bad "extra _worker.js"
fresh
mkdir "$W/d/functions"
printf 'x' >"$W/d/functions/a.js"
bad "extra functions/ dir"
fresh
mkdir "$W/d/functions"
bad "extra empty functions/ dir"
fresh
ln -s /etc/passwd "$W/d/link.html"
bad "extra symlink"
fresh
rm "$W/d/copy.js"
ln -s index.html "$W/d/copy.js"
bad "symlink in place of copy.js"
fresh
rm "$W/d/jxstdev/index.html"
ln -s ../index.html "$W/d/jxstdev/index.html"
bad "symlinked person page"
fresh
rm "$W/d/jxstdev/index.html"
bad "missing person page"
fresh
mkdir "$W/d/ghost"
cp "$W/d/jxstdev/index.html" "$W/d/ghost/index.html"
bad "extra person page"
fresh
printf 'x' >"$W/d/chiefgyk3d/extra.html"
bad "extra file in a person dir"
fresh
rm "$W/d/_headers"
bad "missing _headers"
fresh
rm "$W/d/404.html"
bad "missing 404.html"
fresh
rm "$W/d/404.html"
ln -s index.html "$W/d/404.html"
bad "symlink in place of 404.html"
fresh
mkdir "$W/d/404"
printf 'x' >"$W/d/404/index.html"
bad "extra 404/ directory"
fresh
mkfifo "$W/d/pipe"
bad "extra fifo"
fresh
ln -s "$W/d" "$W/dlink"
if bash "$ROOT/scripts/site-manifest.sh" verify "$W/dlink" >"$W/out" 2>&1; then
    echo "FAIL: symlinked root not detected"
    fail=1
else echo "PASS: symlinked root detected"; fi
if bash "$ROOT/scripts/site-manifest.sh" verify "$W/nope" >"$W/out" 2>&1; then
    echo "FAIL: missing dir not detected"
    fail=1
else echo "PASS: missing dir detected"; fi
# a different people file changes the set: a second person is required
printf 'a|A|x.html|y.html|t\nb|B|x.html|y.html|t\n' >"$W/people"
fresh
if PEOPLE_FILE="$W/people" bash "$ROOT/scripts/site-manifest.sh" verify "$W/d" >"$W/out" 2>&1; then
    echo "FAIL: people file ignored"
    fail=1
else echo "PASS: people file drives the set"; fi
printf '../x|A|x.html|y.html|t\n' >"$W/people"
if PEOPLE_FILE="$W/people" bash "$ROOT/scripts/site-manifest.sh" list >"$W/out" 2>&1; then
    echo "FAIL: bad slug accepted"
    fail=1
else echo "PASS: bad slug refused"; fi

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
