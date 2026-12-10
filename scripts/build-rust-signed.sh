#!/usr/bin/env bash
# Builds the Rust app signed with YOUR Apple developer identity instead of an ad-hoc signature.
#
# Why: macOS remembers permissions (Accessibility, Screen Recording) by the app's code signature. An ad-hoc signature is
# different on every build, so a permission you gave an earlier build never matches the new one even though System
# Settings still shows it switched on. A real certificate gives a signature that stays the same from build to build.
#
# Usage: scripts/build-rust-signed.sh <team id>        (or set KOKO_TEAM_ID)
# Needs an "Apple Development" or "Developer ID Application" certificate for that team in your keychain (Xcode creates
# one when you sign in under Settings → Accounts). Local use only: it is not notarized, so it is not for giving to others.
set -euo pipefail
TEAM="${1:-${KOKO_TEAM_ID:-}}"
[ -n "$TEAM" ] || { echo "Give your Apple team id: scripts/build-rust-signed.sh ABCDE12345" >&2; exit 2; }
cd "$(dirname "$0")/.."

# the certificate whose organizational unit is the team id
ID=""
while read -r hash name; do
  ou=$(security find-certificate -c "$name" -p 2>/dev/null | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | awk -F'= ' '/organizationalUnitName/{print $2}')
  if [ "$ou" = "$TEAM" ]; then ID="$hash"; break; fi
done < <(security find-identity -v -p codesigning | sed -n 's/^ *[0-9]*) \([A-F0-9]*\) "\(.*\)"$/\1 \2/p' | grep -E "Developer ID Application|Apple Development")
[ -n "$ID" ] || { echo "No valid code-signing certificate for team $TEAM in your keychain." >&2; exit 1; }
echo "Signing with certificate $ID"

export APPLE_SIGNING_IDENTITY="$ID"
cd rust-app-rewrite
cargo tauri build --bundles app
APP=src-tauri/target/release/bundle/macos/Koko.app
codesign --verify --deep --strict "$APP" && echo "Signature is valid."
codesign -dr - "$APP" 2>&1 | tail -1
