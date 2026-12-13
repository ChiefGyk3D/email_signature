#!/usr/bin/env bash
# Proves smoke-site.sh passes on the real build served locally and fails on each planted defect.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"
SPID=""
cleanup() {
    [ -n "$SPID" ] && {
        kill "$SPID" 2>/dev/null
        wait "$SPID" 2>/dev/null
    }
    rm -rf -- "$W"
}
trap cleanup EXIT
DIST="$W/dist" bash "$ROOT/scripts/build-site.sh" >/dev/null || {
    echo "build failed"
    exit 1
}
echo clean >"$W/mode"

cat >"$W/server.py" <<'PY'
import sys, signal, threading, pathlib
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
dist, work = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
csp = [l.split(":", 1)[1].strip() for l in (dist / "_headers").read_text().splitlines()
       if l.strip().lower().startswith("content-security-policy:")][0]
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        with open(work / "requests", "a") as f: f.write(self.path + "\n")
        mode = (work / "mode").read_text().strip()
        path = self.path
        if path == "/" and mode == "root500": return self.out(500, "text/plain", b"boom", False)
        if path == "/copy.js" and mode == "js404": return self.out(404, "text/plain", b"nf", True)
        if path in ("/", "/chiefgyk3d/", "/jxstdev/"):
            if mode == "missing_person" and path == "/jxstdev/": return self.out(404, "text/plain", b"nf", True)
            body = (dist / path.strip("/") / "index.html").read_bytes()
            if mode == "byte_diff" and path == "/chiefgyk3d/": body = body + b" "
            if mode == "old_page" and path == "/jxstdev/": body = body.replace(b"Copy", b"Kopy", 1)
            if mode == "root_diff" and path == "/": body = body.replace(b"<title>", b"<title>x", 1)
            if mode == "extra_script": body = body.replace(b"</body>", b'<script src="/copy.js"></script></body>')
            if mode == "no_source_btn" and path == "/chiefgyk3d/":
                body = body.replace(b"data-source-target", b"data-x", 1)
            if mode == "handler": body = body.replace(b"<main>", b'<main><a onclick="x()" href="/">x</a>')
            if mode == "dup_block" and path == "/jxstdev/":
                body = body.replace(b'<div id="signature-mobile">', b'<div id="signature-mobile"></div><div id="signature-mobile">')
            if mode == "missing_block" and path == "/chiefgyk3d/":
                body = body.replace(b'id="signature-desktop"', b'id="x"')
            if mode == "root_block" and path == "/":
                body = body.replace(b"<main>", b'<main><div id="signature-desktop"></div>')
            return self.out(200, "text/html; charset=utf-8", body, mode != "no_nosniff", mode == "dup_csp")
        if path == "/copy.js":
            js = (dist / "copy.js").read_bytes()
            if mode == "js_diff": js = js[:-1] + b"X"
            return self.out(200, "text/javascript", js, True, False, True, csp, mode != "js_cacheable")
        if mode == "soft200": return self.out(200, "text/html", b"<p>soft</p>", True)
        # the unknown-path 404 serves the artifact's 404.html; plant a headerless,
        # wrong-CSP, duplicate-CSP or wrong-body one
        nfbody = (dist / "404.html").read_bytes()
        if mode == "nf_otherbody": nfbody = b"not found"
        if mode == "nf_indexbody": nfbody = (dist / "index.html").read_bytes()
        if mode == "nf_stale": nfbody = nfbody + b" "
        self.out(404, "text/html; charset=utf-8", nfbody, mode not in ("nf_nonosniff", "nf_noheaders"),
                 mode == "nf_dupcsp", mode != "nf_noheaders" and mode != "nf_nocsp", "default-src *" if mode == "nf_wrongcsp" else csp)
    def out(self, code, ct, body, nosniff, dup=False, csp_on=True, csp_value=csp, nocache=False):
        self.send_response(code)
        self.send_header("Content-Type", ct)
        if csp_on: self.send_header("Content-Security-Policy", csp_value)
        if dup: self.send_header("Content-Security-Policy", "default-src 'none'")
        if nosniff: self.send_header("X-Content-Type-Options", "nosniff")
        if nocache: self.send_header("Cache-Control", "no-cache")
        elif self.path == "/copy.js": self.send_header("Cache-Control", "public, max-age=14400, must-revalidate")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
