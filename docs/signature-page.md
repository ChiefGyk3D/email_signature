# Signature copy page

A static page for https://signature.chiefgyk3d.app. Open it on a phone, tap Copy signature, and paste into the Outlook mobile signature box. It has no third-party scripts, fonts or trackers, and it holds nothing beyond what `mobile_signature.html` already contains.

## Build

```
bash scripts/build-site.sh     # writes dist/ (index.html, copy.js, _headers)
bash scripts/check-site.sh     # builds, then checks the output
bash scripts/test-check-site.sh  # proves the check fails on planted defects
```

The signature is read from `mobile_signature.html` at build time and inserted verbatim into `<div id="signature">`. It is never duplicated in the repo.

## Content Security Policy

```
Content-Security-Policy: default-src 'none'; img-src https://raw.githubusercontent.com; style-src 'unsafe-inline'; script-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
```

`style-src 'unsafe-inline'` is needed because the signature is email HTML that styles itself with inline `style` attributes. Scripts stay locked to `'self'`, with no inline script.

## Deploy

Handled in a later change.

## Post-deploy smoke check

`scripts/smoke-site.sh <base-url>` (or `SITE_URL`) checks a deployed site: `/` is 200 HTML, exactly one CSP header equal to the `_headers` policy (`SMOKE_HEADERS_FILE`, default `./_headers`), nosniff, one signature block and only the `/copy.js` script with no `javascript:` URL or `on*` handler, `/copy.js` is served as JavaScript with nosniff, and an unknown path is 404. It uses https only (http only for 127.0.0.1 and localhost) and follows no redirects. `bash scripts/test-smoke-site.sh` proves it against a local server.
