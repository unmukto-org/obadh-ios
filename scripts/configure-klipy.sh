#!/usr/bin/env bash
# Writes the KLIPY app key into the untracked Config/Klipy.local.xcconfig so the
# next build includes GIFs and stickers. The key stays out of Git and out of
# this script's output.
#
#   scripts/configure-klipy.sh                 # reads ~/.config/obadh/klipy-ios-test-key
#   scripts/configure-klipy.sh /path/to/key    # reads another file
#   scripts/configure-klipy.sh --clear         # removes the key; the feature disappears
set -euo pipefail

cd "$(dirname "$0")/.."
target="Config/Klipy.local.xcconfig"

if [[ "${1:-}" == "--clear" ]]; then
  rm -f "$target"
  echo "Removed $target. Builds no longer include GIFs and stickers."
  exit 0
fi

source_file="${1:-$HOME/.config/obadh/klipy-ios-test-key}"
if [[ ! -r "$source_file" ]]; then
  echo "No key file at $source_file." >&2
  echo "Create an iOS platform key in the KLIPY Partner Panel and save it there (chmod 600)." >&2
  exit 1
fi

key="$(tr -d '[:space:]' < "$source_file")"
if [[ ! "$key" =~ ^[A-Za-z0-9_-]{8,128}$ ]]; then
  echo "The file does not look like a KLIPY app key (letters, digits, - and _ only)." >&2
  exit 1
fi

umask 077
printf '// Untracked. Written by scripts/configure-klipy.sh. Never commit.\nOBADH_KLIPY_APP_KEY = %s\n' "$key" > "$target"
echo "Wrote $target (${#key} characters). Regenerate the project and rebuild."
