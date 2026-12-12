#!/usr/bin/env bash
# Test for scripts/wait-for-ci-green.sh. No network: GH_BIN points at a stub
# that replays one canned workflow-runs answer and one canned check-runs answer
# per poll from two sequence files (the last line repeats).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$root/scripts/wait-for-ci-green.sh"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

# The stub answers like `gh api --paginate <url> [--jq FILTER]`: it builds the
# JSON of the workflow-runs endpoint (.../actions/workflows/ci.yml/runs) or of
# the check-runs endpoint (.../commits/<sha>/check-runs) from a spec line and,
# when --jq is given, applies that filter with jq -r, so the real script's
# filters are what get tested. Field names are those of the GitHub REST API.
cat >"$work/gh-stub" <<'STUB'
#!/usr/bin/env bash
# Poll N reads line N of $STUB_RUNS (workflow runs) and line N of $STUB_CHECKS
# (check runs); the last line repeats. N counts workflow-runs calls.
#   STUB_RUNS line: runs separated by "|", each
#     id~started_at~status~conclusion~event~branch~suite~sha~prs
#   defaults for blank trailing fields: event push, branch main, suite = id,
#   sha = the commit under test, prs 0 (a number of pull requests).
#   STUB_CHECKS line: check runs separated by "|", each
#     name~app-slug~suite~status~conclusion      ("G" stands for `CI green`)
# "ERR" makes the call fail; an empty line means nothing listed.
url=""
filter=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --jq) filter="$2" ;;
        repos/*) url="$1" ;;
    esac
    shift
done
n=0
[[ -f "$STUB_COUNT" ]] && n="$(cat "$STUB_COUNT")"
if [[ "$url" == */actions/workflows/ci.yml/runs* ]]; then
    n=$((n + 1))
    echo "$n" >"$STUB_COUNT"
    [[ -z "${STUB_URL_LOG:-}" ]] || echo "$url" >>"$STUB_URL_LOG"
    file="$STUB_RUNS"
