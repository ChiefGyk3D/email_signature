#!/usr/bin/env bash
# Guard for .github/workflows/deploy.yml: the credentialed deploy job runs NO
# repository file at any step, before or after the Doppler login. Every step is
# checked, not only the ones after the fetch:
#   - no local action, no custom shell, no repository path, script or interpreter
#     (the one fixed install line `npm ci --ignore-scripts --no-audit --no-fund`
#     is the single exception);
#   - no step writes or names GITHUB_ENV or GITHUB_PATH, and no env: key sets
#     BASH_ENV, ENV, NODE_*, NPM_*, LD_*, PATH, SHELL, IFS or WRANGLER_*;
#   - every Wrangler call runs as `cd "$work" && env -i` with only PATH, HOME
#     (a fresh empty directory), CI, WRANGLER_SEND_METRICS and the two Cloudflare
#     values, and a deploy passes the site directory as "$SITE_DIR".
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
if fetch[0] < 3 or len(bodies) - fetch[0] < 4:
    print("want steps before and after the Doppler fetch, found %d before and %d after" % (fetch[0], len(bodies) - fetch[0] - 1)); sys.exit(2)

SCRIPT_EXEMPT = "copy.js"          # a data string in a file-name check, never executed
FIXED_LINES = {"npm ci --ignore-scripts --no-audit --no-fund"}
FORBIDDEN_ENV = re.compile(r"^(BASH_ENV|ENV|NODE_[A-Z0-9_]*|NPM_[A-Z0-9_]*|LD_[A-Z0-9_]*|PATH|SHELL|IFS|WRANGLER_[A-Z0-9_]*)$")
WR_ALLOWED = {"PATH", "HOME", "CI", "WRANGLER_SEND_METRICS", "CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID"}
bad = []
wrangler_lines = 0

# job-level and step-level env keys, wherever they sit in the job
for l in job:
    m = re.match(r"\s+([A-Z_][A-Z0-9_]*):(\s|$)", l)
    if m and FORBIDDEN_ENV.match(m.group(1)):
        bad.append("env key %s is not allowed" % m.group(1))

for idx, b in enumerate(bodies):
    where = "step %d" % (idx + 1)
    for l in b.split("\n"):
        if re.search(r"GITHUB_(ENV|PATH)\b", l) and not l.strip().startswith("#"):
            bad.append("%s writes or names GITHUB_ENV/GITHUB_PATH: %s" % (where, l.strip()))
    m = re.search(r"uses:\s*(\S+)", b)
    if m and (m.group(1).startswith(".") or m.group(1).startswith("/") or "@" not in m.group(1)):
        bad.append("local action: " + m.group(1))
    if re.search(r"^\s+shell:", b, re.M):
        bad.append("%s sets a custom shell" % where)
    lines = b.split("\n")
    run = ""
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
    # logical lines: join backslash continuations
    logical = re.sub(r"\\\n\s*", " ", run).split("\n")
    uses_wrangler = False
    for line in logical:
        s = line.strip()
        if s in FIXED_LINES:
            continue
        scrub = line.replace("/dev/null", "NULL")
        code = scrub.split("#", 1)[0]
        if re.search(r"(^|[\s;&|(`\"'=])(\./|\.\./|/[A-Za-z]|scripts/|deploy/|\$GITHUB_WORKSPACE|\$\{GITHUB_WORKSPACE|\$\{\{\s*github\.workspace)", code):
            bad.append("%s: repo or absolute path in: %s" % (where, s))
        if re.search(r"\.(sh|py|js|mjs|cjs|rb|pl)\b", code.replace(SCRIPT_EXEMPT, "")):
            bad.append("%s: script file in: %s" % (where, s))
        if re.search(r"(^|[\s;&|(`])(bash|sh|source|python3?|node|npx|npm|pnpm|yarn|make|eval|exec)\s", code) or re.match(r"\s*\.\s", code):
            bad.append("%s: interpreter or source in: %s" % (where, s))
        if "$PINNED_WRANGLER" in code:
            wrangler_lines += 1
            uses_wrangler = True
            m = re.search(r'cd "\$work" && env -i((?: [A-Z_][A-Z0-9_]*="[^"]*"| [A-Z_][A-Z0-9_]*=[A-Za-z0-9_.-]+)+) "\$PINNED_WRANGLER" "\$@"', code)
            if not m:
                bad.append("%s: Wrangler is not run as cd \"$work\" && env -i NAME=value... \"$PINNED_WRANGLER\": %s" % (where, s))
            else:
                names = set(re.findall(r" ([A-Z_][A-Z0-9_]*)=", m.group(1)))
                if names != WR_ALLOWED:
                    bad.append("%s: Wrangler environment %s (want exactly %s)" % (where, sorted(names), sorted(WR_ALLOWED)))
                if 'HOME="$home"' not in m.group(1):
                    bad.append("%s: Wrangler HOME is not the fresh $home directory" % where)
        if re.search(r"\bwr\b.*\bpages deploy\b", code) and '"$SITE_DIR"' not in code:
            bad.append("%s: pages deploy does not take the site directory as \"$SITE_DIR\": %s" % (where, s))
    if uses_wrangler or re.search(r"(^|\s)wr\s", run):
        for var in ("work", "home"):
            if not re.search(r'^\s*%s="\$\(mktemp -d -p "\$RUNNER_TEMP"\)"\s*$' % var, run, re.M):
                bad.append("%s: %s is not a fresh empty directory from mktemp -d -p \"$RUNNER_TEMP\"" % (where, var))
