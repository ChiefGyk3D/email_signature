#!/usr/bin/env bash
# PRIMARY CONTROL: exact pinning. The deploy job header and every step are hashed
# over their exact text and compared, in order, with the reviewed digests in
# scripts/deploy-steps.sha256; adding, removing, reordering or changing a step fails
# until that file is updated in the same reviewed change. The text scan below is a
# second layer. `bash scripts/test-deploy-workflow.sh --print-digests` prints the
# lines for the file.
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
#   - each run: block is read line by line with a quote-aware comment stripper (a #
#     inside quotes or in the middle of a word is not a comment, quote state carries
#     across lines), and every command position must hold a word from an exact list;
#   - every remote `uses:` reference must be one of five exact, fully pinned references
#     listed in the guard (a new action or a new pin is a reviewed change to that list).
# Usage: test-deploy-workflow.sh   (checks the real file, then proves the guard
# bites by planting each forbidden step in a copy).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf -- "$W"' EXIT
fail=0

cat >"$W/guard.py" <<'PY'
import re, sys


RESERVED = {"if", "then", "else", "elif", "do", "while", "until", "!", "{", "time"}
ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*\+?=")
REDIR = re.compile(r"\d*(<<<|<<|>>|>&|&>|>|<)")


class Scan:
    """Quote-aware walk of shell text (quote state carried across lines).
    out: the text with every real comment removed (a # inside quotes or in the
    middle of a word is not a comment). cmds: the words in command position
    (statement starts, after ; & | ( $( and the reserved words if/then/do/...).
    probs: constructs the walk does not model (backticks, here-documents, an
    unterminated quote), which the guard treats as failures."""

    def __init__(s, text):
        s.t, s.n, s.out, s.cmds, s.probs, s.redirs, s.cmdtexts, s.assigns = text, len(text), [], [], [], [], [], []
        s.run(0, None)

    def pe(s, i):
        """Index of the } that closes the parameter expansion starting at i. The text up to
        it may only be a plain name with an optional operator and plain characters: a
        command substitution, a backtick, a quote, a backslash or a nested brace inside it
        is refused (a second command could hide in a default value, and a } inside it
        would end the scan early). ${!x} is refused as indirect expansion."""
        j = s.t.find("}", i)
        if j < 0:
            s.probs.append("unterminated parameter expansion")
            return s.n - 1
        inner = s.t[i + 2:j]
        if inner.startswith("!"):
            s.probs.append("indirect expansion")
        if re.search(r"\$\(|`|['\"\\{]", inner):
            s.probs.append("command substitution, quote or nested brace inside a parameter expansion")
        return j

    def dq(s, i):
        t, n = s.t, s.n
        while i < n:
            c = t[i]
            if c == "\\":
                s.out.append(t[i:i + 2]); i += 2
            elif c == '"':
                s.out.append(c)
                return i + 1
            elif c == "`":
                s.probs.append("backtick command substitution"); s.out.append(c); i += 1
            elif t.startswith("$((", i):
                j = t.find("))", i)
                if j < 0:
                    s.probs.append("unterminated arithmetic"); j = n - 2
                s.out.append(t[i:j + 2]); i = j + 2
            elif t.startswith("$(", i):
                s.out.append("$(")
                i = s.run(i + 2, ")")
            elif t.startswith("${", i):
                j = s.pe(i)
                s.out.append(t[i:j + 1]); i = j + 1
            else:
                s.out.append(c); i += 1
        s.probs.append("unterminated double quote")
        return i

    def run(s, i, closer):
        t, n, out = s.t, s.n, s.out
        st = dict(expect=True, word="", in_word=False, redir=False, case=False, ws=0, cur=None, curw=None, pa=None, pn=[], pre=False)

        def close_cmd():
            # the simple command that started at st["cur"] ends here: keep its word and its exact text
            if st["cur"] is not None:
                s.cmdtexts.append((st["curw"], "".join(out[st["cur"]:]).strip(), st["pre"]))
                st["cur"] = None
            elif st["pa"] is not None:
                s.assigns.extend(st["pn"])      # assignments with no command after them
            st["pa"], st["pn"], st["pre"] = None, [], False

        def begin():
            if not st["in_word"]:
                st["ws"] = len(out)

        def finish(close_next):
            if not st["in_word"]:
                return
            w, st["word"], st["in_word"] = st["word"], "", False
            if st["redir"]:
                s.redirs.append((st["redir"], "".join(out[st["ws"]:])))
                st["redir"] = False
                return
            if re.fullmatch(r"\d+", w):
                return
            if not st["expect"]:
                if st["case"] and w == "in":
                    st["case"], st["expect"] = False, True
                return
            if ASSIGN.match(w):
                # a prefix of a later command: that command's recorded text starts here
                if st["pa"] is None:
                    st["pa"] = st["ws"]
                st["pn"] = st["pn"] + [w.split("=")[0].rstrip("+")]
                return
            if close_next and closer != ")":
                return          # a case pattern such as  index[.]html)
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*\(\)", w):
                w = w[:-2]
            s.cmds.append(w)
            if w not in RESERVED:
                st["pre"] = st["pa"] is not None
                st["cur"], st["curw"] = (st["pa"] if st["pa"] is not None else st["ws"]), w
                st["pa"], st["pn"] = None, []
            if w == "case":
                st["case"] = True
            st["expect"] = w in RESERVED

        while i < n:
            c = t[i]
            if c == "\\":
                if t[i + 1:i + 2] == "\n":
                    finish(False); out.append(" "); i += 2
                else:
                    begin()
                    out.append(t[i:i + 2]); st["word"] += "Q"; st["in_word"] = True; i += 2
            elif c == "'":
                j = t.find("'", i + 1)
                if j < 0:
                    s.probs.append("unterminated single quote"); j = n - 1
                begin()
                out.append(t[i:j + 1]); st["word"] += "Q"; st["in_word"] = True; i = j + 1
            elif c == '"':
                begin()
                out.append(c); st["word"] += "Q"; st["in_word"] = True
                i = s.dq(i + 1)
            elif c == "`":
                s.probs.append("backtick command substitution"); out.append(c); i += 1
            elif c == "#" and not st["in_word"]:
                while i < n and t[i] != "\n":
                    i += 1
            elif t.startswith("$((", i):
                j = t.find("))", i)
                if j < 0:
                    s.probs.append("unterminated arithmetic"); j = n - 2
                begin()
                out.append(t[i:j + 2]); st["word"] += "Q"; st["in_word"] = True; i = j + 2
            elif t.startswith("$(", i):
                begin()
                out.append("$("); st["word"] += "Q"; st["in_word"] = True
                keep = dict(st)
                i = s.run(i + 2, ")")
                st.update(keep)
            elif t.startswith("${", i):
                begin()
                j = s.pe(i)
                out.append(t[i:j + 1]); st["word"] += "Q"; st["in_word"] = True; i = j + 1
            elif c in " \t":
                finish(False); out.append(c); i += 1
            elif c == "\n":
                finish(False); close_cmd(); out.append(c); st["expect"] = True; i += 1
            elif c in ";&|" and not (c == "&" and REDIR.match(t, i)):
                finish(False); close_cmd()
                j = i
                while j < n and t[j] in ";&|":
                    j += 1
                out.append(t[i:j]); st["expect"] = True; i = j
            elif c == "(":
                finish(False); close_cmd()
                out.append(c)
                keep = dict(st)
                i = s.run(i + 1, ")")
                st.update(keep)
                st["expect"], st["in_word"], st["word"] = False, False, ""
            elif c == ")":
                finish(True); close_cmd()
                out.append(c)
                if closer == ")":
                    return i + 1
                st["expect"] = True      # end of a case pattern
                i += 1
            else:
                m = REDIR.match(t, i) if c in "<>&" or (c.isdigit() and not st["in_word"]) else None
                if m:
                    if m.group(1) == "<<":
                        s.probs.append("here-document")
                    finish(False)
                    if st["expect"] and st["cur"] is None and st["pa"] is None:
                        st["pa"] = len(out)     # a redirection before the command word
                    st["redir"], st["in_word"], st["word"] = m.group(1), False, ""
                    out.append(m.group(0)); i = m.end()
                    st["in_word"] = False
                    # the target word that follows is a file or descriptor, not a command
                    continue
                begin()
                st["word"] += c; st["in_word"] = True; out.append(c); i += 1
        if closer:
            s.probs.append("unbalanced parenthesis")
        finish(False); close_cmd()
        return i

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

# STRUCTURE of the whole file: nothing outside the reviewed text of the deploy job may
# reach its credentialed steps. No top-level env or defaults, no defaults on the deploy
# job, one reviewed job-level env on it, no job that calls a reusable workflow, only the
# four known jobs, deploy needs exactly gate and verify, and no environment key that
# loads code (BASH_ENV, NODE_OPTIONS, LD_PRELOAD, PATH, WRANGLER_* ...) anywhere in the file.
struct_bad = []
TOP_OK = {"name", "on", "permissions", "concurrency", "jobs"}
JOBS_OK = ["gate", "verify", "deploy", "smoke"]
DEPLOY_ENV_OK = {"CLOUDFLARE_PAGES_PROJECT", "PINNED_WRANGLER", "SITE_DIR"}
FILE_FORBIDDEN_ENV = re.compile(r"^(BASH_ENV|ENV|NODE_OPTIONS|NODE_PATH|NODE_[A-Z0-9_]*|LD_PRELOAD|LD_LIBRARY_PATH|LD_[A-Z0-9_]*|PATH|SHELL|IFS|NPM_CONFIG_[A-Z0-9_]*|NPM_[A-Z0-9_]*|WRANGLER_[A-Z0-9_]*)$")
cur_job = None
job_keys = {}
jobs_seen = []
in_jobs = False
for l in text:
    m = re.match(r"^([A-Za-z_][A-Za-z0-9_-]*):", l)
    if m:
        in_jobs = m.group(1) == "jobs"
        if m.group(1) not in TOP_OK:
            struct_bad.append("top-level key '%s' is not allowed (env and defaults would reach every job)" % m.group(1))
        continue
    if in_jobs:
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", l)
        if m:
            cur_job = m.group(1)
            jobs_seen.append(cur_job)
            job_keys[cur_job] = []
            continue
        m = re.match(r"^    ([A-Za-z_-]+):", l)
        if m and cur_job:
            job_keys[cur_job].append(m.group(1))
    m = re.match(r"^\s+([A-Za-z_][A-Za-z0-9_]*):(\s|$)", l)
    if m and FILE_FORBIDDEN_ENV.match(m.group(1)):
        struct_bad.append("key %s is not allowed anywhere in the workflow" % m.group(1))
if jobs_seen != JOBS_OK:
    struct_bad.append("jobs are %s (want exactly %s)" % (jobs_seen, JOBS_OK))
for jn, keys in job_keys.items():
    if "uses" in keys:
        struct_bad.append("job '%s' calls a reusable workflow (job-level uses)" % jn)
if "defaults" in job_keys.get("deploy", []):
    struct_bad.append("the deploy job has a defaults: key")
if job_keys.get("deploy", []).count("env") != 1:
    struct_bad.append("the deploy job must have exactly one job-level env block")
dep_env = set()
in_env = False
for l in job:
    if re.match(r"^    env:\s*$", l):
        in_env = True
        continue
    if in_env:
        m = re.match(r"^      ([A-Za-z_][A-Za-z0-9_]*):", l)
        if m:
            dep_env.add(m.group(1))
        elif l.strip() and not l.strip().startswith("#"):
            in_env = False
