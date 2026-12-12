# Deploying the signature page to Cloudflare Pages

`.github/workflows/deploy.yml` publishes the page to the Pages project
`signature`, served at `https://signature.chiefgyk3d.app`. It runs on a push to
`main` and on a manual run, never on a pull request. It is not a required check;
`CI green` stays the only gate. This is a small local copy of the pattern in
no-php-no-cry; it is to be swapped for the shared GYST pages-deploy workflow.

## How a deploy works

1. `gate` waits for the `CI green` check run of `ci.yml` on this exact commit
   (`scripts/wait-for-ci-green.sh`, no result in 25 minutes fails), then finds
   the successful push run of `ci.yml` for that commit. The commit is
   `github.sha`, fixed when the run starts, so a later push cannot swap what is
   deployed.
2. `verify` downloads that run's `signature-site` artifact, requires exactly
   `index.html`, `copy.js` and `_headers` (nothing Pages would run or route),
   runs `SKIP_BUILD=1 DIST=site bash scripts/check-site.sh` on the download, and
   uploads it as `site-verified`. No secret exists in this job.
3. `deploy` is the only job with `id-token: write`. Before any secret exists it
   installs Wrangler from `deploy/package-lock.json` (`npm ci --ignore-scripts`),
   downloads `site-verified` and re-runs the same checks. Then it fetches the
   credentials from Doppler over OIDC, creates the project if missing
   (`scripts/ensure-pages-project.sh`), and runs `wrangler pages deploy`. The job
   runs harden-runner in `block` mode with an explicit, unmeasured allow-list. If
   a host is missing, the first run blocks it and the log names it (nothing was
   sent): add `host:443` to `allowed-endpoints` and re-run.
4. `smoke` runs `scripts/smoke-site.sh https://signature.chiefgyk3d.app` with
   `SMOKE_HEADERS_FILE` set to the downloaded `_headers`. No credentials.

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