t = threading.Thread(target=srv.serve_forever)
t.start()
(work / "port").write_text(str(srv.server_address[1]))
stop = threading.Event()
signal.signal(signal.SIGTERM, lambda *a: stop.set())
stop.wait()
srv.shutdown(); t.join(); srv.server_close()
PY
python3 -I "$W/server.py" "$W/dist" "$W" &
SPID=$!
for _ in $(seq 50); do
    [ -s "$W/port" ] && break
    sleep 0.1
done
[ -s "$W/port" ] || {
    echo "server did not start"
    exit 1
}
BASE="http://127.0.0.1:$(cat "$W/port")"
export SMOKE_HEADERS_FILE="$W/dist/_headers"
export SMOKE_ARTIFACT_DIR="$W/dist"
fail=0
run() { bash "$ROOT/scripts/smoke-site.sh" "$BASE" >"$W/out" 2>&1; }
setmode() { echo "$1" >"$W/mode"; }
expect_pass() { if run; then echo "PASS: $1"; else
    echo "FAIL: $1"
    cat "$W/out"
    fail=1
fi; }
expect_fail() {
    setmode "$1"
    if run; then
        echo "FAIL: $2 was not detected"
        fail=1
    else echo "PASS: $2 detected ($(grep -m1 '^FAIL' "$W/out"))"; fi
    setmode clean
    expect_pass "restored after $2"
}

expect_pass "clean build"
if SITE_URL="$BASE" bash "$ROOT/scripts/smoke-site.sh" >"$W/out" 2>&1; then echo "PASS: SITE_URL accepted"; else
    echo "FAIL: SITE_URL"
    fail=1
fi
bash "$ROOT/scripts/smoke-site.sh" >/dev/null 2>&1
[ $? = 2 ] && echo "PASS: no argument exits 2" || {
    echo "FAIL: no-arg exit"
    fail=1
}
bash "$ROOT/scripts/smoke-site.sh" http://example.com >/dev/null 2>&1
[ $? = 2 ] && echo "PASS: plain http refused" || {
    echo "FAIL: http not refused"
    fail=1
}
expect_fail dup_csp "duplicate CSP header"
expect_fail no_nosniff "missing nosniff"
expect_fail extra_script "second script tag"
expect_fail no_source_btn "person page missing a Copy HTML code button"
expect_fail handler "inline on* handler"
expect_fail missing_person "missing person page (/jxstdev/ 404)"
expect_fail dup_block "duplicated signature block on a person page"
expect_fail missing_block "missing signature block on a person page"
expect_fail root_block "signature block on the landing page"
expect_fail js404 "copy.js 404"
expect_fail root500 "/ returning 500"
expect_fail byte_diff "page one byte different from the verified artifact"
expect_fail old_page "older page (stale content)"
expect_fail root_diff "landing page differing from the artifact"
expect_fail js_diff "copy.js differing from the artifact"
expect_fail js_cacheable "copy.js served without Cache-Control no-cache"
expect_fail soft200 "unknown path returning 200"
expect_fail nf_noheaders "404 without CSP and nosniff"
expect_fail nf_nocsp "404 without a Content-Security-Policy header"
expect_fail nf_nonosniff "404 without X-Content-Type-Options: nosniff"
expect_fail nf_wrongcsp "404 with a different Content-Security-Policy"
expect_fail nf_dupcsp "404 with two Content-Security-Policy headers"
expect_fail nf_otherbody "404 whose body is not the artifact's 404.html"
expect_fail nf_indexbody "404 whose body is the landing page"
expect_fail nf_stale "404 body one byte different from the artifact's 404.html"
# the artifact directory is required, and must itself be the exact file set
rc=0
env -u SMOKE_ARTIFACT_DIR bash "$ROOT/scripts/smoke-site.sh" "$BASE" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && echo "PASS: no artifact directory exits 2" || {
    echo "FAIL: no artifact dir exit=$rc"
    fail=1
}
rc=0
bash "$ROOT/scripts/smoke-site.sh" "$BASE" "$W/nope" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && echo "PASS: missing artifact directory exits 2" || {
    echo "FAIL: missing artifact dir exit=$rc"
    fail=1
}
cp -a "$W/dist" "$W/dist2"
printf x >"$W/dist2/_worker.js"
rc=0
env -u SMOKE_ARTIFACT_DIR bash "$ROOT/scripts/smoke-site.sh" "$BASE" "$W/dist2" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && echo "PASS: artifact with an extra file exits 2" || {
    echo "FAIL: extra file in artifact exit=$rc"
    fail=1
}
rm -rf -- "$W/dist2"
# second argument works like the variable
if env -u SMOKE_ARTIFACT_DIR bash "$ROOT/scripts/smoke-site.sh" "$BASE" "$W/dist" >/dev/null 2>&1; then echo "PASS: artifact as second argument"; else
    echo "FAIL: second-argument artifact"
    fail=1