if dep_env != DEPLOY_ENV_OK:
    struct_bad.append("the deploy job env holds %s (want %s)" % (sorted(dep_env), sorted(DEPLOY_ENV_OK)))
if not any(l.rstrip() == "    needs: [gate, verify]" for l in job):
    struct_bad.append("the deploy job must have exactly 'needs: [gate, verify]'")

# EXACT PINNING (the primary control). Every part of the deploy job, the job header
# and each step, is hashed over its exact text (trailing whitespace stripped, and the
# blank and comment lines that sit between two steps left out) and compared, in order,
# with the reviewed digests in scripts/deploy-steps.sha256. Adding, removing,
# reordering or changing a step fails until that file is updated in the same change,
# which makes the update the reviewed act. The text scan below is a second layer.
import hashlib
def pin_text(lines):
    out = [l.rstrip() for l in lines]
    while out and (not out[-1].strip() or re.match(r"\s*#", out[-1])):
        out.pop()
    return "\n".join(out) + "\n"
def pin_label(lines):
    for l in lines:
        m = re.match(r"\s+(?:- )?name:\s*(.*?)\s*$", l)
        if m:
            return m.group(1)
        m = re.match(r"\s+(?:- )?uses:\s*(\S+)", l)
        if m:
            return "uses " + m.group(1).split("@")[0]
    return "(unnamed step)"
first_step = next((k for k, l in enumerate(job) if re.match(r"      - ", l)), len(job))
pinned = [("whole file", hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest()),
          ("job header", hashlib.sha256(pin_text(job[:first_step]).encode()).hexdigest())]
for st_lines in steps:
    pinned.append((pin_label(st_lines), hashlib.sha256(pin_text(st_lines).encode()).hexdigest()))
mode = sys.argv[2] if len(sys.argv) > 2 else "scan"
if mode == "commands":
    for st_lines in steps:
        b = "\n".join(st_lines)
        run_txt, in_run = "", False
        for l in st_lines:
            mm = re.match(r"\s+(?:- )?run:\s*(.*)$", l)
            if mm:
                run_txt, in_run = mm.group(1) + "\n", True
            elif in_run:
                if re.match(r"\s{8}[A-Za-z_-]+:", l):
                    break
                run_txt += l + "\n"
        for w, tx, _pre in Scan(run_txt).cmdtexts:
            print("%s\t%s" % (w, tx.replace("\n", "\\n")))
    sys.exit(0)
if mode == "print":
    for label, dg in pinned:
        print("%s  %s" % (dg, label))
    sys.exit(0)
digest_bad = []
if mode in ("digest", "all"):
    want = []
    try:
        for l in open(sys.argv[3]).read().split("\n"):
            if not l.strip() or l.startswith("#"):
                continue
            m = re.fullmatch(r"([0-9a-f]{64})  (.+)", l)
            if not m:
                digest_bad.append("deploy-steps: unreadable line: %s" % l[:60])
            else:
                want.append((m.group(2), m.group(1)))
    except OSError as e:
        digest_bad.append("deploy-steps: cannot read the reviewed digest file: %s" % e)
    for what, lst in (("the reviewed digest file", want), ("the workflow", pinned)):
        names = [x[0] for x in lst]
        for nm in sorted(set(n for n in names if names.count(n) > 1)):
            digest_bad.append("deploy-steps: step id '%s' appears more than once in %s" % (nm, what))
    for i in range(max(len(pinned), len(want))):
        have = pinned[i] if i < len(pinned) else None
        rev = want[i] if i < len(want) else None
        if have is None:
            digest_bad.append("deploy-steps: reviewed step %d '%s' (%s) is missing from the workflow (removed)" % (i, rev[0], rev[1]))
        elif rev is None:
            digest_bad.append("deploy-steps: step %d '%s' (%s) is not in the reviewed list (added)" % (i, have[0], have[1]))
        elif have[0] != rev[0]:
            digest_bad.append("deploy-steps: position %d holds '%s' (%s) but the reviewed list has '%s' (%s) (added, removed or reordered)" % (i, have[0], have[1], rev[0], rev[1]))
        elif have[1] != rev[1]:
            digest_bad.append("deploy-steps: step '%s' changed: reviewed digest %s, found %s" % (have[0], rev[1], have[1]))
    if mode == "digest":
        if digest_bad:
            print("\n".join(digest_bad)); sys.exit(1)
        print("ok: %d deploy job parts match the reviewed digests" % len(pinned)); sys.exit(0)

fetch = [i for i, b in enumerate(bodies) if "/.github/actions/doppler-secrets@" in b]
if len(fetch) != 1:
    print("want exactly one Doppler fetch step, found %d" % len(fetch)); sys.exit(2)
if fetch[0] < 3 or len(bodies) - fetch[0] < 4:
    print("want steps before and after the Doppler fetch, found %d before and %d after" % (fetch[0], len(bodies) - fetch[0] - 1)); sys.exit(2)

SCRIPT_EXEMPT = "copy.js"          # a data string in a file-name check, never executed
FIXED_LINES = {"npm ci --ignore-scripts --no-audit --no-fund"}
FORBIDDEN_ENV = re.compile(r"^(BASH_ENV|ENV|NODE_[A-Z0-9_]*|NPM_[A-Z0-9_]*|LD_[A-Z0-9_]*|PATH|SHELL|IFS|WRANGLER_[A-Z0-9_]*)$")
WR_ALLOWED = {"PATH", "HOME", "CI", "WRANGLER_SEND_METRICS", "CLOUDFLARE_API_TOKEN", "CLOUDFLARE_ACCOUNT_ID"}
# The only remote actions the credentialed job may use: exact references, each
# pinned to a full commit. A new action or a new pin is a reviewed change to this list.
ALLOWED_USES = {
    "step-security/harden-runner@46b06cea07f9e64621fdf066ba77ac6915163d43",
    "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1",
    "actions/setup-node@949feb2413d6458794dcd2491c4babbbce0c15c1",
    "actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333",
    "ChiefGyk3D/git-your-ship-together/.github/actions/doppler-secrets@b277b4832b81bd8c89caeb060c529d5f9bcf8ef0",
}
# The only words that may start a command in any run: of the deploy job (a
# statement start, or after ; & | ( $( or an if/then/while/do). A function the
# step defines (fail, wr) is listed by name. Anything else, a download tool, an
# interpreter, the dot builtin, fails here even when no other rule names it.
# The reviewed form of every command word that can take a script, a sub-command or an
# option that executes or writes: the whole simple command, as written in deploy.yml today
# (runs of white space count as one space). Any other form of these words fails, so
# sed -i/-f/e, find -exec/-delete, xargs with another command, jq -f/include/import,
# sort -o and the like are refused even though the word itself is allowed.
# echo, printf, [, [[, exit, fail and the shell keywords cannot run or write anything
# but their own output, so they are checked by the other rules only.
FORMS = {
    'set': [
        'set -euo pipefail',
    ],
    'npm': [
        'npm ci --ignore-scripts --no-audit --no-fund',
    ],
    'read': [
        'IFS= read -r f',
        'read -r page_total page_count <<<"$shape"',
        'IFS="$tab" read -r _ newest_id newest_conclusion <<<"$newest"',
    ],
    'sort': [
        'LC_ALL=C sort -u',
        'LC_ALL=C sort',
        'LC_ALL=C sort -t "$tab" -k1,1 -k2,2n',
    ],
    'wc': [
        'wc -l',
    ],
    'sed': [
        "sed 's/^/f /'",
        "sed -n 's#/[^/]*$##p'",
        "sed 's/^/d /'",
        "sed 's/^/ | /'",
        "sed '/^$/d'",
        "sed -n '$p'",
    ],
    'cd': [
        'cd site',
        'cd "$work"',
    ],
    'find': [
        "find . -mindepth 1 -printf '%y %P\\n'",
    ],
    'tr': [
        "tr -c '[:print:]\\n' '?'",
    ],
    'xargs': [
        "xargs -d '\\n' sha256sum",
    ],
    'sha256sum': [
        'sha256sum',
    ],
    'cut': [
        "cut -d' ' -f1",
    ],
    'gh': [
        'gh api "repos/$GITHUB_REPOSITORY/commits/$DEFAULT_BRANCH" --jq .sha',
        'gh api "repos/$GITHUB_REPOSITORY/actions/workflows/ci.yml/runs?head_sha=$GITHUB_SHA&event=push&branch=$DEFAULT_BRANCH&per_page=100&page=$page"',
    ],
    'jq': [
        'jq -r \'if (type == "object") and ((.workflow_runs | type) == "array") and ((.total_count | type) == "number") and (.total_count >= 0) and (.total_count == (.total_count | floor)) then "\\(.total_count | floor) \\(.workflow_runs | length)" else "bad" end\'',
        'jq -r --arg s "$GITHUB_SHA" --arg b "$DEFAULT_BRANCH" \'.workflow_runs[] | select(.event == "push" and .head_branch == $b and .head_sha == $s) | [(.run_started_at // "9999-12-31T23:59:59Z"), ((.id // 0) | tostring), (.conclusion // "-")] | @tsv\'',
        'jq -e --arg n "$CLOUDFLARE_PAGES_PROJECT" \'any(.[]; .["Project Name"] == $n)\' >/dev/null',
    ],
    'mktemp': [
        'mktemp -d -p "$RUNNER_TEMP"',
    ],
    'env': [
        'env -i PATH="$PATH" HOME="$home" CI=true WRANGLER_SEND_METRICS=false CLOUDFLARE_API_TOKEN="$CLOUDFLARE_API_TOKEN" CLOUDFLARE_ACCOUNT_ID="$CLOUDFLARE_ACCOUNT_ID" "$PINNED_WRANGLER" "$@"',
    ],
    'wr': [
        'wr',
        'wr pages project list --json',
        'wr pages project create "$CLOUDFLARE_PAGES_PROJECT" --production-branch "$PRODUCTION_BRANCH"',
        'wr pages deploy "$SITE_DIR" --project-name "$CLOUDFLARE_PAGES_PROJECT" --branch "$BRANCH" --commit-hash "$COMMIT_SHA" --commit-message "Deploy ${COMMIT_SHA}"',
    ],
}
def norm_form(x):
    return re.sub(r"\s+", " ", x).strip()
# Variable names the reviewed deploy job assigns on their own (no command after the assignment).
# An assignment before a command word is only allowed inside a reviewed form in FORMS.
ASSIGNED = {
    "cjs",
    "got",
    "have",
    "hdr",
    "head",
    "home",
    "idx",
    "lines",
    "listing",
    "missing",
    "more",
    "newest",
    "newest_conclusion",
    "newest_id",
    "nf",
    "page",
    "people",
    "rc",
    "runs",
    "seen",
    "shape",
    "tab",
    "total",
    "want",
    "work",
}
FREE_CMDS = {"echo", "printf", "exit", "[", "[[", "fail", "if", "then", "else", "elif", "fi", "while", "do", "done", "case", "esac", "{", "}"}
ALLOWED_CMDS = FREE_CMDS | set(FORMS)
# Where a redirection may write (reviewed literals, exact text).
ALLOWED_REDIR_TARGETS = {"/dev/null", '"$GITHUB_OUTPUT"'}
# The one reviewed wr() definition (exact text, one line).
WR_LINE = 'wr() { (cd "$work" && env -i PATH="$PATH" HOME="$home" CI=true WRANGLER_SEND_METRICS=false CLOUDFLARE_API_TOKEN="$CLOUDFLARE_API_TOKEN" CLOUDFLARE_ACCOUNT_ID="$CLOUDFLARE_ACCOUNT_ID" "$PINNED_WRANGLER" "$@"); }'
bad = list(digest_bad) + struct_bad
wrangler_lines = 0
writers = []

