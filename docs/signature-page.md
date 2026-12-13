# Signature copy site

A small static site (the copy page, a Cloudflare Pages site built from this repository) with no third-party scripts, fonts or trackers. The page is dark only.

| Path | Content |
|---|---|
| `/` | Landing page: short steps and one card per person |
| `/<slug>/` | That person's desktop and mobile signature, each with its own Copy button and Copy HTML code button |
| `/copy.js` | The one script; each Copy button's `data-copy-target` and each Copy HTML code button's `data-source-target` names the block id |
| `/404.html` | The not-found page. Cloudflare Pages serves a root `404.html`, with status 404, for any unknown path. Dark and plain, with a link back to `/`; no script, no signature region, no Copy button. The same `_headers` CSP covers it |

Each signature sits in `<div id="signature-desktop">` or `<div id="signature-mobile">`, inserted verbatim from the source file. On a phone, paste the MOBILE version into Outlook mobile (it may flatten some styling).

Each block has two buttons. **Copy** puts the rendered signature on the clipboard as rich content (`text/html` plus `text/plain`), for Outlook and other rich editors. **Copy HTML code (Thunderbird, Betterbird)** puts the signature's HTML source (the `innerHTML` of the block, the same string the rich copy uses) on the clipboard as `text/plain` only, because those clients take HTML source in a plain text box. Each built person page must hold exactly one of each button per block (desktop and mobile); `scripts/check-site.sh` and `scripts/smoke-site.sh` both assert it. The new button's status line is `status-source-<kind>`.

## Cache rule note

The `_headers` rule gives `/copy.js` `Cache-Control: no-cache`, but the zone's Browser Cache TTL setting can override that header, so browsers keep an old copy of the script. A cache rule for `/copy.js` with the browser TTL set to respect origin fixed it. After a deploy, `scripts/smoke-site.sh` checks the served header.

## Thunderbird and Betterbird

These steps come from Mozilla's Signatures support page and are unverified on the owner's version.

1. Open Account Settings and pick the identity.
2. In Signature text, tick Use HTML.
3. Click Copy HTML code on the page and paste into the Signature text box.

Alternative: tick Attach the signature from a file and pick the signature's `.html` file from this repo.

## Build

```
bash scripts/build-site.sh       # writes dist/ (index.html, 404.html, <slug>/index.html, copy.js, _headers)
bash scripts/check-site.sh       # builds, then checks every page against its source files
bash scripts/test-check-site.sh  # proves the check fails on planted defects
```

The check fails if a source file uses an element or attribute outside an allowlist (no `meta`, `base`, `link`, frames, forms, `svg`, scripts or `on*` attributes), uses a host not in `scripts/allowed-hosts.txt`, holds a `<style>` block while the CSP lacks `style-src 'unsafe-inline'`. CSS may use `@media` and plain-word comments between rules; escapes, other at-rules and URL-taking functions fail. A `<style>` block is allowed by today's CSP and reported as a NOTE (Outlook mobile may strip it).

Three more rules apply:

