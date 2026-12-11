# Server-side signature (Exchange Online mail flow rule)

`server_signature.html` is a compact copy of `signature.html` for an Exchange Online mail flow rule. It has no `<style>` block, no media queries, no comments and no mobile line; all CSS is inline. It is under 4800 characters, because the rule's HTML limit is 5000 characters including tags.

The unique marker text is the visible name line `Moshe aka ChiefGyk3D`. The rule uses it to skip messages that already carry the signature, so do not repeat that text anywhere else in your mail.

## Apply it

1. Connect: `Connect-ExchangeOnline`
2. Generate the command (placeholders only, replace the sender yourself):

   ```bash
   scripts/make-rule-command.sh user@example.com
   ```

   It prints, with the HTML escaped for a PowerShell single-quoted string, and exits non-zero if the file is over 4800 characters:

   ```powershell
   New-TransportRule -Name 'Signature' -From 'user@example.com' -ApplyHtmlDisclaimerText '<contents of server_signature.html>' -ApplyHtmlDisclaimerLocation Append -ApplyHtmlDisclaimerFallbackAction Ignore -ExceptIfSubjectOrBodyContainsWords 'Moshe aka ChiefGyk3D'
   ```

3. Test first: in the admin portal open Mail flow > Rules, edit the rule (Apply disclaimers), set Rule mode to Test without Policy Tips, send yourself mail, and check it. Then switch the rule to Enforce.
4. To update the HTML later, run `Set-TransportRule -Identity 'Signature' -ApplyHtmlDisclaimerText '<new HTML>'`.

## Verified (Microsoft Learn, read 2026-12-10)

- The disclaimer HTML is limited to 5000 characters including tags.
- HTML, inline CSS and IMG tags are supported.
- `-From` scopes the rule to a sender.
- An exception on unique text in the message (`-ExceptIfSubjectOrBodyContainsWords`) prevents a double signature.

## Not verified

- The rule cannot tell mobile from desktop. Turn off client-side signatures (Outlook, mobile apps) or you get two signatures.
- Sent Items probably does not contain the server-added signature, because the rule runs in transit.
- Test it. Image rendering and the card look vary by recipient client.
- Thunderbird behavior depends on whether it sends through the Exchange Online SMTP route. Untested.
