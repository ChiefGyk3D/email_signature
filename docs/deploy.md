# Deploying the signature page to Cloudflare Pages

`.github/workflows/deploy.yml` publishes the page to the Pages project
`signature`, served at `https://signature.chiefgyk3d.app`. It runs on a push to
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
   the exact file set from `scripts/site-manifest.sh`: `index.html`, `copy.js`,
   `_headers` and `<slug>/index.html` for each person in `scripts/people.txt`,
   with no other file, directory or symlink. Then it checks hosts against
   `scripts/allowed-hosts.txt` and the signatures against an element and
   attribute allowlist, and uploads the result as `site-verified`. No secret.
3. `deploy` is the only job with `id-token: write`. Before any secret exists it
   installs Wrangler from `deploy/package-lock.json` (`npm ci --ignore-scripts`),
   downloads `site-verified` and re-runs the same check. Then it fetches the
   credentials from Doppler over OIDC. From that point no script of the
   repository runs, only the pinned `deploy/node_modules/.bin/wrangler`
   (`pages project list --json`, `pages project create` when the project is not
   listed, then `pages deploy`); `scripts/test-deploy-workflow.sh` fails if a
   later step runs a repository path. The job runs harden-runner in `block` mode
   with an explicit, unmeasured allow-list. If a host is missing, the first run
   blocks it and the log names it (nothing was sent): add `host:443` to
   `allowed-endpoints` and re-run.
4. `smoke` runs `scripts/smoke-site.sh https://signature.chiefgyk3d.app site`
   with the downloaded artifact. Every page and `copy.js` served must match the
   artifact's sha256; the CSP comes from the artifact's `_headers`. No credentials.

Each job checks out only the files its scripts read (sparse checkout);
`scripts/test-sparse-checkout.sh` runs each script in a directory holding only
that list and fails if a file is missing.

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
- Custom domain: attach `signature.chiefgyk3d.app` to the Pages project in the
  dashboard (it creates the DNS record). Done means the domain shows active and
  the public URL serves the page.

## Rolling back

Use the Cloudflare dashboard (project, Deployments, a previous deployment,
Rollback), or revert on `main` and let the workflow redeploy.