# job-level and step-level env keys, wherever they sit in the job
for l in job:
    m = re.match(r"\s+([A-Z_][A-Z0-9_]*):(\s|$)", l)
    if m and FORBIDDEN_ENV.match(m.group(1)):
        bad.append("env key %s is not allowed" % m.group(1))

for idx, b in enumerate(bodies):
    where = "step %d" % (idx + 1)
    lines = b.split("\n")
    # the run: block (text after the key, then every deeper-indented line) and the rest of the step
    run, run_at, run_to = "", None, None
    for k, l in enumerate(lines):
        mm = re.match(r"\s+(?:- )?run:\s*(.*)$", l)
        if mm:
            run, run_at = mm.group(1) + "\n", k
            run_to = len(lines)
            for q, r in enumerate(lines[k + 1:], k + 1):
                if re.match(r"\s{8}[A-Za-z_-]+:", r) or re.match(r"      - ", r):
                    run_to = q
                    break
                run += r + "\n"
            break
    rest = lines if run_at is None else lines[:run_at] + lines[run_to:]
    for l in rest:
        if re.search(r"GITHUB_(ENV|PATH)\b", l) and not l.strip().startswith("#"):
            bad.append("%s writes or names GITHUB_ENV/GITHUB_PATH: %s" % (where, l.strip()))
        if re.match(r"\s*(?:- )?uses:", l):
            ref = l.split("uses:", 1)[1].split("#", 1)[0].strip().strip("'\"")
            if ref.startswith(".") or ref.startswith("/") or "@" not in ref:
                bad.append("local action: " + ref)
            elif ref not in ALLOWED_USES:
                bad.append("%s: action %s is not in the allowlist" % (where, ref))
        elif re.search(r"\buses\s*:", l) and not l.strip().startswith("#"):
            bad.append("%s: a uses: key the guard cannot read: %s" % (where, l.strip()))
    if re.search(r"^\s+shell:", "\n".join(rest), re.M):
        bad.append("%s sets a custom shell" % where)
    if not run.strip():
        continue
    # One pass over the run text: a comment is removed only where the shell sees
    # one (never inside quotes or in the middle of a word), quote state carried
    # from line to line.
    sc = Scan(run)
    for pr in sc.probs:
        bad.append("%s: %s (the guard cannot read it)" % (where, pr))
    code_text = "".join(sc.out)
    for l in code_text.split("\n"):
        if re.search(r"GITHUB_(ENV|PATH)\b", l):
            bad.append("%s writes or names GITHUB_ENV/GITHUB_PATH: %s" % (where, l.strip()))
    for w in sc.cmds:
        if w not in ALLOWED_CMDS:
            bad.append("%s: command %s is not in the allowlist" % (where, w))
    for name in sc.assigns:
        if name not in ASSIGNED:
            bad.append("%s: assignment to %s is not a reviewed variable" % (where, name))
    for w, tx, pre in sc.cmdtexts:
        if pre and w not in FORMS:
            bad.append("%s: %s has an assignment or redirection before it: %s" % (where, w, tx[:100]))
        elif w in FORMS and norm_form(tx) not in FORMS[w]:
            bad.append("%s: %s is not a reviewed form: %s" % (where, w, tx[:100]))
    # Redirection: only reviewed literal targets. A target built from variables, or an
    # indirect expansion, could point at any file (the runner's env or path file included).
    for op, target in sc.redirs:
        if op == "<<<":
            continue
        if op in (">", ">>", "&>") and target in ALLOWED_REDIR_TARGETS:
            continue
        if op == ">&" and target in ("1", "2"):
            continue
        bad.append("%s: redirection %s %s is not to a reviewed literal target" % (where, op, target))
    # The whole wr() definition, and every line naming the pinned Wrangler, must equal
    # the reviewed text; no other env use, so nothing can ride along inside the function.
    wr_lines = 0
    for line in code_text.split("\n"):
        st_line = line.strip()
        if "PINNED_WRANGLER" in line or re.match(r"wr\s*\(\s*\)", st_line):
            if st_line != WR_LINE:
                bad.append("%s: a wr() definition or Wrangler call is not the reviewed text: %s" % (where, st_line))
            else:
                wr_lines += 1
    if sc.cmds.count("env") != wr_lines:
        bad.append("%s: env is used outside the reviewed wr() definition" % where)
    for line in code_text.split("\n"):
        if re.search(r"\bprintf\s+-v\b", line):
            bad.append("%s: printf -v writes a variable chosen at run time: %s" % (where, line.strip()))
        if re.search(r"\bsed\b[^|;&]*\s(-[A-Za-z]*i\b|--in-place)", line):
            bad.append("%s: sed edits a file in place: %s" % (where, line.strip()))
        if re.search(r"\bsort\b[^|;&]*\s(-[A-Za-z]*o\b|--output)", line):
            bad.append("%s: sort writes a file: %s" % (where, line.strip()))
    uses_wrangler = False
    for line in code_text.split("\n"):
        s = line.strip()
        if s in FIXED_LINES:
            continue
        code = line.replace("/dev/null", "NULL")
        if re.search(r"(^|[\s;&|(`\"'=])(\./|\.\./|/[A-Za-z]|scripts/|deploy/|\$GITHUB_WORKSPACE|\$\{GITHUB_WORKSPACE|\$\{\{\s*github\.workspace)", code):
            bad.append("%s: repo or absolute path in: %s" % (where, s))
        if re.search(r"\.(sh|py|js|mjs|cjs|rb|pl)\b", code.replace(SCRIPT_EXEMPT, "")):
            bad.append("%s: script file in: %s" % (where, s))
        if re.search(r"(^|[\s;&|(`])(bash|sh|source|python3?|node|npx|npm|pnpm|yarn|make|eval|exec)\s", code) or re.search(r"(^|[;&|(`{]|\bthen|\bdo|\belse)\s*\.\s", code):
            bad.append("%s: interpreter or source in: %s" % (where, s))
        if re.search(r"(^|[\s;&|(`])env\s", code) and '"$PINNED_WRANGLER"' not in code:
            bad.append("%s: env used to run something other than the pinned Wrangler: %s" % (where, s))
        if re.search(r"\bxargs\b", code) and not re.search(r"\bxargs( -d '\\n')? sha256sum\b", code):
            bad.append("%s: xargs runs something other than sha256sum: %s" % (where, s))
        if re.search(r"\bfind\b.*\s-(exec|execdir|ok|okdir|delete|fprint|fls)\b", code):
            bad.append("%s: find with an action: %s" % (where, s))
        if re.search(r"\bgh\b.*(\s-X\b|--method|\s-[fF]\b|--field|--raw-field|--input)", code):
            bad.append("%s: gh call that can write: %s" % (where, s))
        if re.search(r"\bjq\b.*(--rawfile|--slurpfile|--from-file|\s-f\b|\binput_filename\b|\bimport\b|\binclude\b)", code):
            bad.append("%s: jq reading a file: %s" % (where, s))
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
            if not re.search(r'^\s*%s="\$\(mktemp -d -p "\$RUNNER_TEMP"\)"\s*$' % var, code_text, re.M):
                bad.append("%s: %s is not a fresh empty directory from mktemp -d -p \"$RUNNER_TEMP\"" % (where, var))
    # a Wrangler call other than `pages project list` can change Cloudflare state
    if re.search(r"(^|[\s;&|(`])wr\s+(?!pages project list\b)\S", code_text) or re.search(r'"\$PINNED_WRANGLER"\s+(?!"\$@")\S', code_text):
        writers.append(idx)
if wrangler_lines < 2:
    bad.append("collected %d Wrangler invocation lines (want at least 2: the project step and the publish step)" % wrangler_lines)
# The freshness step (id: fresh) runs before the first Cloudflare write, holds only
# the job token, and every Cloudflare-writing step runs only when it said skip=false.
fresh_at = [i for i, b in enumerate(bodies) if re.search(r"^\s+id:\s*fresh\s*$", b, re.M)]
if len(fresh_at) != 1:
    bad.append("want exactly one freshness step (id: fresh), found %d" % len(fresh_at))
else:
    f = fresh_at[0]
    if not writers:
        bad.append("collected no Cloudflare-writing step (want the project step and the publish step)")
    for w in writers:
        if w < f:
            bad.append("step %d writes to Cloudflare and precedes the freshness step (step %d)" % (w + 1, f + 1))
        elif w == f:
            bad.append("the freshness step (step %d) must not write to Cloudflare" % (f + 1))
        elif not re.search(r"^\s+if:\s*steps\.fresh\.outputs\.skip != 'true'\s*$", bodies[w], re.M):
            bad.append("step %d writes to Cloudflare without the freshness gate (if: steps.fresh.outputs.skip != 'true')" % (w + 1))
    fb = bodies[f]
    if re.search(r"CLOUDFLARE|DOPPLER|PINNED_WRANGLER|\bwr\b", fb):
        bad.append("the freshness step (step %d) must hold no Cloudflare, Doppler or Wrangler value" % (f + 1))
    env_keys = set(re.findall(r"^\s{10}([A-Z_][A-Z0-9_]*):", fb, re.M))
    if env_keys != {"GH_TOKEN", "CI_RUN_ID", "DEFAULT_BRANCH"}:
        bad.append("the freshness step (step %d) env is %s (want GH_TOKEN, CI_RUN_ID, DEFAULT_BRANCH only)" % (f + 1, sorted(env_keys)))
    if "actions/workflows/ci.yml/runs?head_sha=" not in fb:
        bad.append("the freshness step (step %d) does not reselect the ci.yml runs of this commit" % (f + 1))
if bad:
    print("\n".join(sorted(set(bad)))); sys.exit(1)
print("ok: all %d steps (%d before the Doppler fetch, %d after) run no repository file; %d Wrangler invocations are scrubbed" % (len(bodies), fetch[0], len(bodies) - fetch[0] - 1, wrangler_lines))
PY

STEPS="${DEPLOY_STEPS_FILE:-$ROOT/scripts/deploy-steps.sha256}"
# g: the text scan only (the planted-step cases below test this layer on its own).
# gd: the digest check only. gall: both, as run on the real workflow.
g() { python3 -I "$W/guard.py" "$1" scan >"$W/out" 2>&1; }
gd() { python3 -I "$W/guard.py" "$1" digest "$STEPS" >"$W/dout" 2>&1; }
gall() { python3 -I "$W/guard.py" "$1" all "$STEPS" >"$W/out" 2>&1; }
WF="${DEPLOY_WORKFLOW:-$ROOT/.github/workflows/deploy.yml}"
# bash scripts/test-deploy-workflow.sh --print-digests prints the lines for scripts/deploy-steps.sha256
# ci.yml must keep running this test, in a step and a job that cannot be skipped or ignored, and
# the `CI green` job must fail when that job did not succeed. The step, the build job header and
# the gate job are also pinned by digest in scripts/ci-gate.sha256 (a change needs a security
# review of the diff, like the deploy job).
cat >"$W/ciguard.py" <<'PY'
import hashlib, re, sys

STEP_NAME_RE = re.compile(r"^      - ")
GUARD_LINES = ["bash scripts/test-deploy-workflow.sh", "bash scripts/test-sparse-checkout.sh"]
GATE_LINES = [
    "needs = json.load(sys.stdin)",
    'print(" ".join(k for k, v in needs.items() if v["result"] != "success"))',
    'if [ -n "$bad" ]; then',
    "exit 1",
]


