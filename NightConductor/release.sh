#!/usr/bin/env bash
# Build → Developer-ID sign → notarize → staple → zip a distributable release.
# One-time setup (see packaging/README.md): a "Developer ID Application" cert,
# and a stored notarytool credential profile (default name: night-conductor).
set -euo pipefail
cd "$(dirname "$0")"

PROFILE="${NOTARY_PROFILE:-night-conductor}"
APP="dist/Night Conductor.app"

# 1. Build + sign with Developer ID + hardened runtime.
./build-app.sh

# 2. Refuse to ship an ad-hoc-signed app (notarization would reject it anyway).
if ! codesign -dvv "$APP" 2>&1 | grep -q "Authority=Developer ID Application"; then
    echo "ERROR: '$APP' is not Developer ID signed." >&2
    echo "Create the cert (packaging/README.md) — 'security find-identity -v -p codesigning'" >&2
    echo "must list a 'Developer ID Application' identity." >&2
    exit 1
fi

VERSION=$(python3 ../packaging/release_manifest.py version --app "$APP")
ZIP="dist/Night-Conductor-$VERSION.zip"

echo "▸ Zipping for notarization…"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

echo "▸ Submitting to Apple notary service (profile: $PROFILE)…"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait

echo "▸ Stapling the ticket…"
xcrun stapler staple "$APP"

echo "▸ Verifying the final signature, ticket and Gatekeeper assessment…"
codesign --verify --deep --strict --verbose=2 "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP" # re-zip the stapled app for distribution

echo "▸ Verifying the exact ZIP and preparing Homebrew metadata…"
python3 ../packaging/release_manifest.py verify --app "$APP" --archive "$ZIP" \
    --cask ../packaging/night-conductor.rb --update-cask
echo ""
echo "✓ Notarized release: $PWD/$ZIP"
echo "  Homebrew metadata prepared in packaging/night-conductor.rb. Nothing has been published."
echo ""
echo "Next:"
echo "  1. gh release create v$VERSION \"$ZIP\" --title \"v$VERSION\" --generate-notes"
echo "  2. Review and commit packaging/night-conductor.rb, then copy it to the tap."
