# Responsive Email Signature Template

A responsive, dark-card email signature template in HTML for personal branding. Images are hosted from this repository, so they go live once changes are merged to `main`. It covers 11 social platforms and scales for desktop and mobile displays.

![Email Signature Example](example.png)

## Table of Contents
- [Features](#features)
- [Installation](#installation)
- [Usage](#usage)
- [Using the signatures](#using-the-signatures)
- [Customization](#customization)
- [Adding New Social Links](#adding-new-social-links)
- [Files Included](#files-included)
- [License](#license)

---

## Features

- **Server-side variant**: `server_signature.html` is a compact copy for an Exchange Online mail flow rule (5000 character limit); see [docs/server-signature.md](docs/server-signature.md)
- **Two versions**: Desktop (`signature.html`) and Mobile (`mobile_signature.html`) with device-specific messaging
- **Dark card**: `#0F0F0F` background with a 4px amber (`#FBB03B`) left border and `#202020` dividers, so it reads the same in light and dark mail clients
- **11 social platforms in one row**: Twitch, YouTube, Kick, Mastodon, Bluesky, TikTok, Instagram, Threads, Discord, Matrix, GitHub (Pixelfed removed until it is live)
- **Amber PNG icons**: Simple Icons glyphs (CC0) rendered to 48x48 PNG and shown at 24x24, hosted in `icons/amber/`
- **Mascot**: Renegade Tux hosted in `assets/` (unmodified 512px original plus a 160px resize), shown at 80px (60px on mobile)
- **Two buttons**: "More Ways to Connect" and "Collaboration Info"
- **Email-safe markup**: table layout, inline CSS, PNG images with width, height and alt text, no SVG, no JavaScript, no web-font dependency (Jost, Helvetica Neue, Arial stack)
- **Responsive**: a small media query adjusts sizing at 480px and below

---

## Installation

1. Clone this repository or download the HTML files directly:
   ```bash
   git clone https://github.com/ChiefGyk3D/email_signature.git
   ```

2. Open either `signature.html` (desktop) or `mobile_signature.html` (mobile) in any code editor.

---

## Usage

### For Desktop Email Clients:
1. Open `signature.html` in a browser or code editor
2. Select all code (Ctrl+A / Cmd+A)
3. Copy the HTML code
4. Go to your email client's signature settings
5. Paste into the HTML signature editor
6. Save and test by sending yourself an email

### For Mobile Email Clients:
1. Use `mobile_signature.html` which includes "Sent from Mobile, apologies for any typos" message
2. Follow the same steps as desktop version

> **Note**: Some email clients (Gmail, Outlook) may strip certain CSS. Always test your signature after installation.

---

## Using the signatures

- **Mobile and Windows senders (Exchange rule):** an Exchange Online mail flow rule appends the compact `server_signature.html` to mail sent from your address. Windows Outlook with its own signature turned off gets it like mobile; leave the phone signature boxes empty. Outlook mobile's signature field is plain text (community reports; Microsoft documents no rich text there), so the server rule is used instead. Setup: [docs/server-signature.md](docs/server-signature.md).
- **Thunderbird and Betterbird:** open Account Settings, pick the identity (for example user@example.com), go to Signature text, tick Use HTML, and paste the HTML from the copy page's Copy HTML code button. These steps follow Mozilla's Signatures support page. The Exchange rule skips these clients so you do not get two signatures.

---

## Customization

### Mascot
Replace the image URL (keep explicit width and height):
```html
<img src="https://your-host.example/your-mascot-160.png" alt="Your mascot" width="80" height="80" style="display: block; border: 0;" />
```

### Personal Text
Update the greeting, name and tagline in the three `<p>` tags of the right-hand cell; the fourth `<p>` holds the bold amber website link under the tagline.

### Social Links
Each icon is an `<a>` wrapping a 24x24 `<img>`. Update the `href` to your profile:
```html
<a href="https://youtube.com/@yourhandle"><img src="https://raw.githubusercontent.com/ChiefGyk3D/email_signature/main/icons/amber/youtube.png" alt="YouTube" width="24" height="24" /></a>
```

### Buttons
Edit the `href` and label of the two amber button links.

## Adding New Social Links

1. Get a CC0 glyph from [Simple Icons](https://simpleicons.org).
2. Set its fill to `#FBB03B` and render a 48x48 PNG with a transparent background.
3. Put it in `icons/amber/`, then add an `<a><img width="24" height="24"></a>` to the icon row (keep the order consistent).

---

## Files Included

- `signature.html` - Desktop email signature
- `mobile_signature.html` - Mobile email signature with "Sent from Mobile" message
- `server_signature.html` - Compact copy for an Exchange Online mail flow rule (see `docs/server-signature.md`)
- `icons/amber/` - Amber 48x48 PNG icons for the 11 platforms (the older `icons/*.png` files are kept)
- `assets/` - Renegade Tux mascot (512px original, 160px resize)
- `example.png` - Older screenshot of the previous design
- `LICENSE` - MIT License
- `README.md` - This file

---

## License

This project is licensed under the MIT License – see the [LICENSE](LICENSE) file for details.

---

## Contributing

Feel free to fork this repository and submit pull requests to add features, improve compatibility, or include additional customization options.

Happy branding!
