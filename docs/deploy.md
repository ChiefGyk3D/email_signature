# Deploying the signature page to Cloudflare Pages

`.github/workflows/deploy.yml` publishes the page to the Pages project
`signature`, a Cloudflare Pages site built from this repository and served on your own hostname. It runs on a push to
`main` and on a manual run, never on a pull request. It is not a required check;
`CI green` stays the only gate. This is a small local copy of the pattern in
no-php-no-cry; it is to be swapped for the shared GYST pages-deploy workflow.

## How a deploy works

1. `gate` resolves ONE run: the push run of `ci.yml` on this exact commit on the
   default branch (`scripts/wait-for-ci-green.sh`). It waits for that run to end
   (no result in 25 minutes fails) and for the `CI green` check run in that
   run's own check suite, then outputs the run id. A `workflow_dispatch`,
   scheduled or pull request run of `ci.yml` on the same commit cannot decide.
   The commit is `github.sha`, fixed when the run starts, so a later push cannot
   swap what is deployed.
2. `verify` downloads the `signature-site` artifact of exactly that run id and
   runs `SKIP_BUILD=1 DIST=site bash scripts/check-site.sh`. That first requires
   the exact file set from `scripts/site-manifest.sh`: `index.html`, `404.html`,
   `copy.js`, `_headers` and `<slug>/index.html` for each person in `scripts/people.txt`,
   with no other file, directory or symlink. Then it checks hosts against
   `scripts/allowed-hosts.txt`, anchor links against the prefixes in
   `scripts/allowed-links.txt`, image sources and CSS `url()` values against
   `scripts/allowed-images.txt`, and the signatures against an element and
   attribute allowlist and balanced-markup rules, and uploads the result as
   `site-verified`. It also outputs the expected file list and one sha256 over
   the sorted per-file digests of the verified directory. No credentials.
3. `deploy` is the only job with `id-token: write`, and it runs no file from the
   repository at any step. A script run before the login could append
   `BASH_ENV` or `NODE_OPTIONS` to `$GITHUB_ENV` and have a later step load a
   file from the checkout with the token present, so the checkout holds only
   `deploy/` (the Wrangler lockfile). Before any credential exists it installs
   Wrangler (`npm ci --ignore-scripts`), downloads `site-verified` and checks it
   with fixed inline shell against the verify job's outputs: the file list must
   be `index.html`, `404.html`, `copy.js`, `_headers` and one `<slug>/index.html` per person,
   the directory must hold exactly those regular files (no extra file, directory
   or symlink), and the sha256 over the sorted per-file digests must equal the
   verify job's. Then it fetches the credentials from Doppler over OIDC. Wrangler
   (`pages project list --json`, `pages project create` when the project is not
   listed, then `pages deploy`) runs as `cd <empty dir> && env -i` with only
   `PATH`, `HOME` (a fresh empty directory under `$RUNNER_TEMP`), `CI`,
   `WRANGLER_SEND_METRICS` and the two Cloudflare values, and gets the site
   directory by absolute path, so no wrangler config, `.env` or `package.json` is
   found and no `BASH_ENV`, `NODE_*` or `NPM_*` reaches it.
   `scripts/test-deploy-workflow.sh` checks every step of the job, before and
   after the login: it fails on any repository path, script or interpreter, any
   write to or mention of `GITHUB_ENV` or `GITHUB_PATH`, any `env:` key that sets
   `BASH_ENV`, `ENV`, `NODE_*`, `NPM_*`, `LD_*`, `PATH` or `WRANGLER_*`, and any
   Wrangler call that is not scrubbed. It reads each `run:` block with a
   quote-aware comment stripper (a `#` inside quotes is not a comment), allows only
   a short list of command words, and allows only the five exact pinned `uses:`
   references the job holds today; a new action or a new pin means editing that
   list in the same reviewed change. The primary control is exact pinning: the
   job header and every step of the deploy job are hashed over their exact text
   and compared, in order, with `scripts/deploy-steps.sha256`, and the test fails
   when a step is added, removed, reordered or changed without that file being
   updated in the same change (it prints the step name and both digests). Editing
   the deploy job therefore requires a security review of the workflow diff; the
   updated digest file is the record of that review. Regenerate it with
   `bash scripts/test-deploy-workflow.sh --print-digests`. The digest file also
   holds a `whole file` line, the sha256 of the exact bytes of `deploy.yml`, so an
   edit anywhere in the file (a comment, a workflow-level `env:` or `defaults:`,
   another job) fails until the digests are regenerated; the per-step lines make
   the failure name the step. Editing `deploy.yml` or `scripts/deploy-steps.sha256` needs a security
   review of the diff. The test also fails on its own if the workflow has a
   top-level `env:` or `defaults:`, `defaults:` or an unreviewed `env:` on the
   deploy job, a job that calls a reusable workflow, jobs other than `gate`,
   `verify`, `deploy` and `smoke`, a `needs` on the deploy job other than
   `[gate, verify]`, or an env key such as `BASH_ENV`, `NODE_*`, `NPM_*`, `LD_*`,
   `PATH`, `SHELL`, `IFS` or `WRANGLER_*` anywhere; if the digest file repeats or
   lacks a step id; and if `ci.yml` stops running this test in a step and a job that
   cannot be skipped or ignored (see `docs/ci.md`). The text scan is a
   second layer: it allows only the command words the job uses today, and for each
   word that can take a script, a sub-command or an option that executes or writes
   (`sed`, `jq`, `find`, `xargs`, `sort`, `cut`, `tr`, `wc`, `sha256sum`, `gh`,
   `mktemp`, `cd`, `read`, `set`, `npm`) it allows only the exact command text found
   in `deploy.yml` today; any other form of an allowed word fails. List the reviewed
   forms with `bash scripts/test-deploy-workflow.sh --print-commands`. It also rejects indirect expansion (`${!x}`), any redirection
   whose target is not a reviewed literal (`/dev/null`, `"$GITHUB_OUTPUT"`), and
   any `wr()` definition, Wrangler call or `env` use that is not the exact
   reviewed text. Before the first Cloudflare write (creating
   the project, then publishing), a step with the job's own token
   (`contents: read`, `actions: read`; the only reason the job holds
   `actions: read`) and no repository file runs two checks. It reads the default
   branch head with `gh api`: if it is not the commit this run started for, the
   run prints a notice, publishes nothing and succeeds, because a newer push run
   deploys. It then reselects the newest push run of `ci.yml` for this commit on
   the default branch (newest by start time, then id) and requires that it is the
   run the gate chose and a success now. If not (the commit was pushed again and
   a newer run is pending, failed or passed, or the chosen run was re-run and is
   pending or failed), the job fails with an error naming the reason and
   publishes nothing, because a green run that published nothing would be a
   false state; re-run Deploy once CI has settled. Only the moved branch head is
   a green skip. The run list is read page by page (100 per page). Every page
   must be well formed (`workflow_runs` an array, `total_count` a number, the
   same on every page), a failed or unparsable API call fails the job, the runs
   read must add up to `total_count`, and `total_count` may not exceed 1000
   (exactly 1000 is read; more fails with an error). The runs are ordered as the
   gate script orders them: by start time, a run with no start time yet counting
   as the newest, then by id. The project step and the publish step run
   only when this step said `skip=false`; `scripts/test-deploy-workflow.sh` fails
   if any Cloudflare-writing step comes before it or lacks that condition, and
   runs the step against a stub for each case. The job runs harden-runner in `block` mode with an explicit, unmeasured
   allow-list. If a host is missing, the first run blocks it and the log names it
   (nothing was sent): add `host:443` to `allowed-endpoints` and re-run.
