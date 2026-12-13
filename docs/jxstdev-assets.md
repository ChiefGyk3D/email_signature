# JxstDev image assets

JxstDev's signatures used to load their icons and avatar from other hosts. The page CSP allows `img-src https://raw.githubusercontent.com` only, so those images showed as alt text on the preview page. Each image is now stored in this repo and the signatures point at the raw URL on `main`. Downloaded 2026-12-12 with `curl` over https; each file was checked as a PNG.

The files under `icons/jxstdev/` are third-party icons from icons8 (img.icons8.com). The owner should confirm the icons8 license and attribution terms before keeping them in the repo.

The avatar came from cdn.masto.host. The upstream file was 137263 bytes, over the 100 KB target. A lossless `optipng -o4` pass brought it to 109685 bytes, still over 100 KB; the stored file is that optimized copy (same pixels). The sha256 below is of the stored file.

| File | Source URL | sha256 | Bytes |
| --- | --- | --- | --- |
| `assets/jxstdev-avatar.png` | https://cdn.masto.host/socialchiefgyk3dcom/accounts/avatars/109/268/597/379/110/484/original/2a1dbefce11b4c4d.png | `7bc0d0cbabcd5bdc3dd1e933b336d824033a5b8d7f47511c8b74c43e409d2e91` | 109685 |
| `icons/jxstdev/discord-20.png` | https://img.icons8.com/color/20/000000/discord-logo.png | `c10f14d12533c33c8d49d3969f53fc53ec22c9901de5f7121bded46bc4b64867` | 472 |
| `icons/jxstdev/tiktok-20.png` | https://img.icons8.com/color/20/000000/tiktok.png | `9cbc90031cfa8464e56b894a4ab0f6189592b5e2d1ba421b25dd54fd4cd97034` | 461 |
| `icons/jxstdev/twitch-20.png` | https://img.icons8.com/color/20/000000/twitch.png | `70a2af5c4a79ec9956721db840d137b11eacb50626f8abb94c074012b76cf4ef` | 397 |
| `icons/jxstdev/youtube-20.png` | https://img.icons8.com/color/20/000000/youtube-play.png | `4af51dff943f32d08893b2f46af653cb8007b80894b48de85ef8ef4f98a02590` | 316 |
| `icons/jxstdev/matrix-20.png` | https://img.icons8.com/color/20/matrix-logo.png | `5b15299e0416108825ccf0f05536559cecdcdf93a32028d48a5c83003051f3fb` | 261 |
| `icons/jxstdev/discord-24.png` | https://img.icons8.com/color/24/000000/discord-logo.png | `a3cce62be734ed6328e72e2c1c783cd475129cc7f62ca4587b0b5d3781f6f2b7` | 517 |
| `icons/jxstdev/tiktok-24.png` | https://img.icons8.com/color/24/000000/tiktok.png | `ebe8e052db97abbcb6f19ca94a3aeadbb7a2371080d94129b23e250980ce1a0c` | 519 |
| `icons/jxstdev/twitch-24.png` | https://img.icons8.com/color/24/000000/twitch.png | `932809842ada77a10374169f5b5d7fbc5f362a6464b38f916e0047868689d3e6` | 324 |
| `icons/jxstdev/youtube-24.png` | https://img.icons8.com/color/24/000000/youtube-play.png | `0fbbb767ba29b8414a857595df368d637d27b3a580b1a7fded105c7f25a3b8dd` | 363 |
| `icons/jxstdev/matrix-24.png` | https://img.icons8.com/color/24/matrix-logo.png | `2f82c3c14d2e3e1b88cfc42914610bb3d57c59109596127f03681f9a7fd6080b` | 243 |
| `icons/jxstdev/mastodon-20.png` | https://img.icons8.com/external-tal-revivo-color-tal-revivo/20/external-mastodon-is-an-online-self-hosted-social-media-and-social-networking-service-logo-color-tal-revivo.png | `3f5c694ffc834ab1bad6c68120ccd80a131c79ff3651d50f7f31f6be97070d29` | 627 |
| `icons/jxstdev/mastodon-24.png` | https://img.icons8.com/external-tal-revivo-color-tal-revivo/24/external-mastodon-is-an-online-self-hosted-social-media-and-social-networking-service-logo-color-tal-revivo.png | `35196467041729c551ae47a6d3afbee4e3c8b8060f3a1047d3e7efe1cc3bc6d0` | 709 |
| `icons/jxstdev/bluesky-20.png` | https://img.icons8.com/fluency/20/bluesky.png | `8d147e31a5f703ccab95498002b82976bc330a60dd51693363dc84228abee144` | 534 |
| `icons/jxstdev/bluesky-24.png` | https://img.icons8.com/fluency/24/bluesky.png | `8cf43267d8c608317325967430cfbdbede54836edab71952caf30747e5aee26f` | 630 |
| `icons/jxstdev/github-20.png` | https://img.icons8.com/material-outlined/20/000000/github.png | `ad3be83e057b5fc928dea49cc87468a692c7edddab2ac27cc79a9af590651849` | 387 |
| `icons/jxstdev/github-24.png` | https://img.icons8.com/material-outlined/24/000000/github.png | `ed83fd6d2449ce579bc308ee299f8dda2c07862e8d44871f0a01fcafe9a96647` | 437 |
| `icons/jxstdev/threads-20.png` | https://img.icons8.com/pulsar-line/20/threads.png | `4a8ef38817a8d6e57b1c8e4392531995c65a94134f68e58b322327087400918c` | 404 |
| `icons/jxstdev/threads-24.png` | https://img.icons8.com/pulsar-line/24/threads.png | `fd4d954cc116833e25112c56c4f291c2fba232118ccab5cc951735dbd5ce42a0` | 485 |
