#!/bin/bash
# Build KerbSwitch.app (and a zip) from the Swift package. Needs only the
# Xcode Command Line Tools. Usage: scripts/build-app.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-0.1.0}"
BUNDLE_ID="${BUNDLE_ID:-io.github.kerbswitch}"
APP="build/KerbSwitch.app"

ARCHS=(--arch arm64 --arch x86_64)
if ! swift build -c release "${ARCHS[@]}" 2>/dev/null; then
  echo "Universal build not available, building for $(uname -m) only"
  ARCHS=()
  swift build -c release
fi
BIN="$(swift build -c release ${ARCHS[@]+"${ARCHS[@]}"} --show-bin-path)/KerbSwitch"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/KerbSwitch"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUNDLE_ID__/$BUNDLE_ID/g" \
  Resources/Info.plist > "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

# Ad-hoc signature by default. Set SIGN_ID to a Developer ID identity to sign
# for distribution (hardened runtime + secure timestamp, ready for notarization).
if [[ -n "${SIGN_ID:-}" && "$SIGN_ID" != "-" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
    ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$APP"
else
  codesign --force --options runtime --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"

(cd build && rm -f KerbSwitch.zip && ditto -c -k --keepParent KerbSwitch.app KerbSwitch.zip)
echo "Built $APP and build/KerbSwitch.zip ($VERSION)"
