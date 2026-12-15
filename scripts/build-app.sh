#!/bin/bash
# Build the universal app and ZIP. Set SIGN_ID for Developer ID distribution.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-0.1.0}"
BUNDLE_ID="${BUNDLE_ID:-io.github.kerbswitch}"
if [[ ! "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "Expected a numeric version like 1.2.3" >&2
  exit 1
fi

ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}" --product KerbSwitch
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/KerbSwitch"
for arch in arm64 x86_64; do
  lipo "$BIN" -verify_arch "$arch"
done

# File providers can add Finder metadata while the bundle is being signed.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/KerbSwitch.app"
rm -rf build/KerbSwitch.app build/AppIcon.iconset
rm -f build/KerbSwitch.zip build/KerbSwitch.dmg build/SHA256SUMS.txt
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset
cp -X "$BIN" "$APP/Contents/MacOS/KerbSwitch"
cp -X Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

for size in 16 32 128 256 512; do
  name="build/AppIcon.iconset/icon_${size}x${size}"
  sips -z "$size" "$size" Resources/AppIcon.png --out "$name.png" >/dev/null
  sips -z "$((size*2))" "$((size*2))" Resources/AppIcon.png --out "$name@2x.png" >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

if [[ "${SIGN_ID:--}" != "-" ]]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" \
    ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$APP"
else
  codesign --force --options runtime --sign - "$APP"
fi
codesign --verify --strict --verbose=2 "$APP"
ditto -c -k --keepParent "$APP" build/KerbSwitch.zip
ditto "$APP" build/KerbSwitch.app
echo "Built build/KerbSwitch.app and build/KerbSwitch.zip ($VERSION)"