elif [[ "$url" == */commits/*/check-runs* ]]; then
    file="$STUB_CHECKS"
else
    echo "stub: unexpected url $url" >&2
    exit 1
fi
((n < 1)) && n=1
total="$(wc -l <"$file")"
((n > total)) && n="$total"
line="$(sed -n "${n}p" "$file")"
[[ "$line" == ERR ]] && exit 1
full="0123abc0000000000000000000000000000000ff"
if [[ "$file" == "$STUB_RUNS" ]]; then
    json="$(printf '%s\n' "$line" | tr '|' '\n' | jq -R -s --arg full "$full" '
      {workflow_runs: [split("\n")[] | select(length > 0) | split("~") | {
        id: (.[0] | tonumber),
        run_started_at: (if .[1] == "" then null else .[1] end),
        status: .[2],
        conclusion: (if .[3] == "" then null else .[3] end),
        event: (if (.[4] // "") == "" then "push" else .[4] end),
        head_branch: (if (.[5] // "") == "" then "main" else .[5] end),
        check_suite_id: (if (.[6] // "") == "" then (.[0] | tonumber) else (.[6] | tonumber) end),
        head_sha: (if (.[7] // "") == "" then $full else .[7] end),
        pull_requests: [range(0; ((.[8] // "0") | tonumber))] | map({number: 5})}]}')"
else
    json="$(printf '%s\n' "$line" | tr '|' '\n' | jq -R -s '
      {check_runs: [split("\n")[] | select(length > 0) | split("~") | {
        name: (if .[0] == "G" then "CI green" else .[0] end),
        app: {slug: .[1]},
        check_suite: {id: (.[2] | tonumber)},
        status: .[3],
        conclusion: (if .[4] == "" then null else .[4] end)}]}')"
fi
if [[ -n "$filter" ]]; then
    printf '%s\n' "$json" | jq -r "$filter"
else
    printf '%s\n' "$json"
fi
STUB
chmod +x "$work/gh-stub"

failures=0
other="ffffffffffffffffffffffffffffffffffffffff"

# run_case <name> <want-rc> <want-text> <timeout> <runs-seq|-> <checks-seq|->
# A sequence is lines joined with "@@".
run_case() {
    local name="$1" want_rc="$2" want_text="$3" timeout="$4" out rc=0
    printf '%s\n' "${5//@@/$'\n'}" >"$work/runs"
    printf '%s\n' "${6//@@/$'\n'}" >"$work/checks"
    rm -f "$work/count" "$work/gho"
    : >"$work/gho"
    out="$(GH_BIN="$work/gh-stub" STUB_RUNS="$work/runs" STUB_CHECKS="$work/checks" STUB_COUNT="$work/count" \
        GITHUB_OUTPUT="$work/gho" WAIT_TIMEOUT_SECONDS="$timeout" POLL_INTERVAL_SECONDS=1 \
        "$script" owner/repo 0123abc 2>&1)" || rc=$?
    if [[ $rc -eq $want_rc && "$out" == *"$want_text"* ]]; then
        echo "ok: $name"
    else
        echo "FAIL: $name (rc=$rc, wanted rc=$want_rc and text '$want_text')"
        echo "$out"
        failures=$((failures + 1))
    fi
}
# has_output <name> <expected GITHUB_OUTPUT content>
has_output() {
    if [[ "$(cat "$work/gho")" == "$2" ]]; then
        echo "ok: $1"
    else
        echo "FAIL: $1 (GITHUB_OUTPUT was '$(cat "$work/gho")', wanted '$2')"
        failures=$((failures + 1))
    fi
}

t1="2026-10-25T10:00:00Z"
t2="2026-10-25T10:05:00Z"
G="G~github-actions"

# The push run succeeded and its own `CI green` check run agrees.
run_case success 0 "run-id=11" 5 "11~$t1~completed~success" "$G~11~completed~success"
has_output "the run id is written to GITHUB_OUTPUT" "id=11"
run_case failed-run 1 "concluded failure" 5 "11~$t1~completed~failure" "$G~11~completed~success"
run_case cancelled-run 1 "concluded cancelled" 5 "11~$t1~completed~cancelled" ""
run_case never-appears 1 "no push run of ci.yml" 2 "" ""
run_case running-then-green 0 "run-id=11" 10 \
    "11~$t1~queued~@@11~$t1~in_progress~@@11~$t1~completed~success" "$G~11~completed~success"
run_case still-running-times-out 1 "timed out" 2 "11~$t1~in_progress~" ""
run_case transient-runs-error 0 "run-id=11" 10 "ERR@@11~$t1~completed~success" "$G~11~completed~success"
# The check run may be listed a moment after the run ends: wait for it.
run_case check-run-appears-late 0 "run-id=11" 10 "11~$t1~completed~success" ""$'@@'"$G~11~completed~success"
run_case check-run-never-appears 1 "timed out" 2 "11~$t1~completed~success" ""
run_case check-run-failed 1 "concluded failure" 5 "11~$t1~completed~success" "$G~11~completed~failure"
# The check run must be the one in THIS run's suite.
run_case check-run-from-another-suite 1 "timed out" 2 "11~$t1~completed~success" "$G~99~completed~success"
run_case check-run-other-app 1 "timed out" 2 "11~$t1~completed~success" "G~some-other-app~11~completed~success"
run_case check-run-other-name 1 "timed out" 2 "11~$t1~completed~success" "Other~github-actions~11~completed~success"
# A same-SHA workflow_dispatch (or schedule, or pull request) run cannot decide.
run_case dispatch-success-alone 1 "no push run of ci.yml" 2 \
    "21~$t2~completed~success~workflow_dispatch" "$G~21~completed~success"
run_case dispatch-success-newer-than-push-failure 1 "concluded failure" 5 \
    "11~$t1~completed~failure|21~$t2~completed~success~workflow_dispatch" "$G~11~completed~failure|$G~21~completed~success"
run_case dispatch-failure-newer-than-push-success 0 "run-id=11" 5 \
    "11~$t1~completed~success|21~$t2~completed~failure~workflow_dispatch" "$G~11~completed~success|$G~21~completed~failure"
run_case dispatch-running-ignored 0 "run-id=11" 5 \
    "11~$t1~completed~success|21~$t2~in_progress~~workflow_dispatch" "$G~11~completed~success"
run_case schedule-success-alone 1 "no push run of ci.yml" 2 \
    "21~$t2~completed~success~schedule" "$G~21~completed~success"
run_case pull-request-run-ignored 1 "no push run of ci.yml" 2 \
    "21~$t2~completed~success~pull_request" "$G~21~completed~success"
# The artifact id is the push run's, never the dispatch run's, even when the
# dispatch run is newer, green and its check run is the only one listed.
run_case push-id-not-dispatch-id 0 "run-id=11" 5 \
    "21~$t2~completed~success~workflow_dispatch|11~$t1~completed~success" "$G~21~completed~success|$G~11~completed~success"
has_output "the id written is the push run's" "id=11"
# Branch, commit and pull-request binding of the push run itself.
run_case push-other-branch 1 "no push run of ci.yml" 2 "11~$t1~completed~success~push~feature-x" "$G~11~completed~success"
run_case push-other-sha 1 "no push run of ci.yml" 2 "11~$t1~completed~success~push~main~~$other" "$G~11~completed~success"
run_case push-with-pull-request 1 "no push run of ci.yml" 2 "11~$t1~completed~success~push~main~~~1" "$G~11~completed~success"
# Several push runs on one commit: the newest decides, in any listing order.
run_case older-success-newer-failure 1 "concluded failure" 5 \
    "11~$t1~completed~success|12~$t2~completed~failure" "$G~11~completed~success"
run_case older-failure-newer-success 0 "run-id=12" 5 \
    "11~$t1~completed~failure|12~$t2~completed~success" "$G~12~completed~success"
run_case newest-listed-first 1 "concluded failure" 5 \
    "12~$t2~completed~failure|11~$t1~completed~success" "$G~11~completed~success"
run_case tie-broken-by-id 1 "concluded failure" 5 \
    "7~$t1~completed~success|9~$t1~completed~failure" "$G~7~completed~success"
run_case newest-in-progress-waits 1 "timed out" 2 \
    "11~$t1~completed~success|12~$t2~in_progress~" "$G~11~completed~success"
run_case unstarted-is-newest 1 "timed out" 2 \
    "11~$t1~completed~success|12~~queued~" "$G~11~completed~success"
# A suite id shared with another run does not let that run's check decide.
run_case check-in-sibling-suite 1 "timed out" 2 \
    "11~$t1~completed~success~push~main~50" "$G~12~completed~success"
run_case check-in-own-suite 0 "run-id=11" 5 \
    "11~$t1~completed~success~push~main~50" "$G~50~completed~success"

# The query itself is bound to ci.yml, the push event, the commit and the branch.
printf '%s\n' "11~$t1~completed~success" >"$work/runs"
printf '%s\n' "$G~11~completed~success" >"$work/checks"
rm -f "$work/count" "$work/urls"
GH_BIN="$work/gh-stub" STUB_RUNS="$work/runs" STUB_CHECKS="$work/checks" STUB_COUNT="$work/count" STUB_URL_LOG="$work/urls" \
    WAIT_TIMEOUT_SECONDS=5 POLL_INTERVAL_SECONDS=1 "$script" owner/repo 0123abc >/dev/null 2>&1 || true
if grep -q 'actions/workflows/ci.yml/runs?head_sha=0123abc&event=push&branch=main' "$work/urls"; then
    echo "ok: the run is looked up by workflow, commit, event and branch"
else
    echo "FAIL: run lookup url: $(cat "$work/urls" 2>/dev/null)"
    failures=$((failures + 1))
fi

# Branch names are validated.
rc=0
DEFAULT_BRANCH='bad branch' "$script" owner/repo 0123abc >/dev/null 2>&1 || rc=$?
if [[ $rc -eq 2 ]]; then
    echo "ok: bad branch name refused"
else
    echo "FAIL: bad branch name gave rc=$rc, wanted 2"
    failures=$((failures + 1))
fi

# A concluded failure must return at once, not after the timeout.
printf '%s\n' "11~$t1~completed~failure" >"$work/runs"
rm -f "$work/count"
start=$SECONDS
GH_BIN="$work/gh-stub" STUB_RUNS="$work/runs" STUB_CHECKS="$work/checks" STUB_COUNT="$work/count" \
    WAIT_TIMEOUT_SECONDS=30 POLL_INTERVAL_SECONDS=5 "$script" owner/repo 0123abc >/dev/null 2>&1 || true
if ((SECONDS - start < 4)); then
    echo "ok: failure is immediate"
else
    echo "FAIL: failure waited $((SECONDS - start)) s"
    failures=$((failures + 1))
fi

# Bad input is refused.
rc=0
"$script" >/dev/null 2>&1 || rc=$?
if [[ $rc -eq 2 ]]; then
    echo "ok: usage refused"
else
    echo "FAIL: no arguments gave rc=$rc, wanted 2"
    failures=$((failures + 1))
fi

if [[ $failures -gt 0 ]]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all wait-for-ci-green tests passed"
