# Signature overhaul: dark card (short design)

## Intent
Bring the desktop and mobile signatures in line with the ChiefGyk3D brand: dark-only, amber accent, official mascot, one consistent icon set.

## Goals
- Self-contained dark card (#0F0F0F, charcoal #202020 accents, amber #FBB03B rule) that reads the same in light and dark mail clients.
- Official Renegade Tux (color derivative) on the left, hosted from this repo, not a third-party CDN.
- "Happy Hacking," + name, then the approved tagline.
- One icon row, uniform amber glyphs (Simple Icons, CC0, rendered to PNG), in the approved outro order: Twitch, YouTube, Kick, Mastodon, Bluesky, TikTok, Instagram, Threads, Discord, Matrix, GitHub.
- Two amber button-style links: More Ways to Connect, Collaboration Info.
- Desktop and mobile variants kept; mobile keeps its "sent from mobile" line.

## Non-goals
- No wordmark banner (needs the Cyber City file). No light variant. Pixelfed dropped until live.
- The `jxstdev_*` signatures are untouched.

## Constraints
- Email-safe: table layout, inline CSS, PNG images with width/height and alt text, no SVG, no web-font dependence (Jost/Arial stack).
- Mascot art unmodified, never distorted. Public repo: no brand-doc detail in commits or README.

## Approaches considered
1. Dark card (chosen). 2. Wordmark banner on top (later, needs asset). 3. No-background accent only (breaks dark mode).

## Builder's calls
Icon PNGs rendered at 2x (48px shown at 24px) for sharp display; README and index.html preview updated to match.
