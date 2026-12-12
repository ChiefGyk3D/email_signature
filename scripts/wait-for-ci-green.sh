#!/usr/bin/env bash
# Usage: scripts/wait-for-ci-green.sh <owner/repo> <commit-sha>
#
# Waits for ONE ci.yml run on a commit and prints its id, so a deploy never
# publishes a commit CI has not passed and downloads its artifact from the very
# run that was judged.
#
# The run: a run of workflow ci.yml (the workflow-runs endpoint of ci.yml) whose
# event is push, whose branch is the default branch, whose head_sha starts with
# this commit and that belongs to no pull request. Any other run of ci.yml on the
# same commit (workflow_dispatch, schedule, a pull request) is IGNORED: it can
# neither deny nor approve. Of the matching runs the NEWEST decides, by
# run_started_at and then id (no start time yet counts as newest):
#   queued/running           keep waiting
#   ended, not success       exit 1 at once
#   success                  then the `CI green` check run must exist, belong to
#                            the GitHub Actions app, sit in THIS run's check
#                            suite (check_suite_id) and be a completed success;
#                            else wait (it may not be listed yet), and a
#                            completed non-success check run exits 1
#   no run, or never ends    exit 1 after the bounded wait
# On success it prints `run-id=<id>` and, when GITHUB_OUTPUT is set, appends
# `id=<id>` to it. The timeout message names only the rule, never run content.
#
# Environment:
#   WAIT_TIMEOUT_SECONDS   total wait (default 1500, 25 minutes)
#   POLL_INTERVAL_SECONDS  delay between polls (default 20)
#   DEFAULT_BRANCH         branch the run must belong to (default main)
#   CI_CHECK_NAME          check run name (default "CI green")
#   CI_WORKFLOW_FILE       workflow file name (default ci.yml)
#   GH_BIN                 the gh command (default gh); tests point it at a stub
#   GH_TOKEN               read by gh; needs actions: read and checks: read
set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "usage: wait-for-ci-green.sh <owner/repo> <commit-sha>"
    exit 2
fi
repo="$1"
sha="$2"
timeout="${WAIT_TIMEOUT_SECONDS:-1500}"
interval="${POLL_INTERVAL_SECONDS:-20}"
name="${CI_CHECK_NAME:-CI green}"
workflow="${CI_WORKFLOW_FILE:-ci.yml}"
gh_bin="${GH_BIN:-gh}"
default_branch="${DEFAULT_BRANCH:-main}"

for v in "$timeout" "$interval"; do
    [[ "$v" =~ ^[0-9]+$ ]] || {
        echo "input: wait settings must be whole numbers of seconds (got '${v}')"
        exit 2
    }
done
[[ "$default_branch" =~ ^[A-Za-z0-9._/-]{1,100}$ ]] || {
    echo "input: DEFAULT_BRANCH has unexpected characters"
    exit 2
}
[[ "$workflow" =~ ^[A-Za-z0-9._-]{1,100}$ ]] || {
    echo "input: CI_WORKFLOW_FILE has unexpected characters"
    exit 2
}
[[ "$sha" =~ ^[0-9a-f]{7,64}$ ]] || {
    echo "input: not a commit sha: ${sha}"
    exit 2
}

# Fields are tab separated, and `read` with a tab IFS collapses EMPTY fields (tab
# is whitespace to it), which shifts every later field. So a missing value is
# written as "-", never left empty. (An unfinished run has no conclusion: left
# empty, its event field slid into the wrong column, the run was dropped as "not a
# push run", and an older green run decided.)
# One "started<TAB>id<TAB>status<TAB>conclusion<TAB>suite<TAB>event<TAB>branch<TAB>head_sha<TAB>prs"
# line per run of the workflow file on this commit. A missing run_started_at
# sorts as the newest.
runs_query() {
    "$gh_bin" api --paginate "repos/${repo}/actions/workflows/${workflow}/runs?head_sha=${sha}&event=push&branch=${default_branch}&per_page=100" \
        --jq '.workflow_runs[] | [(.run_started_at // "9999-12-31T23:59:59Z"), (.id | tostring), (.status // "-"), (.conclusion // "-"), (.check_suite_id | tostring), (.event // "-"), (.head_branch // "-"), (.head_sha // "-"), ((.pull_requests // []) | length | tostring)] | @tsv'
}

# One "suite<TAB>status<TAB>conclusion" line per check run with this name that
# belongs to the GitHub Actions app.
checks_query() {
    "$gh_bin" api --paginate "repos/${repo}/commits/${sha}/check-runs?per_page=100" \
        --jq ".check_runs[] | select(.name == \"${name}\" and .app.slug == \"github-actions\") | [(.check_suite.id | tostring), (.status // \"-\"), (.conclusion // \"-\")] | @tsv"
}

start=$SECONDS
while :; do
    all=""
    if ! all="$(runs_query 2>&1)"; then
        echo "poll: the workflow-runs call failed, will retry"
        all=""
    fi

    # Keep only the push run of the default branch for this commit.
    matching=""
    while IFS=$'\t' read -r started id status conclusion suite event branch head prs; do
        [[ "$id" =~ ^[0-9]+$ ]] || continue
        [[ "$event" == push && "$branch" == "$default_branch" && "$prs" == 0 ]] || continue
        [[ "$head" == "$sha"* ]] || continue
        matching+="${started}"$'\t'"${id}"$'\t'"${status}"$'\t'"${conclusion}"$'\t'"${suite}"$'\n'
    done <<<"$all"

    status="" conclusion="" run_id="" suite=""
    if [[ -n "$matching" ]]; then
        newest="$(printf '%s' "$matching" | sort -t$'\t' -k1,1 -k2,2n | tail -n 1)"
        IFS=$'\t' read -r _ run_id status conclusion suite <<<"$newest"
    fi

    if [[ "$status" == completed ]]; then
        if [[ "$conclusion" != success ]]; then
            [[ "$conclusion" != - ]] || conclusion=unknown
            echo "gate: ${workflow} concluded ${conclusion} on ${sha}; not deploying"
            exit 1
        fi
        # The run succeeded. Its own `CI green` check run must agree.
        checks=""
        if ! checks="$(checks_query 2>&1)"; then
            echo "poll: the check-runs call failed, will retry"
            checks=""
        fi
        c_status="" c_conclusion=""
        while IFS=$'\t' read -r c_suite s c; do
            [[ -n "$c_suite" && "$c_suite" == "$suite" ]] || continue
            c_status="$s" c_conclusion="$c"
        done <<<"$checks"
        if [[ "$c_status" == completed ]]; then
            if [[ "$c_conclusion" == success ]]; then
                echo "ok: '${name}' is green on ${sha} in ${workflow} run ${run_id}"
                echo "run-id=${run_id}"
                if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
                    echo "id=${run_id}" >>"$GITHUB_OUTPUT"
                fi
                exit 0
            fi
            [[ "$c_conclusion" != - ]] || c_conclusion=unknown
            echo "gate: '${name}' concluded ${c_conclusion} in the run on ${sha}; not deploying"
            exit 1
        fi
        status=waiting-for-check
    fi

    if ((SECONDS - start >= timeout)); then
        if [[ -n "$status" ]]; then
            echo "gate: timed out after ${timeout} s waiting for '${name}' on ${sha}"
        else
            echo "gate: timed out after ${timeout} s with no push run of ${workflow} on ${sha}"
        fi
        exit 1
    fi
    if [[ -n "$status" ]]; then
        echo "wait: the push run of ${workflow} is ${status} on ${sha}"
    else
        echo "wait: no push run of ${workflow} on ${sha} yet"
    fi
    sleep "$interval"
done