def pin_text(lines):
    out = [l.rstrip() for l in lines]
    while out and (not out[-1].strip() or re.match(r"\s*#", out[-1])):
        out.pop()
    return "\n".join(out) + "\n"


def load(path):
    text = open(path).read().split("\n")
    top = [m.group(1) for m in (re.match(r"^([A-Za-z_][A-Za-z0-9_-]*):", l) for l in text) if m]
    jobs, cur = {}, None
    in_jobs = False
    for l in text:
        if re.match(r"^[A-Za-z_]", l):
            in_jobs = l.startswith("jobs:")
            cur = None
            continue
        m = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", l) if in_jobs else None
        if m:
            cur = m.group(1)
            jobs[cur] = []
        elif cur is not None:
            jobs[cur].append(l)
    return top, jobs


def split_steps(lines):
    head, steps, cur = [], [], None
    for l in lines:
        if STEP_NAME_RE.match(l):
            cur = [l]
            steps.append(cur)
        elif cur is not None:
            cur.append(l)
        else:
            head.append(l)
    return head, steps


def guard_step(steps):
    found = [st for st in steps if any("test-deploy-workflow.sh" in l for l in st)]
    return found


def run_lines(step):
    out, on = [], False
    for l in step:
        m = re.match(r"\s+(?:- )?run:\s*(.*)$", l)
        if m:
            on = True
            if m.group(1).strip() not in ("|", ""):
                out.append(m.group(1).strip())
            continue
        if on:
            if re.match(r"\s{8}[A-Za-z_-]+:", l):
                break
            if l.strip():
                out.append(l.strip())
    return out


def pinned(path):
    top, jobs = load(path)
    bad = []
    if "build" not in jobs or "ci-green" not in jobs:
        return None, ["ci.yml has no build job or no ci-green job"]
    head, steps = split_steps(jobs["build"])
    found = guard_step(steps)
    if len(found) != 1:
        return None, ["ci.yml: want exactly one build step running scripts/test-deploy-workflow.sh, found %d" % len(found)]
    st = found[0]
    gh, _ = split_steps(jobs["ci-green"])
    return [("build job header", pin_text(["  build:"] + head)), ("guard step", pin_text(st)), ("CI green job", pin_text(["  ci-green:"] + jobs["ci-green"]))], bad


def check(path):
    top, jobs = load(path)
    bad = []
    if set(top) - {"name", "on", "permissions", "concurrency", "jobs"}:
        bad.append("ci.yml: top-level keys %s (env or defaults would reach every job)" % sorted(set(top) - {"name", "on", "permissions", "concurrency", "jobs"}))
    if "build" not in jobs or "ci-green" not in jobs:
        return ["ci.yml has no build job or no ci-green job"]
    head, steps = split_steps(jobs["build"])
    found = guard_step(steps)
    if len(found) != 1:
        return ["ci.yml: want exactly one build step running scripts/test-deploy-workflow.sh, found %d" % len(found)]
    st = found[0]
    keys = [m.group(1) for m in (re.match(r"^ {6}(?:- | {2})([A-Za-z_-]+):", l) for l in st) if m]
    if sorted(keys) != ["name", "run"]:
        bad.append("ci.yml: the guard step may hold only name and run (found %s): no if, continue-on-error, env or shell" % keys)
    if run_lines(st) != GUARD_LINES:
        bad.append("ci.yml: the guard step must run exactly %s (found %s)" % (GUARD_LINES, run_lines(st)))
    hkeys = [m.group(1) for m in (re.match(r"^    ([A-Za-z_-]+):", l) for l in head) if m]
    extra = [k for k in hkeys if k not in ("runs-on", "timeout-minutes", "permissions", "steps")]
    if extra:
        bad.append("ci.yml: the build job holds %s (no if, continue-on-error, strategy, env, defaults or container)" % extra)
    if any("continue-on-error" in l for l in jobs["build"]):
        bad.append("ci.yml: continue-on-error in the build job")
    gh, gsteps = split_steps(jobs["ci-green"])
    gkeys = [m.group(1) for m in (re.match(r"^    ([A-Za-z_-]+):", l) for l in gh) if m]
    if gkeys.count("if") != 1 or not any(l.rstrip() == "    if: always()" for l in gh):
        bad.append("ci.yml: the CI green job must have exactly 'if: always()'")
    needs = [m.group(1) for m in (re.match(r"^    needs:\s*\[(.*)\]\s*$", l) for l in gh) if m]
    if not needs or "build" not in [x.strip() for x in needs[0].split(",")]:
        bad.append("ci.yml: the CI green job does not need 'build'")
    gtext = [l.strip() for l in jobs["ci-green"]]
    for want in GATE_LINES:
        if want not in gtext:
            bad.append("ci.yml: the CI green job no longer holds the line: %s" % want)
    if any("continue-on-error" in l for l in jobs["ci-green"]) or sum(1 for l in jobs["ci-green"] if re.match(r"^\s+if:", l)) != 1:
        bad.append("ci.yml: the CI green job may not ignore errors or skip a step")
    return bad


mode, path = sys.argv[1], sys.argv[2]
if mode == "print":
    items, bad = pinned(path)
    if items is None:
        print("\n".join(bad)); sys.exit(1)
    for label, t in items:
        print("%s  %s" % (hashlib.sha256(t.encode()).hexdigest(), label))
    sys.exit(0)
bad = check(path)
if mode == "all":
    items, b2 = pinned(path)
    want = []
    try:
        for l in open(sys.argv[3]).read().split("\n"):
            if not l.strip() or l.startswith("#"):
                continue
            m = re.fullmatch(r"([0-9a-f]{64})  (.+)", l)
            if not m:
                bad.append("ci-gate: unreadable line: %s" % l[:60])
            else:
                want.append((m.group(2), m.group(1)))
    except OSError as e:
        bad.append("ci-gate: cannot read the reviewed digest file: %s" % e)
    if items is not None:
        have = [(lb, hashlib.sha256(t.encode()).hexdigest()) for lb, t in items]
        for what, lst in (("the reviewed digest file", want), ("ci.yml", have)):
            names = [x[0] for x in lst]
            for nm in sorted(set(n for n in names if names.count(n) > 1)):
                bad.append("ci-gate: id '%s' appears more than once in %s" % (nm, what))
        for i in range(max(len(have), len(want))):
            h = have[i] if i < len(have) else None
            w = want[i] if i < len(want) else None
            if h is None:
                bad.append("ci-gate: reviewed part '%s' is missing from ci.yml" % w[0])
            elif w is None:
                bad.append("ci-gate: part '%s' (%s) is not in the reviewed list" % (h[0], h[1]))
            elif h[0] != w[0]:
                bad.append("ci-gate: position %d holds '%s' but the reviewed list has '%s'" % (i, h[0], w[0]))
            elif h[1] != w[1]:
                bad.append("ci-gate: part '%s' changed: reviewed digest %s, found %s" % (h[0], w[1], h[1]))
    else:
        bad.extend(b2)
if bad:
    print("\n".join(bad)); sys.exit(1)
print("ok: ci.yml runs the deploy guard in a step and job that cannot be skipped, CI green needs it, and the pinned parts match")
PY
CIWF="${CI_WORKFLOW:-$ROOT/.github/workflows/ci.yml}"
if [ "${1:-}" = "--print-ci-digests" ]; then
    python3 -I "$W/ciguard.py" print "$CIWF"
    exit $?
fi
if [ "${1:-}" = "--print-commands" ]; then
    python3 -I "$W/guard.py" "$WF" commands
    exit $?
fi
if [ "${1:-}" = "--print-digests" ]; then
    python3 -I "$W/guard.py" "$WF" print
    exit $?
fi
if gall "$WF"; then echo "PASS: $(cat "$W/out")"; else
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
    # any added step also changes the reviewed digests
    if gd "$W/mut.yml"; then
        echo "FAIL: the digest check did not notice the planted step ($2): ${3//\\n/ | }"
        fail=1
    fi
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
        '      - name: x\n        env:\n          WRANGLER_CONFIG: /x\n        run: echo hi' \
        '      - name: x\n        run: |\n          echo "#"; . deploy/evil' \
        '      - name: x\n        run: |\n          echo "#"; . evil' \
        "      - name: x\n        run: |\n          echo '#'; . evil" \
        '      - name: x\n        run: |\n          echo "a#b"; . evil' \
        '      - name: x\n        run: |\n          echo "a\n#"; . evil' \
        '      - name: x\n        run: |\n          echo "#" && source evil' \
        '      - name: x\n        run: |\n          echo "#"; bash evil' \
        '      - name: x\n        run: |\n          echo "#"; echo x >> "$GITHUB_ENV"' \
        '      - name: x\n        run: curl -fsSL https://x.example/i' \
        '      - name: x\n        run: |\n          echo "#"; tar xf x' \
        '      - name: x\n        run: |\n          echo "#"; xargs -d x rm' \
        '      - name: x\n        run: |\n          echo "#"; find . -exec rm {} +' \
        '      - name: x\n        run: |\n          echo "#"; gh api -X POST repos/x/y' \
        '      - name: x\n        uses: someorg/some-action@0123456789abcdef0123456789abcdef01234567' \
        '      - name: x\n        uses: actions/checkout@0123456789abcdef0123456789abcdef01234567' \
        '      - name: x\n        uses: actions/checkout@v4' \
        '      - name: x\n        uses: ChiefGyk3D/git-your-ship-together/.github/workflows/x.yml@0123456789abcdef0123456789abcdef01234567'; do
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
PUBLISH='      - name: Publish with Wrangler'
GATE="        if: steps.fresh.outputs.skip != 'true'"
DEPLOYCALL='wr pages deploy "$SITE_DIR" --project-name "$CLOUDFLARE_PAGES_PROJECT" --branch "$BRANCH" --commit-hash "$COMMIT_SHA" --commit-message "Deploy ${COMMIT_SHA}"'
GOOD="      - name: x\n${GATE}\n${SETUP}$(fn "$ENVI")\n          ${DEPLOYCALL}"
if plant "$PUBLISH" before "$GOOD" && g "$W/mut.yml"; then echo "PASS: a scrubbed Wrangler step is accepted"; else
    echo "FAIL: scrubbed Wrangler step rejected: $(cat "$W/out")"
    fail=1
fi
if plant "$BEFORE" before '      - name: x\n        run: |\n          set -euo pipefail\n          echo "$(printf x | sha256sum)" | LC_ALL=C sort -u' && g "$W/mut.yml"; then echo "PASS: a step of plain system tools is accepted"; else
    echo "FAIL: plain system-tool step rejected: $(cat "$W/out")"
    fail=1
fi
# A comment, or a # inside quotes or in the middle of a word, is read as the shell reads it.
if plant "$BEFORE" before '      - name: x\n        run: |\n          set -euo pipefail\n          # . evil and bash evil, in a comment\n          echo "a # b" # trailing . evil\n          echo a#b "${#BASH}" | LC_ALL=C sort -u' && g "$W/mut.yml"; then echo "PASS: comments and quoted # are read as the shell reads them"; else
    echo "FAIL: comment handling rejected a plain step: $(cat "$W/out")"
    fail=1
fi
# Every action the job uses is a remote action pinned to a full commit.
if python3 -I - "$WF" <<'PY'
import re, sys
text = open(sys.argv[1]).read().split("\n")
s = next(i for i, l in enumerate(text) if re.fullmatch(r"  deploy:\s*", l))
e = next(i for i in range(s + 1, len(text)) if re.fullmatch(r"  [A-Za-z0-9_-]+:\s*", text[i]))
refs = [re.match(r"\s*(?:- )?uses:\s*(\S+)", l).group(1) for l in text[s:e] if re.match(r"\s*(?:- )?uses:", l)]
sys.exit(0 if len(refs) >= 5 and all(re.search(r"@[0-9a-f]{40}$", r) for r in refs) else 1)
PY
then echo "PASS: the deploy job uses at least 5 remote actions, each pinned to a full commit"; else
    echo "FAIL: a deploy job action is not pinned to a full commit"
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
        local list="$2" d="$W/rc/$1" f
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

