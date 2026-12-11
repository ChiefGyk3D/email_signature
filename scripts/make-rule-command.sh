#!/usr/bin/env bash
# Print the New-TransportRule command for server_signature.html.
# Usage: scripts/make-rule-command.sh [sender]   (default sender: user@example.com)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
file="$here/server_signature.html"
sender="${1:-user@example.com}"
limit=4800
[ -f "$file" ] || { echo "error: $file not found" >&2; exit 1; }
html="$(tr -d '\r\n' < "$file")"
len="${#html}"
if [ "$len" -gt "$limit" ]; then
  echo "error: server_signature.html is $len characters, limit is $limit (Exchange allows 5000)" >&2
  exit 1
fi
marker="Moshe aka ChiefGyk3D"
case "$html" in *"$marker"*) ;; *) echo "error: marker text missing from the HTML" >&2; exit 1;; esac
# PowerShell single-quoted strings: double every single quote.
esc="${html//\'/\'\'}"
echo "# HTML length: $len characters (limit $limit)" >&2
printf "New-TransportRule -Name 'Signature' -From '%s' -ApplyHtmlDisclaimerText '%s' -ApplyHtmlDisclaimerLocation Append -ApplyHtmlDisclaimerFallbackAction Ignore -ExceptIfSubjectOrBodyContainsWords '%s'\n" "$sender" "$esc" "$marker"
