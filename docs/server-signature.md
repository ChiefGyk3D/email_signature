# Server-side signature (Exchange Online mail flow rule)

`server_signature.html` is a compact copy of `mobile_signature.html` for an Exchange Online mail flow rule. It has no `<style>` block, no media queries and no comments; all CSS is inline. It is under 4800 characters, because the rule's HTML limit is 5000 characters including tags.

## Built from the mobile layout

The rule appends the signature only for mobile and other non-desktop senders, so each server file carries the mobile layout: the bgcolor attributes, the "Sent from Mobile, apologies for any typos" line and the same links, images and text as its mobile file. The server files are hand-built with compact inline styles (no `<style>`, no newlines), because the mobile files are 5000+ characters and the rule limit is 5000. `scripts/test-server-signatures.sh` checks each server file against its mobile file (same hrefs and img srcs in order, same visible text, under 4800 characters).

- `server_signature.html` from `mobile_signature.html`
- `jxstdev_server_signature.html` from `jxstdev_mobile_signature.html`. Its mobile layout has no background, so the server file adds no bgcolor either.

`scripts/make-server-signature.sh MOBILE SERVER` is an optional generator that only strips line breaks and inter-tag whitespace. Today it refuses both mobile files, which are over 4800 after that. Print the rule command for the second person with `scripts/make-rule-command.sh user@example.com jxstdev_server_signature.html`.

Windows Outlook with its own signature turned off gets the server signature like mobile. Leave the phone signature boxes empty.

To make the one-line version for the admin center, paste the file as one line: `tr -d '\n' < server_signature.html | wc -c` shows its length (under 5000), and `tr -d '\n' < server_signature.html | xclip -selection clipboard` puts it on the clipboard (use `pbcopy` on macOS, `clip.exe` on Windows).

## Status: verified and not verified

Verified: the owner reported this setup working on 2026-12-12 (Exchange admin center route, rule enabled, fresh message to a second address).

Not verified: the per-client header strings were not recorded. The Thunderbird and Betterbird exception relies on those clients sending those words in the `User-Agent` header, and on the rule's header condition seeing it.

## Apply it

1. Connect: `Connect-ExchangeOnline`
2. Generate the command (placeholders only, replace the sender yourself):

   ```bash
   scripts/make-rule-command.sh user@example.com
   ```

   It prints, with the HTML escaped for a PowerShell single-quoted string, and exits non-zero if the file is over 4800 characters:

   ```powershell
   New-TransportRule -Name 'Signature' -From 'user@example.com' -ApplyHtmlDisclaimerText '<contents of server_signature.html>' -ApplyHtmlDisclaimerLocation Append -ApplyHtmlDisclaimerFallbackAction Ignore
   ```

3. **A new rule is created disabled.** In Mail flow > Rules, flip the rule's Status toggle to Enabled, or nothing is added.
4. To update the HTML later, run `Set-TransportRule -Identity 'Signature' -ApplyHtmlDisclaimerText '<new HTML>'`.

## Apply it without PowerShell (Exchange admin center)

The working configuration (reported working 2026-12-12):

1. Open `admin.exchange.microsoft.com`, then Mail flow > Rules. Create a new rule, or edit the existing one, named `Signature`.
2. Apply this rule if: The sender is the signing address (your sending address).
3. Do the following: Apply a disclaimer to the message, Append. Text: the contents of `server_signature.html` as one line (one long line is intended: it keeps the HTML under the 5000-character limit). Run `scripts/make-rule-command.sh` only for the PowerShell route; the admin center route pastes the one-line file. Fallback action: Ignore.
4. Except if: choose `The message headers...`, then `matches these text patterns`. Click the blue `Enter text` link at the start of the row and enter the header name `User-Agent`. The row then reads: User-Agent message header matches 'Thunderbird' or 'Betterbird'. Add the patterns `Thunderbird` and `Betterbird`. Save stays disabled until the header name is entered.
5. On the Next page keep the rule mode on Enforce, save, then turn Enabled on.
6. Wait a few minutes and send a fresh message to a second address you control.

Why a header exception and not a body-text one: an exception on text in the body skips replies that quote an old signature, so the signature would vanish on replies. A header exception looks at the sending client instead, so replies still get the signature, while Thunderbird and Betterbird (which add their own signature) are skipped.

Observed 2026-12-12: nothing was added until the rule was enabled, and it worked after that. Whether Test without Policy Tips applies the disclaimer is unconfirmed; use Enforce for the first test (the rule only matches your sender).

## Verified (Microsoft Learn, read 2026-12-10)

- The disclaimer HTML is limited to 5000 characters including tags.
- HTML, inline CSS and IMG tags are supported.
- `-From` scopes the rule to a sender.
- An exception on text in the message (`-ExceptIfSubjectOrBodyContainsWords`) skips matching messages. That also skips replies that quote your old signature, so this setup uses a header exception instead.

## Not verified

- The rule cannot tell mobile from desktop. Turn off client-side signatures (Outlook, mobile apps) or you get two signatures.
- Sent Items probably does not contain the server-added signature, because the rule runs in transit.
- Test it. Image rendering and the card look vary by recipient client.
- Thunderbird behavior depends on whether it sends through the Exchange Online SMTP route. Untested.

## Test before you enforce

Work through this checklist in order. Use a second address you control (for example `test@example.com`) as the recipient.

1. Create the rule, set it to Enforce, and make sure it is Enabled. The rule only matches your own sender address, so enforcing is low risk.
2. Send a test from Outlook mobile to the second address, with the mobile app's own signature box cleared. Confirm the compact signature appears once.
3. Send a test from Thunderbird with the OWL add-on, with Thunderbird's own signature for that account turned off. Confirm the same result.
4. Reply to a test message and confirm the signature appears once, at the bottom below the quoted thread. Older signatures in the quoted text are expected.
5. Look in Sent Items and note whether the signature shows. Microsoft does not document this, so expect that it may not.
6. View the received message in a light-mode client and in a dark-mode client. Confirm the card is readable in both.
7. If any step fails, disable the rule with the Status toggle and note what you saw.

Untested assumptions: how the OWL add-on behaves with this rule, and what Sent Items shows, are both untested assumptions. This checklist is how to confirm them. Record what you see before you enforce.