# Order: nothing may write to Cloudflare before the freshness step, and every
# Cloudflare-writing step runs only when that step said skip=false.
FRESH='      - name: Skip when the branch moved or CI changed'
PUBLISH='      - name: Publish with Wrangler'
GATE="        if: steps.fresh.outputs.skip != 'true'"
negm() { # negm <marker> <before|after> <step text> <text the guard must name>
    if plant "$1" "$2" "$3" && g "$W/mut.yml"; then
        echo "FAIL: planted step not detected ($2): ${3//\\n/ | }"
        fail=1
    elif grep -qF -- "$4" "$W/out"; then echo "PASS: planted step detected for the right reason ($4)"; else
        echo "FAIL: planted step failed, but not for '$4': $(cat "$W/out")"
        fail=1
    fi
    if gd "$W/mut.yml"; then
        echo "FAIL: the digest check did not notice the planted step ($2): ${3//\\n/ | }"
        fail=1
    fi
}
WRITE="      - name: x\n${SETUP}$(fn "$ENVI")\n          wr pages project create p --production-branch main"
negm "$FRESH" before "$WRITE" "precedes the freshness step"
negm "$AFTER" after "$WRITE" "precedes the freshness step"
negm "$FRESH" before "      - name: x\n${SETUP}$(fn "$ENVI")\n          ${DEPLOYCALL}" "precedes the freshness step"
negm "$PUBLISH" before "      - name: x\n${SETUP}$(fn "$ENVI")\n          ${DEPLOYCALL}" "without the freshness gate"
# a gated write after the freshness step is accepted
if plant "$PUBLISH" before "      - name: x\n${GATE}\n${SETUP}$(fn "$ENVI")\n          ${DEPLOYCALL}" && g "$W/mut.yml"; then echo "PASS: a gated Cloudflare write after the freshness step is accepted"; else
    echo "FAIL: a gated write after the freshness step was rejected: $(cat "$W/out")"
    fail=1
fi
# a step that only lists projects is not a write
if plant "$FRESH" before "      - name: x\n${SETUP}$(fn "$ENVI")\n          wr pages project list --json" && g "$W/mut.yml"; then echo "PASS: a read-only project listing before the freshness step is accepted"; else
    echo "FAIL: a read-only listing before the freshness step was rejected: $(cat "$W/out")"
    fail=1
fi
# mutations of the real file
mutate_wf() { # mutate_wf <label> <expected text> <old text> <new text>: replace the first old text in a copy (\n in the texts is a newline)
    python3 -I - "$WF" "$W/mut.yml" "$3" "$4" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
s = open(src).read()
assert old in s, "mutation target not found"
open(dst, "w").write(s.replace(old, new, 1))
PY
    if g "$W/mut.yml"; then
        echo "FAIL: $1 not detected"
        fail=1
    elif grep -qF -- "$2" "$W/out"; then echo "PASS: $1 detected ($2)"; else
        echo "FAIL: $1 failed, but not for '$2': $(cat "$W/out")"
        fail=1
    fi
}
mutate_wf "project step without the freshness gate" "without the freshness gate" \
    "      - name: Ensure the Pages project exists\n${GATE}\n" "      - name: Ensure the Pages project exists\n"
mutate_wf "publish step without the freshness gate" "without the freshness gate" \
    "        id: publish\n${GATE}\n" "        id: publish\n"
mutate_wf "freshness step renamed away" "want exactly one freshness step" \
    "        id: fresh\n" "        id: other\n"
mutate_wf "freshness step holding a Cloudflare value" "freshness step" \
    "          CI_RUN_ID: \${{ needs.gate.outputs.ci-run-id }}\n          DEFAULT_BRANCH" "          CLOUDFLARE_ACCOUNT_ID: \${{ env.CLOUDFLARE_ACCOUNT_ID }}\n          CI_RUN_ID: \${{ needs.gate.outputs.ci-run-id }}\n          DEFAULT_BRANCH"
# Review hardening: a redirection target, and the wr() definition, must be the reviewed text.
# Each shape is planted after the freshness step with its gate, so the order rules are met
# and only the new rule can fail; each must fail the text scan (named) AND the digest check.
EVILWR='          wr() { (cd "$work" && '"$ENVI"' "$PINNED_WRANGLER" "$@"; cd deploy; env -i "$cmd" tool); }'
GATED="      - name: x\n${GATE}\n"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          x=GITHUB_\n          x+=ENV\n          printf 'a=b' >> \"\${!x}\"" "indirect expansion"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          x=GITHUB_\n          x+=ENV\n          printf 'a=b' >> \"\${!x}\"" "not to a reviewed literal target"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          t=\"\$HOME/f\"\n          echo a >> \"\$t\"" "not to a reviewed literal target"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          echo a > /dev/tty" "not to a reviewed literal target"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          cat < \"\$HOME/f\"" "not to a reviewed literal target"
negm "$PUBLISH" before "${GATED}${SETUP}          cmd=sh\n${EVILWR}\n          wr pages deploy \"\$SITE_DIR\"" "not the reviewed text"
negm "$PUBLISH" before "${GATED}${SETUP}          cmd=sh\n${EVILWR}\n          wr pages deploy \"\$SITE_DIR\"" "env is used outside the reviewed wr() definition"
negm "$PUBLISH" before "${GATED}${SETUP}          wr() {\n            (cd \"\$work\" && ${ENVI} \"\$PINNED_WRANGLER\" \"\$@\")\n          }\n          wr pages deploy \"\$SITE_DIR\"" "not the reviewed text"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          cmd=sh\n          env -i \"\$cmd\" tool" "env is used outside the reviewed wr() definition"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          printf -v \"\$HOME\" x" "printf -v"
negm "$PUBLISH" before "${GATED}        run: |\n          set -euo pipefail\n          sed -i s/a/b/ \"\$HOME/f\"" "sed edits a file in place"
# the exact definition is accepted by the scan, and the digest check alone rejects the extra step
if plant "$PUBLISH" before "$GOOD" && g "$W/mut.yml" && ! gd "$W/mut.yml"; then echo "PASS: a benign extra step passes the scan but the digest check rejects it ($(head -n1 "$W/dout" | cut -c1-110))"; else
    echo "FAIL: benign extra step: scan or digest result unexpected"
    fail=1
fi
# Digest check on the real workflow: each kind of change is named, with both digests.
digest_mut() { # digest_mut <label> <expected text> <old> <new>: change the workflow, expect the digest check to fail
    python3 -I - "$WF" "$W/mut.yml" "$3" "$4" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
s = open(src).read()
assert old in s, "mutation target not found"
open(dst, "w").write(s.replace(old, new, 1))
PY
    if gd "$W/mut.yml"; then
        echo "FAIL: digest check: $1 not detected"
        fail=1
    elif grep -qF -- "$2" "$W/dout"; then echo "PASS: digest check: $1 detected ($(grep -m1 -F -- "$2" "$W/dout" | cut -c1-150))"; else
        echo "FAIL: digest check: $1 failed, but not as '$2': $(cat "$W/dout")"
        fail=1
    fi
}
digest_mut "a changed step" "step 'Install Wrangler (lockfile, no install scripts)' changed: reviewed digest" "npm ci --ignore-scripts --no-audit --no-fund\n" "npm ci --ignore-scripts --no-audit --no-fund \n          true\n"
digest_mut "a changed step (one character in a comment-free line)" "changed: reviewed digest" "echo \"Doppler variables are set.\"" "echo \"Doppler variables are set\""
digest_mut "a changed job header" "step 'job header' changed" "      id-token: write # Doppler OIDC; the only job that holds it" "      id-token: write # Doppler OIDC; the only job that holds it, edited"
digest_mut "a changed env on the publish step" "step 'Publish with Wrangler' changed" "          COMMIT_SHA: \${{ github.sha }}" "          COMMIT_SHA: \${{ github.sha }}\n          EXTRA: x"
digest_mut "a step removed" "(added, removed or reordered)" "      - name: Require the Doppler variables\n" "      - name: Require the Doppler variables (renamed)\n"
python3 -I - "$WF" "$W/mut.yml" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = s.index("      - name: Require the Doppler variables")
b = s.index("      # names is an export allow-list")
s = s[:a] + s[b:]
open(sys.argv[2], "w").write(s)
PY
if gd "$W/mut.yml"; then
    echo "FAIL: digest check: a removed step not detected"
    fail=1
else echo "PASS: digest check: a removed step detected ($(head -n1 "$W/dout" | cut -c1-150))"; fi
python3 -I - "$WF" "$W/mut.yml" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = s.index("      - name: Download the verified build\n        uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2\n        with:\n          name: site-verified\n          path: site\n\n      # Fixed inline shell")
b = s.index("      # Fixed inline shell, no repository file. The file list")
c = s.index("      # All three come from repository variables")
blk1, blk2 = s[a:b], s[b:c]
open(sys.argv[2], "w").write(s[:a] + blk2 + blk1 + s[c:])
PY
if gd "$W/mut.yml"; then
    echo "FAIL: digest check: two steps swapped not detected"
    fail=1
else echo "PASS: digest check: two steps swapped detected ($(head -n1 "$W/dout" | cut -c1-150))"; fi
if STEPS="$W/no-such-file" gd "$WF"; then
    echo "FAIL: digest check: a missing digest file not detected"
    fail=1
else echo "PASS: digest check: a missing digest file detected"; fi
# the real workflow matches its reviewed digests, and an untouched copy of the file passes too
if gd "$WF"; then echo "PASS: digest check: $(cat "$W/dout")"; else
    echo "FAIL: digest check on the real workflow: $(cat "$W/dout")"
    fail=1
