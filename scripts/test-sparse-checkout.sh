#!/usr/bin/env bash
# Guard: every file a deploy-workflow script reads must be in that job's
# sparse-checkout list. For each job that checks out sparsely, this copies ONLY
# the files the list selects into an empty directory and runs the job's script
# there. A script that needs a file the list omits fails here, not in a deploy.
# Negative cases drop one list entry at a time and require the run to fail.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WF="${DEPLOY_WORKFLOW:-$ROOT/.github/workflows/deploy.yml}"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
fail=0

cat >"$W/mat.py" <<'PY'
# mat.py <repo> <workflow> <job> <outdir> [drop-entry]
# Copies the tracked files that the job's sparse-checkout list selects.
import re, shutil, subprocess, sys, pathlib
repo, wf, job, out = sys.argv[1:5]
drop = sys.argv[5] if len(sys.argv) > 5 else None
lines = open(wf).read().split("\n")
s = next((i for i, l in enumerate(lines) if re.fullmatch(r"  %s:\s*" % re.escape(job), l)), None)
if s is None:
    print("no job " + job); sys.exit(2)
e = next((i for i in range(s + 1, len(lines)) if re.fullmatch(r"  [A-Za-z0-9_-]+:\s*", lines[i])), len(lines))
entries = []
i = s
while i < e:
    m = re.match(r"(\s+)sparse-checkout:\s*(.*)$", lines[i])
    if m:
        if m.group(2).strip() in ("|", ">", "|-", ">-"):
            ind = len(m.group(1))
            i += 1
            while i < e and (lines[i].strip() == "" or len(lines[i]) - len(lines[i].lstrip()) > ind):
                if lines[i].strip() and not lines[i].strip().startswith("#"):
                    entries.append(lines[i].strip())
                i += 1
            continue
        entries.append(m.group(2).strip())
    i += 1
if not entries:
    print("job %s has no sparse-checkout list" % job); sys.exit(2)
if drop:
    if drop not in entries:
        print("no entry %r in %r" % (drop, entries)); sys.exit(2)
    entries.remove(drop)
def rx(p):
    p = p.lstrip("/")
    dirp = p.endswith("/")
    r = re.escape(p.rstrip("/")).replace(r"\*", "[^/]*")
    return re.compile("^" + r + ("/.*" if dirp else "(/.*)?") + "$")
rxs = [rx(p) for p in entries]
files = subprocess.run(["git", "-C", repo, "ls-files"], check=True, capture_output=True, text=True).stdout.split("\n")
n = 0
for f in files:
    if f and any(r.match(f) for r in rxs):
        d = pathlib.Path(out) / f
        d.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(pathlib.Path(repo) / f, d)
        n += 1
print("\n".join(entries))
sys.stderr.write("copied %d files\n" % n)
PY

DIST="$W/site" bash "$ROOT/scripts/build-site.sh" >/dev/null || {
    echo "build failed"
    exit 1
}

# run_job <job> <outdir> -> exit status of the job's script in the sparse dir
run_job() {
    case "$1" in
        verify) (cd "$2" && SKIP_BUILD=1 DIST="$W/site" bash scripts/check-site.sh) ;;
        # The credentialed job runs no repository script: it needs only the
        # lockfile directory for `npm ci`.
        deploy) (cd "$2" && test -f deploy/package.json && test -f deploy/package-lock.json) ;;
        smoke)
            # Nothing listens on port 1: a script that has every file it reads gets as
            # far as the request and fails there (exit 1). Exit 2 means a missing file.
            (cd "$2" && cp -a "$W/site" site && SMOKE_ARTIFACT_DIR=site bash scripts/smoke-site.sh http://127.0.0.1:1)
            ;;
        gate) (cd "$2" && bash scripts/wait-for-ci-green.sh) ;;
    esac
}
verdict() { # job out rc -> 0 when the script found every file it needs
    case "$1" in
        verify | deploy) [ "$3" = 0 ] ;;
        smoke) [ "$3" = 1 ] && grep -q '^SMOKE FAILED$' "$2" ;; # got as far as the request, which nothing answers
        gate) [ "$3" = 2 ] && grep -q '^usage:' "$2" ;;         # reached the script's own usage check
    esac
}

# The list entries each job's script reads (as written in the workflow).
required() {
    case "$1" in
        gate) echo "scripts/wait-for-ci-green.sh" ;;
        verify) echo "/scripts/check-site.sh /scripts/site-manifest.sh /scripts/people.txt /scripts/allowed-hosts.txt /scripts/allowed-links.txt /scripts/allowed-images.txt /*signature.html" ;;
        deploy) echo "/deploy/" ;;
        smoke) echo "/scripts/smoke-site.sh /scripts/site-manifest.sh /scripts/people.txt" ;;
    esac
}

jobs_seen=0
for job in gate verify deploy smoke; do
    D="$W/sp-$job"
    rm -rf -- "$D"
    mkdir -p "$D"
    python3 -I "$W/mat.py" "$ROOT" "$WF" "$job" "$D" >"$W/entries" 2>"$W/err" || {
        echo "FAIL: $job: $(cat "$W/entries" "$W/err")"
        fail=1
        continue
    }
    jobs_seen=$((jobs_seen + 1))
    if [ "$job" = deploy ] && [ "$(tr '\n' ' ' <"$W/entries")" != "/deploy/ " ]; then
        echo "FAIL: the credentialed deploy job may check out only /deploy/, not: $(tr '\n' ' ' <"$W/entries")"
        fail=1
    fi
    run_job "$job" "$D" >"$W/out" 2>&1
    rc=$?
    if verdict "$job" "$W/out" "$rc"; then
        echo "PASS: $job runs with only its sparse list ($(wc -l <"$W/entries") entries, $(cat "$W/err"))"
    else
        echo "FAIL: $job script failed with only its sparse list (rc=$rc)"
        head -5 "$W/out"
        fail=1
    fi
    # Drop each entry a script reads, one at a time: the run must then fail.
    set -f
    for entry in $(required "$job"); do
        rm -rf -- "$D"
        mkdir -p "$D"
        python3 -I "$W/mat.py" "$ROOT" "$WF" "$job" "$D" "$entry" >/dev/null 2>"$W/err" || {
            echo "FAIL: $job: cannot drop $entry ($(cat "$W/err"))"
            fail=1
            continue
        }
        run_job "$job" "$D" >"$W/out" 2>&1
        rc=$?
        if verdict "$job" "$W/out" "$rc"; then
            echo "FAIL: $job still works without '$entry' (the guard does not bite)"
            fail=1
        else echo "PASS: $job fails without '$entry'"; fi
    done
    set +f
done
[ "$jobs_seen" = 4 ] || {
    echo "FAIL: expected 4 jobs with sparse lists, saw $jobs_seen"
    fail=1
}

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