if wrangler_lines < 2:
    bad.append("collected %d Wrangler invocation lines (want at least 2: the project step and the publish step)" % wrangler_lines)
if bad:
    print("\n".join(sorted(set(bad)))); sys.exit(1)
print("ok: all %d steps (%d before the Doppler fetch, %d after) run no repository file; %d Wrangler invocations are scrubbed" % (len(bodies), fetch[0], len(bodies) - fetch[0] - 1, wrangler_lines))
PY

g() { python3 -I "$W/guard.py" "$1" >"$W/out" 2>&1; }
WF="${DEPLOY_WORKFLOW:-$ROOT/.github/workflows/deploy.yml}"
if g "$WF"; then echo "PASS: $(cat "$W/out")"; else
    echo "FAIL: deploy.yml: $(cat "$W/out")"
    fail=1
fi

# Negative cases: plant a step in a copy; the guard must fail.
# plant <marker-line-prefix> <before|after> <text>: before = above the marker line, after = below it
plant() {
    python3 -I - "$WF" "$W/mut.yml" "$1" "$2" "$3" <<'PY'
import sys
src, dst, marker, where, step = sys.argv[1:6]
lines = open(src).read().split("\n")
idx = [i for i, l in enumerate(lines) if l.startswith(marker)]
assert len(idx) == 1, (marker, idx)
i = idx[0]
add = step.replace("\\n", "\n").split("\n")
if where == "before":
    lines[i:i] = add + [""]
else:
    lines[i + 1:i + 1] = [""] + add
open(dst, "w").write("\n".join(lines))
PY
}
AFTER='          names: CLOUDFLARE_API_TOKEN,CLOUDFLARE_ACCOUNT_ID'
BEFORE='      - name: Set up Node.js'
neg() { # neg <marker> <before|after> <step text>
    if plant "$1" "$2" "$3" && g "$W/mut.yml"; then
        echo "FAIL: planted step not detected ($2): ${3//\\n/ | }"
        fail=1
    else echo "PASS: planted step detected ($2): ${3//\\n/ | } ($(head -n1 "$W/out"))"; fi
}
# every run-a-repository-file case, planted BEFORE the fetch (the old hole) and AFTER it
for where in before after; do
    marker="$BEFORE"
    [ "$where" = after ] && marker="$AFTER"
    for s in \
        '      - name: x\n        run: scripts/check-site.sh' \
        '      - name: x\n        run: SKIP_BUILD=1 DIST=site bash scripts/check-site.sh' \
        '      - name: x\n        run: bash scripts/anything.sh' \
        '      - name: x\n        run: |\n          set -e\n          ./run-me' \
        '      - name: x\n        run: python3 helper.py' \
        '      - name: x\n        run: node deploy/script.js' \
        '      - name: x\n        run: npm run build' \
        '      - name: x\n        run: npm ci' \
        '      - name: x\n        run: npm ci --ignore-scripts --no-audit --no-fund --foreground-scripts' \
        '      - name: x\n        run: source env.sh' \
        '      - name: x\n        uses: ./.github/actions/local' \
        '      - name: x\n        run: sh -c "id"' \
        '      - name: x\n        run: $GITHUB_WORKSPACE/tool' \
        '      - name: x\n        run: echo "BASH_ENV=/x" >> "$GITHUB_ENV"' \
        '      - name: x\n        run: echo "NODE_OPTIONS=--require /x" >> $GITHUB_ENV' \
        '      - name: x\n        run: echo "/x" >> "$GITHUB_PATH"' \
        '      - name: x\n        run: printf y | tee -a "${GITHUB_ENV}"' \
        '      - name: x\n        shell: python3 {0}\n        run: print(1)' \
        '      - name: x\n        env:\n          BASH_ENV: /x\n        run: echo hi' \
        '      - name: x\n        env:\n          NODE_OPTIONS: --require=/x\n        run: echo hi' \
        '      - name: x\n        env:\n          WRANGLER_CONFIG: /x\n        run: echo hi'; do
        neg "$marker" "$where" "$s"
    done