fi
# Review hardening: nothing outside the reviewed text of the deploy job may reach its
# credentialed steps (workflow-level env or defaults, job-level env or defaults, a job
# that calls a reusable workflow, another job the deploy job needs). Each case must fail
# the structure scan (named) AND the digest check.
both_mut() { # both_mut <label> <expected text> <old> <new>: change the workflow; the scan names <expected>, the digest check fails
    python3 -I - "$WF" "$W/mut.yml" "$3" "$4" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
s = open(src).read()
assert old in s, "mutation target not found: " + old[:40]
open(dst, "w").write(s.replace(old, new, 1))
PY
    if g "$W/mut.yml"; then
        echo "FAIL: scan: $1 not detected"
        fail=1
    elif grep -qF -- "$2" "$W/out"; then echo "PASS: scan: $1 detected ($2)"; else
        echo "FAIL: scan: $1 failed, but not for '$2': $(cat "$W/out")"
        fail=1
    fi
    if gd "$W/mut.yml"; then
        echo "FAIL: digest check: $1 not detected"
        fail=1
    else echo "PASS: digest check: $1 detected"; fi
}
both_mut "a workflow-level env" "top-level key 'env'" "concurrency:\n  group: deploy" "env:\n  X_VAR: y\n\nconcurrency:\n  group: deploy"
both_mut "a workflow-level env that loads a file" "key BASH_ENV is not allowed" "concurrency:\n  group: deploy" "env:\n  BASH_ENV: deploy/x\n\nconcurrency:\n  group: deploy"
both_mut "a workflow-level env holding NODE_OPTIONS" "key NODE_OPTIONS is not allowed" "concurrency:\n  group: deploy" "env:\n  NODE_OPTIONS: --require x\n\nconcurrency:\n  group: deploy"
both_mut "workflow-level defaults" "top-level key 'defaults'" "concurrency:\n  group: deploy" "defaults:\n  run:\n    shell: bash\n\nconcurrency:\n  group: deploy"
both_mut "an extra job-level env key on the deploy job" "the deploy job env holds" "      SITE_DIR: \${{ github.workspace }}/site\n" "      SITE_DIR: \${{ github.workspace }}/site\n      EXTRA_VAR: x\n"
both_mut "a job-level env key that loads code on the deploy job" "key NODE_OPTIONS is not allowed" "      SITE_DIR: \${{ github.workspace }}/site\n" "      SITE_DIR: \${{ github.workspace }}/site\n      NODE_OPTIONS: --require x\n"
both_mut "a path variable on the deploy job" "key PATH is not allowed" "      SITE_DIR: \${{ github.workspace }}/site\n" "      SITE_DIR: \${{ github.workspace }}/site\n      PATH: /x\n"
both_mut "defaults on the deploy job" "the deploy job has a defaults: key" "    timeout-minutes: 15\n" "    timeout-minutes: 15\n    defaults:\n      run:\n        shell: bash\n"
both_mut "a job-level call of a reusable workflow" "calls a reusable workflow" "  verify:\n    name: Verify the CI build\n" "  verify:\n    name: Verify the CI build\n    uses: ./.github/workflows/x.yml\n"
both_mut "a deploy job that needs another job" "needs: [gate, verify]" "    needs: [gate, verify]\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15" "    needs: [gate, verify, smoke]\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15"
python3 -I - "$WF" "$W/mut.yml" <<'PY'
import sys
s = open(sys.argv[1]).read()
s = s.replace("  deploy:\n", "  extra:\n    runs-on: ubuntu-24.04\n    steps:\n      - run: echo hi\n\n  deploy:\n", 1)
s = s.replace("    needs: [gate, verify]\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15", "    needs: [gate, verify, extra]\n    runs-on: ubuntu-24.04\n    timeout-minutes: 15", 1)
open(sys.argv[2], "w").write(s)
PY
if g "$W/mut.yml"; then
    echo "FAIL: scan: a second job that deploy needs not detected"
    fail=1
elif grep -qF -- "jobs are" "$W/out"; then echo "PASS: scan: a second job that deploy needs detected (jobs are ...)"; else
    echo "FAIL: scan: a second job that deploy needs failed, but not as expected: $(cat "$W/out")"
    fail=1
fi
if gd "$W/mut.yml"; then
    echo "FAIL: digest check: a second job that deploy needs not detected"
    fail=1
else echo "PASS: digest check: a second job that deploy needs detected"; fi
# one changed byte in a comment: the scan has nothing to say, the whole-file digest catches it
python3 -I - "$WF" "$W/mut.yml" <<'PY'
import sys
s = open(sys.argv[1]).read()
assert "# Setup and the credential path" in s
open(sys.argv[2], "w").write(s.replace("# Setup and the credential path", "# Setup and the credential Path", 1))
PY
if gd "$W/mut.yml"; then
    echo "FAIL: digest check: a changed byte in a comment not detected"
    fail=1
elif grep -q "step 'whole file' changed: reviewed digest" "$W/dout"; then echo "PASS: digest check: a changed byte in a comment detected by the whole-file digest"; else
    echo "FAIL: digest check: comment change detected, but not by the whole-file line: $(cat "$W/dout")"
    fail=1
fi
# the digest file itself: a duplicate or a missing step id fails
python3 -I - "$STEPS" "$W/steps_dup" "$W/steps_missing" "$W/steps_dupid" <<'PY'
import sys
lines = open(sys.argv[1]).read().split("\n")
body = [i for i, l in enumerate(lines) if l and not l.startswith("#")]
dup = lines[:body[3] + 1] + [lines[body[3]]] + lines[body[3] + 1:]
open(sys.argv[2], "w").write("\n".join(dup))
open(sys.argv[3], "w").write("\n".join(l for i, l in enumerate(lines) if i != body[3]))
a = lines[body[3]].split("  ", 1)[1]
dupid = list(lines)
dupid[body[4]] = "0" * 64 + "  " + a
open(sys.argv[4], "w").write("\n".join(dupid))
PY
for variant in dup missing dupid; do
    if STEPS="$W/steps_$variant" gd "$WF"; then
        echo "FAIL: digest file with $variant line not detected"
        fail=1
    else echo "PASS: digest file with a $variant step line detected ($(head -n1 "$W/dout" | cut -c1-120))"; fi
done
grep -q "appears more than once" "$W/dout" && echo "PASS: a repeated step id is named" || {
    echo "FAIL: repeated step id not named: $(cat "$W/dout")"
    fail=1
}
# The scan reads a parameter expansion as a whole: no command substitution, backtick, quote or
# nested brace inside it (a second command could hide in a default value).
negm "$FRESH" before "      - name: x\n        run: |\n          set -euo pipefail\n          echo \"\${x:-\$(. evil)}\"" "inside a parameter expansion"
negm "$FRESH" before "      - name: x\n        run: |\n          set -euo pipefail\n          echo \${x:-\$(tool a)}" "inside a parameter expansion"
negm "$FRESH" before "      - name: x\n        run: |\n          set -euo pipefail\n          echo \"\${x:-\`tool\`}\"" "inside a parameter expansion"
negm "$FRESH" before "      - name: x\n        run: |\n          set -euo pipefail\n          echo \"\${x:-\"a\"}\"" "inside a parameter expansion"
negm "$FRESH" before "      - name: x\n        run: |\n          set -euo pipefail\n          echo \"\${x:-\${y:-\$(tool)}}\"" "inside a parameter expansion"
if plant "$BEFORE" before '      - name: x\n        run: |\n          set -euo pipefail\n          echo "${x:-}" "${#x}" "${x:0:3}" "${x:-plain}"' && g "$W/mut.yml"; then echo "PASS: plain parameter expansions are accepted"; else
    echo "FAIL: plain parameter expansions rejected: $(cat "$W/out")"
    fail=1
fi
# Review hardening: every command word must be on the reviewed list AND, for a word that can
# take a script, a sub-command or an option that executes or writes, be written exactly as in
# the reviewed workflow. Each planted line is placed before and after the Doppler fetch and must
# fail the text scan alone (named) and the digest check.
FORMSTEP() { printf '%s' "      - name: x\n        run: |\n          set -euo pipefail\n          $1"; }
for where in before after; do
    marker="$BEFORE"
    [ "$where" = after ] && marker="$AFTER"
    # allowed words, written in a form that is not the reviewed one
    for line in \
        "echo x | sed 's/x/id/e'" \
        "echo x | sed '1e id'" \
        "echo x | sed -e 's/x/y/' -e '1e id'" \
        "sed -f prog.sed" \
        "sed -i s/a/b/ f" \
        "sed -n 'w out'" \
        "sed -s -n '\$p'" \
        "find . -exec id {} +" \
        "find . -mindepth 1 -delete" \
        "find . -mindepth 1 -printf '%P'" \
        "xargs sh -c id" \
        "xargs -d x id" \
        "jq -f prog.jq" \
        "jq --from-file prog.jq" \
        "jq -n 'include \"x\"; 1'" \
        "jq -n 'import \"x\" as x; 1'" \
        "jq -n 'input_filename'" \
        "jq -r .a" \
        "sort -o out" \
        "sort -T dir" \
        "sort -u -o out" \
        "tr a b" \
        "cut -d: -f1" \
        "wc -c" \
        "set -x" \
        "set +e" \
        "cd /" \
        "cd deploy" \
        "mktemp -p dir" \
        "gh api -X POST repos/o/r/x" \
        "gh api repos/o/r/other" \
        "read -r \"\$x\"" \
        "npm ci"; do
        negm "$marker" "$where" "$(FORMSTEP "$line")" "is not a reviewed form"
    done
    # words that are not on the list at all
    for line in \
        "awk 'BEGIN { system(\"id\") }'" \
        "perl -e 'system(1)'" \
        "python3 -c 'import os'" \
        "node -e 1" \
        "ruby -e 1" \
        "tar xf a.tar" \
        "curl -o out https://x.example/" \
        "wget https://x.example/" \
        "tee out" \
        "dd of=out" \
        "install a b" \
        "cp a b" \
        "mv a b" \
        "ln -s a b" \
        "chmod +x a" \
        "rm -rf dir" \
        "timeout 5 id" \
        "nice id" \
        "nohup id" \
        "stdbuf -o0 id" \
        "script -c id /dev/null" \
        "git config alias.x '!id'" \
        "grep -r x ." \
        "cat f" \
        "sh -c id" \
        "bash f" \
        "eval id" \
        "exec id" \
        "trap id EXIT" \
        "\$cmd arg" \
        "s'e'd x" \
        "\"sed\" x"; do
        negm "$marker" "$where" "$(FORMSTEP "$line")" "is not in the allowlist"
    done
done
# a reviewed form is accepted (every form is copied from the real workflow)
if plant "$BEFORE" before "$(FORMSTEP "echo a | sed '/^\$/d' | LC_ALL=C sort -u | wc -l")" && g "$W/mut.yml"; then echo "PASS: reviewed forms of sed, sort and wc are accepted"; else
    echo "FAIL: reviewed forms rejected: $(cat "$W/out")"
    fail=1
fi
# --print-commands lists every command of the deploy job with its exact text (to review a change)
if bash "$ROOT/scripts/test-deploy-workflow.sh" --print-commands | grep -qF "sed -n '\$p'"; then echo "PASS: --print-commands lists the reviewed command forms"; else
    echo "FAIL: --print-commands did not list the sed form"
    fail=1
fi
# A variable assignment or a redirection before a command word is part of that command: the
# recorded text starts at the first word, so a prefix on any allowed word fails unless that exact
# text is a reviewed form. A standalone assignment is allowed only for the reviewed names.
for where in before after; do
    marker="$BEFORE"
    [ "$where" = after ] && marker="$AFTER"
    for line in \
        "LOADVAR=./lib.so LC_ALL=C sort -u" \
        "LOADVAR=./lib.so sed -n '\$p'" \
        "PFX=1 jq -r .a" \
        "PFX=1 find . -mindepth 1 -printf '%y %P\\\\n'" \
        "PFX=1 LC_ALL=C sort" \
        "PFX=1 cut -d' ' -f1" \
        "PFX=1 gh api repos/o/r" \
        ">out sed -n '\$p'" \
        "2>/dev/null LC_ALL=C sort -u" \
        "PFX=1 IFS= read -r f"; do
        negm "$marker" "$where" "$(FORMSTEP "$line")" "is not a reviewed form"
    done
    for line in "PFX=1 echo x" "PFX=1 printf x" "PFX=1 exit 0" ">out echo x"; do
        negm "$marker" "$where" "$(FORMSTEP "$line")" "has an assignment or redirection before it"
    done
    negm "$marker" "$where" "$(FORMSTEP "zz=1")" "is not a reviewed variable"
    negm "$marker" "$where" "      - name: x\n${SETUP}$(fn "PFX=1 $ENVI")" "is not a reviewed form"
done
CISTEPS="${CI_GATE_FILE:-$ROOT/scripts/ci-gate.sha256}"
cic() { python3 -I "$W/ciguard.py" all "$1" "${2:-$CISTEPS}" >"$W/cout" 2>&1; } # scan and digests
cis() { python3 -I "$W/ciguard.py" scan "$1" >"$W/cout" 2>&1; }                 # scan only
if cic "$CIWF"; then echo "PASS: $(cat "$W/cout")"; else
    echo "FAIL: ci.yml: $(cat "$W/cout")"
    fail=1
