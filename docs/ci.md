# CI

`.github/workflows/ci.yml` runs on pushes to main, pull requests, a weekly schedule and manual dispatch.
The `shell` job calls the GYST bash-ci workflow (shellcheck and shfmt on `scripts/`), and `security` calls the GYST security workflow (CodeQL for workflows, gitleaks, semgrep).
The local `build` job runs `scripts/check-site.sh` (element and attribute allowlist, balanced markup in the sources and the built pages, host list and link prefixes in `scripts/allowed-hosts.txt` and `scripts/allowed-links.txt`) and the tests for the checker, the file manifest, the CI wait helper, the smoke check and the deploy workflow guards, then uploads `dist/` as the `signature-site` artifact for 7 days.
`CI green` needs all three jobs, runs even when one fails, and fails if any did not succeed, so it is the only required check.
Every action is pinned by commit SHA with a version comment, and Dependabot proposes weekly grouped updates after a 7 day cooldown.
