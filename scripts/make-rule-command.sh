#!/usr/bin/env bash
# Print the New-TransportRule command for a server signature file.
# Usage: scripts/make-rule-command.sh [sender [file]]
#   sender default: user@example.com; file default: server_signature.html (relative to the repo root)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
sender="${1:-user@example.com}"
name="${2:-server_signature.html}"
file="$here/$name"
limit=4800
[ -f "$file" ] || {
    echo "error: $file not found" >&2
    exit 1
}
html="$(tr -d '\r\n' <"$file")"
len="${#html}"
if [ "$len" -gt "$limit" ]; then
    echo "error: $name is $len characters, limit is $limit (Exchange allows 5000)" >&2
    exit 1
fi
# PowerShell single-quoted strings: double every single quote.
esc="${html//\'/\'\'}"
echo "# HTML length: $len characters (limit $limit)" >&2
printf "New-TransportRule -Name 'Signature' -From '%s' -ApplyHtmlDisclaimerText '%s' -ApplyHtmlDisclaimerLocation Append -ApplyHtmlDisclaimerFallbackAction Ignore\n" "$sender" "$esc"