fi
ci_mut() { # ci_mut <label> <expected text> <old> <new>: change ci.yml; the scan names <expected> and the digests fail too
    python3 -I - "$CIWF" "$W/ci_m.yml" "$3" "$4" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
s = open(src).read()
assert old in s, "mutation target not found: " + old[:40]
open(dst, "w").write(s.replace(old, new, 1))
PY
    if cis "$W/ci_m.yml"; then
        echo "FAIL: ci scan: $1 not detected"
        fail=1
    elif grep -qF -- "$2" "$W/cout"; then echo "PASS: ci scan: $1 detected ($2)"; else
        echo "FAIL: ci scan: $1 failed, but not for '$2': $(cat "$W/cout")"
        fail=1
    fi
    if python3 -I "$W/ciguard.py" all "$W/ci_m.yml" "$CISTEPS" >"$W/cout" 2>&1; then
        echo "FAIL: ci digest: $1 not detected"
        fail=1
    else echo "PASS: ci digest: $1 detected"; fi
}
G1="      - name: Test the deploy workflow guards"
ci_mut "a step-level if: false on the guard step" "may hold only name and run" "$G1\n        run: |" "$G1\n        if: false\n        run: |"
ci_mut "a step-level continue-on-error on the guard step" "may hold only name and run" "$G1\n        run: |" "$G1\n        continue-on-error: true\n        run: |"
ci_mut "an env on the guard step" "may hold only name and run" "$G1\n        run: |" "$G1\n        env:\n          X: y\n        run: |"
ci_mut "a shell on the guard step" "may hold only name and run" "$G1\n        run: |" "$G1\n        shell: bash {0}\n        run: |"
ci_mut "|| true on the guard call" "must run exactly" "          bash scripts/test-deploy-workflow.sh\n" "          bash scripts/test-deploy-workflow.sh || true\n"
ci_mut "a set +e before the guard call" "must run exactly" "          bash scripts/test-deploy-workflow.sh\n" "          set +e\n          bash scripts/test-deploy-workflow.sh\n"
ci_mut "the guard call commented out" "must run exactly" "          bash scripts/test-deploy-workflow.sh\n" "          # bash scripts/test-deploy-workflow.sh\n"
ci_mut "a job-level if on the build job" "the build job holds" "  build:\n    runs-on: ubuntu-24.04\n" "  build:\n    if: false\n    runs-on: ubuntu-24.04\n"
ci_mut "continue-on-error on the build job" "the build job holds" "  build:\n    runs-on: ubuntu-24.04\n" "  build:\n    continue-on-error: true\n    runs-on: ubuntu-24.04\n"
ci_mut "a matrix with fail-fast false on the build job" "the build job holds" "  build:\n    runs-on: ubuntu-24.04\n" "  build:\n    strategy:\n      fail-fast: false\n      matrix:\n        x: [1]\n    runs-on: ubuntu-24.04\n"
ci_mut "the CI green job not needing the build job" "does not need 'build'" "    needs: [shell, security, build]" "    needs: [shell, security]"
ci_mut "the CI green job no longer skipping on its own" "must have exactly 'if: always()'" "    if: always()\n    needs: [shell, security, build]" "    needs: [shell, security, build]"
ci_mut "the CI green job accepting a skipped job" "no longer holds the line" "if v[\"result\"] != \"success\"" "if v[\"result\"] == \"failure\""
ci_mut "a workflow-level env" "top-level keys" "permissions:\n  contents: read\n\nconcurrency:" "permissions:\n  contents: read\n\nenv:\n  X: y\n\nconcurrency:"
# changes the scan allows are still caught by the digests alone (the digest layer on its own)
ci_dig() { # ci_dig <label> <old> <new>
    python3 -I - "$CIWF" "$W/ci_d.yml" "$2" "$3" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
old, new = old.replace("\\n", "\n"), new.replace("\\n", "\n")
s = open(src).read()
assert old in s, "mutation target not found: " + old[:40]
open(dst, "w").write(s.replace(old, new, 1))
PY
    if ! cis "$W/ci_d.yml"; then
        echo "FAIL: ci digest case '$1' should pass the scan: $(cat "$W/cout")"
        fail=1
    elif python3 -I "$W/ciguard.py" all "$W/ci_d.yml" "$CISTEPS" >"$W/cout" 2>&1; then
        echo "FAIL: ci digest: $1 not detected"
        fail=1
    else echo "PASS: ci digest alone: $1 detected"; fi
}
ci_dig "a changed timeout on the build job" "    timeout-minutes: 10" "    timeout-minutes: 11"
ci_dig "a changed message in the CI green job" 'echo "not green: $bad"' 'echo "not green ($bad)"'
# the pinned digest file itself: a duplicate or missing id fails
python3 -I - "$CISTEPS" "$W/cig_dup" "$W/cig_missing" <<'PY'
import sys
lines = open(sys.argv[1]).read().split("\n")
body = [i for i, l in enumerate(lines) if l and not l.startswith("#")]
open(sys.argv[2], "w").write("\n".join(lines[:body[1] + 1] + [lines[body[1]]] + lines[body[1] + 1:]))
open(sys.argv[3], "w").write("\n".join(l for i, l in enumerate(lines) if i != body[1]))
PY
for v in dup missing; do
    if python3 -I "$W/ciguard.py" all "$CIWF" "$W/cig_$v" >"$W/cout" 2>&1; then
        echo "FAIL: ci-gate digest file with a $v line not detected"
        fail=1
    else echo "PASS: ci-gate digest file with a $v line detected ($(head -n1 "$W/cout" | cut -c1-100))"; fi
done
# what the gate would do with a skipped job: run its own evaluation over a sample needs object
cat >"$W/gateeval.py" <<'PY'
import json, re, subprocess, sys
text = open(sys.argv[1]).read()
m = re.search(r"python3 -c '\n(.*?)\n\s*'\)\"", text, re.S)
assert m, "gate program not found"
prog = "\n".join(l.strip() for l in m.group(1).split("\n"))
def run(res):
    r = subprocess.run([sys.executable, "-I", "-c", prog], input=json.dumps({k: {"result": v} for k, v in res.items()}), capture_output=True, text=True)
    return r.stdout.strip()
assert run({"a": "success", "build": "success"}) == ""
assert run({"a": "success", "build": "skipped"}) == "build"
assert run({"a": "success", "build": "cancelled"}) == "build"
assert run({"a": "success", "build": "failure"}) == "build"
PY
if python3 -I "$W/gateeval.py" "$CIWF" >"$W/cout" 2>&1; then echo "PASS: the CI green evaluation fails on a skipped, cancelled or failed job and passes only on success"; else
    echo "FAIL: the CI green evaluation does not fail on a skipped job: $(cat "$W/cout")"
    fail=1
fi
# the real step: freshness step comes before every write
if python3 -I - "$WF" <<'PY'
import sys
t = open(sys.argv[1]).read()
f, e, p = (t.find(k) for k in ("id: fresh", "wr pages project create", "wr pages deploy"))
sys.exit(0 if 0 < f < e and f < p else 1)
PY
then
    echo "PASS: in deploy.yml the freshness step comes before the project step and the publish step"
else
    echo "FAIL: in deploy.yml the freshness step does not come before the project and publish steps"
    fail=1
fi

# The freshness step, run for real against a fake gh (canned answers, every call
# recorded) and the real jq. It must publish only when the head of the branch is
# this commit AND the newest push run of ci.yml on it is the run the gate chose
# and is a success.
python3 -I - "$WF" "$W/fresh.sh" <<'PY'
import re, sys
lines = open(sys.argv[1]).read().split("\n")
i = next((k for k, l in enumerate(lines) if l.strip() == "- name: Skip when the branch moved or CI changed"), None)
if i is None:
    sys.exit("freshness step not found")
j = next(k for k in range(i, len(lines)) if re.match(r"        run: \|\s*$", lines[k]))
body = []
for l in lines[j + 1:]:
    if l.strip() and not l.startswith("          "):
        break
    body.append(l[10:])
open(sys.argv[2], "w").write("\n".join(body) + "\n")
PY
if [ ! -s "$W/fresh.sh" ]; then
    echo "FAIL: could not extract the freshness step"
    fail=1
else
    mkdir -p "$W/fb"
    cat >"$W/fb/gh" <<'GH'
#!/usr/bin/env bash
# fake gh: records the endpoint, answers from files named by the test
printf '%s\n' "$*" >>"$FAKE_LOG"
case "$*" in
    *"/commits/"*) cat "$FAKE_HEAD" ;;
    *"/actions/workflows/ci.yml/runs?"*)
        page="$(printf '%s' "$*" | sed -n 's/.*[&?]page=\([0-9][0-9]*\).*/\1/p')"
        page="${page:-1}"
        if [ -f "$FAKE_RUNS.fail$page" ]; then exit 1; fi
        if [ -f "$FAKE_RUNS.$page" ]; then cat "$FAKE_RUNS.$page"; elif [ "$page" = 1 ]; then cat "$FAKE_RUNS"; elif [ -f "$FAKE_RUNS.rest" ]; then cat "$FAKE_RUNS.rest"; else echo '{"workflow_runs": []}'; fi
        ;;
    *)
        echo "unexpected gh call: $*" >&2
        exit 9
        ;;
