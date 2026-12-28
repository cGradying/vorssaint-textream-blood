#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 cGradying (AlloyBar personal fork; originally Vorssaint)

# Stores Apple notarization credentials securely inside your Mac's Keychain
# (visible in Keychain Access / macOS Passwords) so `build.sh --notarize` never
# writes secrets to disk, environment files, or Git.
#
# Requirements (Apple enforced):
#   - Paid Apple Developer Program account ($99/year)
#   - "Developer ID Application" certificate installed in your login keychain
#   - App-Specific Password from https://account.apple.com -> Sign-In and Security
set -euo pipefail

PROFILE="${ALLOYBAR_NOTARY_PROFILE:-AlloyBarNotary}"

if ! xcrun --find notarytool >/dev/null 2>&1; then
    echo "✗ xcrun notarytool not found. Install Xcode Command Line Tools or Xcode." >&2
    exit 1
fi

echo "▸ Checking for a Developer ID Application signing identity…"
if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "Developer ID Application"; then
    cat >&2 <<'EOF'
⚠ No "Developer ID Application" certificate found in your keychain yet.
  A free "Apple Development" certificate cannot notarize macOS apps for Gatekeeper.
  Once you enroll in the Apple Developer Program and install your Developer ID Application
  certificate in Keychain Access, re-run this script.
EOF
fi

echo ""
echo "▸ Saving notarization profile '$PROFILE' into macOS Keychain…"
echo "  (Prompts are handled directly by Apple's notarytool — nothing is written to repo files.)"
read -r "APPLE_ID?Apple ID email: "
read -r "TEAM_ID?Apple Developer Team ID (10 characters): "

if [[ -z "$APPLE_ID" || -z "$TEAM_ID" ]]; then
    echo "✗ Apple ID and Team ID are required." >&2
    exit 1
fi

# Interactive prompt stores the App-Specific Password securely in the login Keychain.
xcrun notarytool store-credentials "$PROFILE" \
    --apple-id "$APPLE_ID" \
    --team-id "$TEAM_ID"

echo ""
echo "▸ Verifying stored Keychain profile '$PROFILE'…"
xcrun notarytool history --keychain-profile "$PROFILE" | head -n 10 || true

echo ""
echo "✓ Saved '$PROFILE' in macOS Keychain. Run notarized builds with:"
echo "    ALLOYBAR_NOTARY_PROFILE=\"$PROFILE\" ./build.sh --install --notarize"