4. `smoke` runs only when `deploy` published. It runs
   `scripts/smoke-site.sh https://<your-signature-site> site` with the
   downloaded artifact. Every page and `copy.js` served must match the
   artifact's sha256; `/copy.js` must also carry `Cache-Control: no-cache`; the CSP and `X-Content-Type-Options: nosniff` of each
   page, `copy.js` and the 404 for an unknown path must match the artifact's
   `_headers`, and the 404 body must be the artifact's `404.html` byte for byte
   (Cloudflare Pages serves a root `404.html` with status 404 for an unknown path). No credentials.

Each job checks out only the files its scripts read (sparse checkout; `deploy`
needs only `/deploy/`); `scripts/test-sparse-checkout.sh` runs each script in a
directory holding only that list and fails if a file is missing.

## Repository variables (not secrets)

| Variable | Purpose |
| --- | --- |
| `DOPPLER_PROJECT` | Secrets project holding the deploy credentials |
| `DOPPLER_CONFIG` | Config inside that project (a dedicated CI config) |
| `DOPPLER_CLOUDFLARE_IDENTITY_ID` | Doppler OIDC identity UUID for the deploy service account |

All three are required. If one is empty the deploy job fails before anything is
fetched, and the error names it. Until they are set, a push to `main` fails the
deploy run; that is intended, so a deploy never skips silently.

The deploy job needs two values from Doppler: `CLOUDFLARE_API_TOKEN` and
`CLOUDFLARE_ACCOUNT_ID`. Only those two names are exported to the job. No
workflow reads a GitHub secret and there is no token fallback; if Doppler does
not supply both, the job fails naming what is missing. The config must hold only
these two values, because the action reads the whole config before it selects
the two names.

## Owner setup (an agent never creates these)

- Cloudflare: a user API token with exactly one permission, Account, Cloudflare
  Pages: Edit, on the one account. That permission is account-wide across Pages
  projects; set a short expiry and rotate. The Pages project itself is created by
  the workflow.
- Doppler: put the two values in a dedicated CI config of the product's project
  (environment `dev` first), read from a prompt or standard input, never from a
  command line. Create a service account with the Viewer role on that config and
  one OIDC identity for it: issuer `https://token.actions.githubusercontent.com`,
  subject limited to `refs/heads/main` in the form the repository's OIDC
  customization emits (check with
  `gh api repos/<owner>/<repo>/actions/oidc/customization/sub`), no wildcard,
  never one matching `:pull_request`.
- Set the three repository variables above, then run Deploy by hand from `main`.
- Custom domain: in the Cloudflare dashboard, attach your own hostname to the
  Pages project (Custom domains), then create the proxied CNAME for that
  hostname pointing at the project's Pages address. Done means the domain
  shows active and the public URL serves the page.
- Cache rule: if the zone's Browser Cache TTL overrides the page's `no-cache`
  header on `/copy.js`, add a cache rule for that path with the browser TTL set
  to respect origin.

## Rolling back

Use the Cloudflare dashboard (project, Deployments, a previous deployment,
Rollback), or revert on `main` and let the workflow redeploy.
