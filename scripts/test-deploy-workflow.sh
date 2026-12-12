#!/usr/bin/env bash
# Guard for .github/workflows/deploy.yml: after the Doppler fetch, no step of the
# deploy job may run a file from the checkout. Only fixed invocations of the
# pinned Wrangler binary (deploy/node_modules/.bin/wrangler) and system tools.
# Usage: test-deploy-workflow.sh   (checks the real file, then proves the guard
# bites by planting each forbidden step in a copy).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
fail=0

cat >"$W/guard.py" <<'PY'
import re, sys
text = open(sys.argv[1]).read().split("\n")
# the deploy job: lines from "  deploy:" to the next two-space job key
start = next((i for i, l in enumerate(text) if re.fullmatch(r"  deploy:\s*", l)), None)
if start is None:
    print("no deploy job found"); sys.exit(2)
end = next((i for i in range(start + 1, len(text)) if re.fullmatch(r"  [A-Za-z0-9_-]+:\s*", text[i])), len(text))
job = text[start:end]
# steps start at six spaces and a dash
steps, cur = [], None
for l in job:
    if re.match(r"      - ", l):
        cur = [l]; steps.append(cur)
    elif cur is not None:
        cur.append(l)
bodies = ["\n".join(s) for s in steps]
fetch = [i for i, b in enumerate(bodies) if "/.github/actions/doppler-secrets@" in b]
if len(fetch) != 1:
    print("want exactly one Doppler fetch step, found %d" % len(fetch)); sys.exit(2)
after = bodies[fetch[0] + 1:]
if len(after) < 2:
    print("want steps after the Doppler fetch, found %d" % len(after)); sys.exit(2)
WRANGLER = "deploy/node_modules/.bin/wrangler"
bad = []
for b in after:
    first = b.split("\n")[0]
    m = re.search(r"uses:\s*(\S+)", b)
    if m and (m.group(1).startswith(".") or m.group(1).startswith("/") or "@" not in m.group(1)):
        bad.append("local action: " + m.group(1))
    # the run: block (text after "run:" up to the next key of the step)
    run = ""
    lines = b.split("\n")
    for k, l in enumerate(lines):
        mm = re.match(r"\s+(?:- )?run:\s*(.*)$", l)
        if mm:
            run = mm.group(1) + "\n"
            for r in lines[k + 1:]:
                if re.match(r"\s{8}[A-Za-z_-]+:", r) or re.match(r"      - ", r):
                    break
                run += r + "\n"
            break
    if not run.strip():
        continue
    scrub = run.replace(WRANGLER, "WRANGLER").replace("/dev/null", "NULL")
    for line in scrub.split("\n"):
        code = line.split("#", 1)[0]
        if re.search(r"(^|[\s;&|(`\"'=])(\./|\.\./|/[A-Za-z]|scripts/|deploy/|\$GITHUB_WORKSPACE|\$\{GITHUB_WORKSPACE)", code):
            bad.append("repo or absolute path in: " + line.strip())
        if re.search(r"\.(sh|py|js|mjs|cjs|rb|pl)\b", code):
            bad.append("script file in: " + line.strip())
        if re.search(r"(^|[\s;&|(`])(bash|sh|source|python3?|node|npx|npm|pnpm|yarn|make|eval|exec)\s", code) or re.match(r"\s*\.\s", code):
            bad.append("interpreter or source in: " + line.strip())
if bad:
    print("\n".join(sorted(set(bad)))); sys.exit(1)
print("ok: %d steps after the Doppler fetch run no repository path" % len(after))
PY

g() { python3 -I "$W/guard.py" "$1" >"$W/out" 2>&1; }
WF="$ROOT/.github/workflows/deploy.yml"
if g "$WF"; then echo "PASS: $(cat "$W/out")"; else
    echo "FAIL: deploy.yml: $(cat "$W/out")"
    fail=1
fi

# Negative cases: plant a step right after the fetch step; the guard must fail.
plant() {
    python3 -I - "$WF" "$W/mut.yml" "$1" <<'PY'
import sys
src, dst, step = sys.argv[1:4]
t = open(src).read()
marker = "          names: CLOUDFLARE_API_TOKEN,CLOUDFLARE_ACCOUNT_ID\n"
assert marker in t
open(dst, "w").write(t.replace(marker, marker + "\n" + step.replace("\\n", "\n") + "\n", 1))
PY
}
for s in \
    '      - name: x\n        run: scripts/ensure-pages-project.sh' \
    '      - name: x\n        run: bash scripts/anything.sh' \
    '      - name: x\n        run: |\n          set -e\n          ./run-me' \
    '      - name: x\n        run: python3 helper.py' \
    '      - name: x\n        run: node deploy/script.js' \
    '      - name: x\n        run: npm run build' \
    '      - name: x\n        run: source env.sh' \
    '      - name: x\n        uses: ./.github/actions/local' \
    '      - name: x\n        run: deploy/node_modules/.bin/wrangler pages deploy site && scripts/after.sh' \
    '      - name: x\n        run: sh -c "id"' \
    '      - name: x\n        run: $GITHUB_WORKSPACE/tool'; do
    if plant "$s" && g "$W/mut.yml"; then
        echo "FAIL: planted step not detected: ${s//\\n/ | }"
        fail=1
    else echo "PASS: planted step detected: ${s//\\n/ | } ($(head -n1 "$W/out"))"; fi
done
# A fixed Wrangler step is accepted.
if plant '      - name: x\n        run: deploy/node_modules/.bin/wrangler --version' && g "$W/mut.yml"; then echo "PASS: a fixed Wrangler step is accepted"; else
    echo "FAIL: Wrangler step rejected: $(cat "$W/out")"
    fail=1
fi

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