- Markup must be balanced. The source parser keeps a stack of open elements: a void element (`br`, `hr`, `img`) needs no end tag, every other start tag must be closed, an end tag must match the innermost open element, and anything still open at the end fails. `<a>` may not nest, and a `<p>`, `<li>`, `<td>` or `<tr>` start that a browser would close or move on its own fails, so the DOM a browser builds is the tree the check saw.
- Each built page is parsed whole: every element closes in order, every Copy and Copy HTML code button and the `/copy.js` script sit outside every signature region, and the region markers (`<div id="signature-K">` and `</div><!--/signature-K-->`) pair up exactly once per signature.
- `404.html` is parsed the same way but is plain: it must hold no `<script` at all, no `id="signature..."`, `data-copy-target`, `data-source-target` or `<button`, and a link back to `/`. The file set (`scripts/site-manifest.sh`) requires it: a build without it, or with any other extra file, fails.
- Link hosts are not enough. An `<a href>` must start with a prefix in `scripts/allowed-links.txt` (images use `scripts/allowed-images.txt`). A prefix matches when the next character is `/`, `?`, `#` or the end, or the prefix itself ends in `/`, so `https://github.com/chiefgyk3d` allows `https://github.com/chiefgyk3d/some-repo` but not `https://github.com/chiefgyk3d-evil`. Any URL in a source (link, image or CSS `url()`) fails if it holds whitespace or a control character anywhere (leading and trailing included), a backslash, a percent-encoded dot, slash or backslash (`%2e`, `%2f`, `%5c`, any case), or a `.` or `..` path segment, and a link also fails if browser normalization (backslash to slash, percent-decoding, dot-segment removal) would change it at all. `mailto:` and `tel:` links stay refused. Every entry must be https and name a host in `allowed-hosts.txt`. Adding a link to a signature means adding its prefix to this file in the same reviewed change.
- Images are stricter than links. An `<img src>` and every CSS `url()` must EQUAL an entry in `scripts/allowed-images.txt` exactly (no query string, fragment or extra path; same normalization rules, https URLs on a host in `allowed-hosts.txt`). The file lists each image the signatures use as one exact URL, so another path on an allowed host is refused. Adding an image to a signature means adding its URL to this file in the same reviewed change. The page CSP `img-src` must name every host in this file.

## Add a person

1. Add the two source files (desktop and mobile) to the repo root.
2. Add one line to `scripts/people.txt`: `slug|Display name|desktop file|mobile file|card text`.
3. Run `bash scripts/check-site.sh`. The smoke check reads the same file.

## Content Security Policy

```
Content-Security-Policy: default-src 'none'; img-src https://raw.githubusercontent.com; style-src 'unsafe-inline'; script-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
```

`style-src 'unsafe-inline'` is needed because the signature is email HTML that styles itself with inline `style` attributes. Scripts stay locked to `'self'`, with no inline script.

`img-src` is `https://raw.githubusercontent.com` only (owner decision, the one-host image policy). Every signature image is served from this repository's raw host: `assets/` and `icons/`, including `icons/jxstdev/` (see `docs/jxstdev-assets.md`). The preview page shows all of them. `scripts/check-site.sh` fails when any built page has an `<img src>` host that is missing from the page CSP `img-src`, so an image can no longer silently show as alt text. Exact image URLs stay limited by `scripts/allowed-images.txt`. JxstDev's copies of the third-party icons are documented in `docs/jxstdev-assets.md`.

A person can be flagged as a light signature with a sixth field `light` in `scripts/people.txt`. Their signature blocks are wrapped in a preview box (background `#D9D9D9`, padding 16px, border radius 8px) on the dark page. The box wraps the `<div id="signature-...">` from outside, so `copy.js` copies only the signature itself.

## Deploy

Handled in a later change.

## Post-deploy smoke check

The `_headers` file has a `/*` rule (CSP and the other security headers) and a `/copy.js` rule with `Cache-Control: no-cache`, so a browser revalidates the script by ETag on every load instead of keeping an old copy for the platform default of four hours. Cloudflare Pages applies every matching rule, so the path rule adds to the `/*` rule; the CSP is only in `/*` and is sent once. `scripts/check-site.sh` requires the `/copy.js` rule.

`scripts/smoke-site.sh <base-url>` (or `SITE_URL`) checks a deployed site. Every page gets exactly one CSP header equal to the `_headers` policy (`SMOKE_HEADERS_FILE`, default `./_headers`), nosniff and only the `/copy.js` script, with no `javascript:` URL or `on*` handler. `/` is 200 HTML with no signature block; `/<slug>/` for each person in `scripts/people.txt` (`SMOKE_PEOPLE_FILE`) is 200 with exactly one desktop and one mobile block, each with one Copy and one Copy HTML code button; `/copy.js` is served as JavaScript with nosniff and a `Cache-Control` containing `no-cache`; an unknown path is 404 with the artifact's CSP and nosniff, and its body is byte for byte the artifact's `404.html` (no signature block, no script). It uses https only (http only for 127.0.0.1 and localhost) and follows no redirects. `bash scripts/test-smoke-site.sh` proves it against a local server.