esac
GH
    chmod +x "$W/fb/gh"
    SHA=0123456789abcdef0123456789abcdef01234567
    OTHER=fedcba9876543210fedcba9876543210fedcba98
    # runs <total> <id|started|conclusion[|event[|branch[|sha]]]>... -> JSON on stdout; "-" in a field leaves it out
    runs() {
        python3 -I - "$SHA" "$@" <<'PY'
import json, sys
sha, total, specs = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
out = []
for sp in specs:
    f = sp.split("|") + [""] * 6
    r = {"id": int(f[0]), "event": f[3] or "push", "head_branch": f[4] or "main", "head_sha": f[5] or sha}
    if f[1] != "-": r["run_started_at"] = None if f[1] == "null" else f[1]
    if f[2] != "-": r["conclusion"] = f[2] if f[2] != "null" else None
    out.append(r)
print(json.dumps({"total_count": total, "workflow_runs": out}))
PY
    }
    fresh() { # fresh <name> <head> <gated-run-id> <runs-json-file>: sets F_RC, F_SKIP
        : >"$W/fb/log"
        : >"$W/fb/gho"
        printf '%s\n' "$2" >"$W/fb/head"
        F_RC=0
        (PATH="$W/fb:$PATH" FAKE_LOG="$W/fb/log" FAKE_HEAD="$W/fb/head" FAKE_RUNS="$4" GITHUB_OUTPUT="$W/fb/gho" GH_TOKEN=x \
            GITHUB_REPOSITORY=o/r GITHUB_SHA="$SHA" CI_RUN_ID="$3" DEFAULT_BRANCH=main bash "$W/fresh.sh") >"$W/fb/out" 2>&1 || F_RC=$?
        F_SKIP="$(sed -n 's/^skip=//p' "$W/fb/gho" | tr '\n' ' ')"
    }
    want() { # want <name> <rc> <skip-line> (skip-line "" = no skip output)
        if [ "$F_RC" = "$2" ] && [ "$F_SKIP" = "$3" ] && { [ "$2" = 0 ] || grep -q "^::error title=Deploy::" "$W/fb/out"; }; then echo "PASS: freshness: $1 (exit $F_RC, skip=${F_SKIP:-none})"; else
            echo "FAIL: freshness: $1: exit $F_RC (want $2), skip='${F_SKIP}' (want '$3'): $(tail -n2 "$W/fb/out")"
            fail=1
        fi
    }
    T1=2026-12-12T10:00:00Z
    T2=2026-12-12T11:00:00Z
    runs 1 "100|$T1|success" >"$W/fb/r"
    fresh same "$SHA" 100 "$W/fb/r"
    want "the one run is the gated run and a success" 0 "false "
    if grep -q "head_sha=$SHA" "$W/fb/log" && grep -q "event=push" "$W/fb/log" && grep -q "branch=main" "$W/fb/log" && grep -q "per_page=100" "$W/fb/log" && grep -q "workflows/ci.yml/runs" "$W/fb/log"; then
        echo "PASS: freshness: the run list is asked for ci.yml, this SHA, push, the branch, 100 per page"
    else
        echo "FAIL: freshness: wrong run list request: $(cat "$W/fb/log")"
        fail=1
    fi
    fresh moved "$OTHER" 100 "$W/fb/r"
    want "the branch moved" 0 "true "
    runs 2 "100|$T1|success" "200|$T2|null" >"$W/fb/r"
    fresh pending "$SHA" 100 "$W/fb/r"
    want "a newer pending push run on the same commit (fails the job)" 1 ""
    runs 2 "100|$T1|success" "200|$T2|failure" >"$W/fb/r"
    fresh failed "$SHA" 100 "$W/fb/r"
    want "a newer failed push run on the same commit (fails the job)" 1 ""
    runs 2 "100|$T1|success" "200|$T2|success" >"$W/fb/r"
    fresh newer "$SHA" 100 "$W/fb/r"
    want "a newer successful push run on the same commit (fails the job)" 1 ""
    runs 2 "300|$T1|success" "200|$T2|success" >"$W/fb/r"
    fresh bytime "$SHA" 300 "$W/fb/r"
    want "newest is chosen by start time, not by id (fails the job)" 1 ""
    runs 2 "100|$T1|success" "200|$T1|success" >"$W/fb/r"
    fresh tie "$SHA" 200 "$W/fb/r"
    want "equal start times: the higher id is the newest and the gated one" 0 "false "
    runs 1 "100|$T1|failure" >"$W/fb/r"
    fresh sameid_failed "$SHA" 100 "$W/fb/r"
    want "the gated run itself is now a failure (fails the job)" 1 ""
    runs 1 "100|$T1|null" >"$W/fb/r"
    fresh sameid_pending "$SHA" 100 "$W/fb/r"
    want "the gated run itself was re-run and is pending (fails the job)" 1 ""
    runs 3 "100|$T1|success" "200|$T2|failure|pull_request" "201|$T2|failure|push|feature" >"$W/fb/r"
    fresh other_events "$SHA" 100 "$W/fb/r"
    want "a newer pull_request run and a newer run on another branch do not count" 0 "false "
    runs 2 "100|$T1|success" "200|$T2|failure|push|main|$OTHER" >"$W/fb/r"
    fresh other_sha "$SHA" 100 "$W/fb/r"
    want "a newer run on another commit does not count" 0 "false "
    runs 0 >"$W/fb/r"
    fresh none "$SHA" 100 "$W/fb/r"
    want "no run listed (fails the job)" 1 ""
    runs 1 "100|-|success" >"$W/fb/r"
    fresh nostart "$SHA" 100 "$W/fb/r"
    want "a run without a start time still compares" 0 "false "
    runs 1 "100|$T1|-" >"$W/fb/r"
    fresh noconclusion "$SHA" 100 "$W/fb/r"
    want "a run without a conclusion field is not a success (fails the job)" 1 ""
    printf '{}\n' >"$W/fb/r"
    fresh empty "$SHA" 100 "$W/fb/r"
    want "an answer with no runs at all (fails the job)" 1 ""
    # a run with no start time yet sorts as the NEWEST, as in the gate script
    runs 2 "100|$T1|success" "200|null|null" >"$W/fb/r"
    fresh nullstart "$SHA" 100 "$W/fb/r"
    want "a queued run with a null start time is the newest and pending (fails the job)" 1 ""
    runs 2 "100|$T1|success" "200|null|success" >"$W/fb/r"
    fresh nullstart_ok "$SHA" 200 "$W/fb/r"
    want "a run with a null start time that is the gated, passed run" 0 "false "
    # pagination: 101 runs on one commit across two pages; the newest, on page 2, is the gated one
    python3 -I - "$SHA" "$W/fb/r" <<'PY'
import json, sys
sha, base = sys.argv[1:3]
def run(i, t): return {"id": i, "event": "push", "head_branch": "main", "head_sha": sha, "run_started_at": t, "conclusion": "success"}
json.dump({"total_count": 101, "workflow_runs": [run(i, "2026-12-12T10:00:00Z") for i in range(1, 101)]}, open(base + ".1", "w"))
json.dump({"total_count": 101, "workflow_runs": [run(101, "2026-12-12T11:00:00Z")]}, open(base + ".2", "w"))
json.dump({"total_count": 101, "workflow_runs": []}, open(base, "w"))
PY
    fresh pages "$SHA" 101 "$W/fb/r"
    want "101 runs on the commit over two pages, the newest is the gated run" 0 "false "
    grep -q 'page=2' "$W/fb/log" && echo "PASS: freshness: the second page was requested" || {
        echo "FAIL: freshness: page 2 was never requested: $(cat "$W/fb/log")"
        fail=1
    }
    fresh pages_old "$SHA" 100 "$W/fb/r"
    want "101 runs over two pages, the gated run is not the newest (fails the job)" 1 ""
    rm -f "$W/fb/r.1" "$W/fb/r.2"
    # Every page must be a well-formed answer: .workflow_runs an array and .total_count a number,
    # and the runs read must add up to total_count. Anything else fails with an error.
    pg() { # pg <total> <count-per-page>...: pages .1, .2, ... with sequential ids, the last the newest
        python3 -I - "$SHA" "$W/fb/r" "$@" <<'PY'
import json, sys
sha, base, total = sys.argv[1], sys.argv[2], sys.argv[3]
counts = [int(c) for c in sys.argv[4:]]
try:
    tot = int(total)
except ValueError:
    tot = total
n = 0
for page, c in enumerate(counts, 1):
    runs = []
    for _ in range(c):
        n += 1
        runs.append({"id": n, "event": "push", "head_branch": "main", "head_sha": sha, "run_started_at": "2026-12-12T%02d:%02d:00Z" % (n // 60 % 24, n % 60), "conclusion": "success"})
    json.dump({"total_count": tot, "workflow_runs": runs}, open("%s.%d" % (base, page), "w"))
json.dump({"total_count": tot, "workflow_runs": []}, open(base, "w"))
PY
    }
    clear_pages() { rm -f "$W"/fb/r.[0-9]* "$W"/fb/r.rest "$W"/fb/r.fail*; }
    clear_pages
    # exactly 1000 runs over ten full pages is accepted (the newest id, 1000, is the gated run)
    pg 1000 100 100 100 100 100 100 100 100 100 100
    fresh exact1000 "$SHA" 1000 "$W/fb/r"
    want "exactly 1000 runs over 10 pages, the gated run is the newest" 0 "false "
    if [ "$(grep -c 'page=' "$W/fb/log")" = 10 ]; then echo "PASS: freshness: 10 run-list requests for 1000 runs"; else
        echo "FAIL: freshness: wrong number of run-list requests: $(grep -c 'page=' "$W/fb/log")"
        fail=1
    fi
    # more than 1000 runs fails with a clear error, without reading page 11
    clear_pages
    pg 1001 100 100 100 100 100 100 100 100 100 100
    fresh over1000 "$SHA" 1000 "$W/fb/r"
    want "1001 runs on the commit (fails the job)" 1 ""
    grep -q 'more than 1000' "$W/fb/out" && echo "PASS: freshness: the 1001-run error names the bound" || {
        echo "FAIL: freshness: bound error unclear: $(cat "$W/fb/out")"
        fail=1
    }
    if grep -q 'page=11' "$W/fb/log"; then
        echo "FAIL: freshness: page 11 was requested"
        fail=1
    else echo "PASS: freshness: page 11 is never requested"; fi
    # page 1 full, total 101, page 2 an empty object: the step must not pass
    clear_pages
    pg 101 100
    printf '{}\n' >"$W/fb/r.2"
    fresh page2_empty_object "$SHA" 100 "$W/fb/r"
    want "page 2 is an empty object (fails the job)" 1 ""
    printf '{"total_count": 101}\n' >"$W/fb/r.2"
    fresh page2_no_runs "$SHA" 100 "$W/fb/r"
    want "page 2 has no workflow_runs (fails the job)" 1 ""
    printf '{"total_count": 101, "workflow_runs": {"id": 101}}\n' >"$W/fb/r.2"
    fresh page2_object_runs "$SHA" 100 "$W/fb/r"
    want "page 2 workflow_runs is not an array (fails the job)" 1 ""
    printf '{"total_count": "101", "workflow_runs": []}\n' >"$W/fb/r.2"
    fresh page2_string_total "$SHA" 100 "$W/fb/r"
    want "page 2 total_count is not a number (fails the job)" 1 ""
    printf 'not json\n' >"$W/fb/r.2"
    fresh page2_not_json "$SHA" 100 "$W/fb/r"
    want "page 2 is not JSON (fails the job)" 1 ""
    clear_pages
    pg 101 100 1
    fresh pages_ok "$SHA" 101 "$W/fb/r"
    want "101 runs, 100 then 1: counts add up" 0 "false "
    clear_pages
    pg 101 100 2
    fresh page2_wrong_count "$SHA" 102 "$W/fb/r"
    want "page 2 holds more runs than total_count allows (fails the job)" 1 ""
    clear_pages
    pg 102 100 1
    fresh page2_short "$SHA" 101 "$W/fb/r"
    want "the runs read are fewer than total_count (fails the job)" 1 ""
    grep -q 'total_count' "$W/fb/out" && echo "PASS: freshness: the count mismatch error names total_count" || {
        echo "FAIL: freshness: count mismatch error unclear: $(cat "$W/fb/out")"
        fail=1
    }
    clear_pages
    pg x 5
    fresh bad_total "$SHA" 5 "$W/fb/r"
    want "a non-numeric total_count on page 1 (fails the job)" 1 ""
    clear_pages
    pg 5 5
    printf '{"total_count": 5, "workflow_runs": null}\n' >"$W/fb/r.1"
    fresh null_runs "$SHA" 5 "$W/fb/r"
    want "workflow_runs null on page 1 (fails the job)" 1 ""
    clear_pages
    pg 101 100 1
    python3 -I - "$W/fb/r.2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["total_count"] = 102; json.dump(d, open(sys.argv[1], "w"))
PY
    fresh total_changes "$SHA" 101 "$W/fb/r"
    want "total_count changes between pages (fails the job)" 1 ""
    clear_pages
    pg 101 100 1
    : >"$W/fb/r.fail2"
    fresh api_call_fails "$SHA" 101 "$W/fb/r"
    want "the API call exits non-zero on page 2 (fails the job)" 1 ""
    clear_pages
    runs 1 "100|$T1|success" >"$W/fb/r"
    fresh badid "$SHA" "x1" "$W/fb/r"
    want "no valid run id from the gate" 1 ""
    fresh badhead "not-a-sha" 100 "$W/fb/r"
    want "an unreadable branch head" 1 ""
fi

[ "$fail" = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit "$fail"