fi
# an artifact without 404.html is not the expected file set
cp -a "$W/dist" "$W/dist4"
rm -f "$W/dist4/404.html"
rc=0
env -u SMOKE_ARTIFACT_DIR bash "$ROOT/scripts/smoke-site.sh" "$BASE" "$W/dist4" >/dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && echo "PASS: artifact without 404.html exits 2" || {
    echo "FAIL: artifact without 404.html exit=$rc"
    fail=1
}
rm -rf -- "$W/dist4"
# a stale artifact (different bytes than what is live) fails
cp -a "$W/dist" "$W/dist3"
printf '\n' >>"$W/dist3/copy.js"
if SMOKE_ARTIFACT_DIR="$W/dist3" bash "$ROOT/scripts/smoke-site.sh" "$BASE" >/dev/null 2>&1; then
    echo "FAIL: artifact/live mismatch not detected"
    fail=1
else echo "PASS: artifact/live mismatch detected"; fi
rm -rf -- "$W/dist3"
# URL validation: each must exit 2 and send no request to the fake server
: >"$W/requests"
P="${BASE##*:}"
for u in "http://localhost:x@evil.example/" "http://127.0.0.1:80@evil.example/" "http://user@127.0.0.1:$P/" \
    "http://localhost.evil.example/" "http://127.0.0.1.evil.example/" "https://good.example@evil.example/" \
    "http://127.0.0.1:$P/a b" "http://127.0.0.1:$P"'\@evil.example/'; do
    bash "$ROOT/scripts/smoke-site.sh" "$u" >/dev/null 2>&1
    rc=$?
    if [ "$rc" = 2 ]; then echo "PASS: rejected ($u) exit 2"; else
        echo "FAIL: ($u) exit=$rc, want 2"
        fail=1
    fi
done
if [ "$(wc -l <"$W/requests")" = 0 ]; then echo "PASS: rejected URLs sent no request"; else
    echo "FAIL: fake server saw requests"
    fail=1
fi
# people file naming a page the site lacks
printf 'ghost|Ghost|a.html|b.html|x\n' >"$W/ghost_people"
if SMOKE_PEOPLE_FILE="$W/ghost_people" bash "$ROOT/scripts/smoke-site.sh" "$BASE" >/dev/null 2>&1; then
    echo "FAIL: unknown person page not detected"
    fail=1
else echo "PASS: unknown person page detected"; fi
# wrong CSP value
echo "  Content-Security-Policy: default-src 'self'" >"$W/other_headers"
if SMOKE_HEADERS_FILE="$W/other_headers" bash "$ROOT/scripts/smoke-site.sh" "$BASE" >/dev/null 2>&1; then
    echo "FAIL: CSP mismatch not detected"
    fail=1
else echo "PASS: CSP mismatch detected"; fi

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