done

# Wrangler must be scrubbed, in an empty directory, with the site by "$SITE_DIR".
SETUP='        run: |\n          set -euo pipefail\n          work="$(mktemp -d -p "$RUNNER_TEMP")"\n          home="$(mktemp -d -p "$RUNNER_TEMP")"\n'
ENVI='env -i PATH="$PATH" HOME="$home" CI=true WRANGLER_SEND_METRICS=false CLOUDFLARE_API_TOKEN="$CLOUDFLARE_API_TOKEN" CLOUDFLARE_ACCOUNT_ID="$CLOUDFLARE_ACCOUNT_ID"'
fn() { printf '          wr() { (cd "$work" && %s "$PINNED_WRANGLER" "$@"); }' "$1"; }
for s in \
    "      - name: x\n${SETUP}          \"\$PINNED_WRANGLER\" pages project list --json" \
    "      - name: x\n${SETUP}$(fn "")" \
    "      - name: x\n${SETUP}$(fn "${ENVI/HOME=\"\$home\"/HOME=\"\$HOME\"}")" \
    "      - name: x\n${SETUP}$(fn "$ENVI NODE_OPTIONS=--require=x")" \
    "      - name: x\n${SETUP}$(fn "${ENVI/ CLOUDFLARE_ACCOUNT_ID=\"\$CLOUDFLARE_ACCOUNT_ID\"/}")" \
    "      - name: x\n${SETUP}$(fn "$ENVI" | sed 's/cd "$work"/cd deploy/')" \
    "      - name: x\n        run: |\n          set -e\n          work=\"\$(mktemp -d)\"\n          home=\"\$(mktemp -d -p \"\$RUNNER_TEMP\")\"\n$(fn "$ENVI")" \
    "      - name: x\n${SETUP}$(fn "$ENVI")\n          wr pages deploy site"; do
    neg "$AFTER" after "$s"
done

# A correctly scrubbed Wrangler step, and a step of plain system tools, are accepted.
GOOD="      - name: x\n${SETUP}$(fn "$ENVI")\n          wr pages deploy \"\$SITE_DIR\" --project-name p"
if plant "$AFTER" after "$GOOD" && g "$W/mut.yml"; then echo "PASS: a scrubbed Wrangler step is accepted"; else
    echo "FAIL: scrubbed Wrangler step rejected: $(cat "$W/out")"
    fail=1
fi
if plant "$BEFORE" before '      - name: x\n        run: |\n          set -euo pipefail\n          echo "$(date -u)" | sha256sum | cut -d" " -f1' && g "$W/mut.yml"; then echo "PASS: a step of plain system tools is accepted"; else
    echo "FAIL: plain system-tool step rejected: $(cat "$W/out")"
    fail=1
fi

# The deploy job's inline re-check, run for real: the step "Check the download
# against the verify job" is cut out of the workflow and run in a scratch directory
# against a site directory and a file list. 404.html must be in the list and on disk.
python3 -I - "$WF" "$W/recheck.sh" <<'PY'
import re, sys
lines = open(sys.argv[1]).read().split("\n")
i = next((k for k, l in enumerate(lines) if l.strip() == "- name: Check the download against the verify job"), None)
if i is None:
    sys.exit("recheck step not found")
j = next(k for k in range(i, len(lines)) if re.match(r"        run: \|\s*$", lines[k]))
body = []
for l in lines[j + 1:]:
    if l.strip() and not l.startswith("          "):
        break
    body.append(l[10:])
open(sys.argv[2], "w").write("\n".join(body) + "\n")
PY
if [ ! -s "$W/recheck.sh" ]; then
    echo "FAIL: could not extract the inline re-check step"
    fail=1
else
    mkdir -p "$W/rc"
    recheck() { # recheck <name> <file-list> <site-files...>: run the step with a site dir holding those files
        local name="$1" list="$2" d="$W/rc/$1" f
        shift 2
        rm -rf -- "$d"
        mkdir -p "$d/site"
        for f in "$@"; do
            mkdir -p "$d/site/$(dirname "$f")"
            printf 'content of %s\n' "$f" >"$d/site/$f"
        done
        # the digest over the list the step is given, hashed over what is on disk
        local dg
        dg="$(cd "$d/site" && printf '%s\n' "$list" | LC_ALL=C sort | xargs -d '\n' sha256sum 2>/dev/null | sha256sum | cut -d' ' -f1)"
        (cd "$d" && WANT_FILES="$list" WANT_DIGEST="$dg" bash "$W/recheck.sh") >"$W/out" 2>&1
    }
    ALL='index.html
404.html
copy.js
_headers
chiefgyk3d/index.html'
    NO404='index.html
copy.js
_headers
chiefgyk3d/index.html'
    if recheck full "$ALL" index.html 404.html copy.js _headers chiefgyk3d/index.html; then echo "PASS: inline re-check accepts the full file set with 404.html"; else
        echo "FAIL: inline re-check rejected the full set: $(tail -n2 "$W/out")"
        fail=1
    fi
    if recheck nolist "$NO404" index.html copy.js _headers chiefgyk3d/index.html; then
        echo "FAIL: inline re-check accepted a file list without 404.html"
        fail=1
    else echo "PASS: inline re-check refuses a file list without 404.html ($(grep -m1 'must hold' "$W/out"))"; fi
    if recheck nofile "$ALL" index.html copy.js _headers chiefgyk3d/index.html; then
        echo "FAIL: inline re-check accepted a download without 404.html"
        fail=1
    else echo "PASS: inline re-check refuses a download without 404.html"; fi
    if recheck extra "$ALL" index.html 404.html copy.js _headers chiefgyk3d/index.html extra.txt; then
        echo "FAIL: inline re-check accepted an extra file"
        fail=1
    else echo "PASS: inline re-check refuses an extra file"; fi
    if recheck dup "$ALL
404.html" index.html 404.html copy.js _headers chiefgyk3d/index.html; then
        echo "FAIL: inline re-check accepted a repeated 404.html"
        fail=1
    else echo "PASS: inline re-check refuses a repeated 404.html"; fi
fi

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
