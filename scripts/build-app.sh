#!/bin/bash
# Build the universal app and ZIP. Set SIGN_ID for Developer ID distribution.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-0.5.0}"
BUNDLE_ID="${BUNDLE_ID:-io.github.kerbswitch}"
commit="${GITHUB_SHA:-$(git rev-parse HEAD)}"
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || { echo "Invalid source commit" >&2; exit 1; }
if [[ ! "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
  echo "Expected a numeric version like 1.2.3" >&2
  exit 1
fi

scripts/prepare-sparkle.sh
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}" --product KerbSwitch
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/KerbSwitch"
for arch in arm64 x86_64; do
  /usr/bin/lipo "$BIN" -verify_arch "$arch"
done

# File providers can add Finder metadata while the bundle is being signed.
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/KerbSwitch.app"
rm -rf build/KerbSwitch.app build/AppIcon.iconset
rm -f build/KerbSwitch.zip build/KerbSwitch.dmg build/SHA256SUMS.txt{,.sig} \
  build/KerbSwitch.cdx.json build/SOURCE_COMMIT.txt build/THIRD_PARTY_LICENSES.txt build/appcast.xml
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/AppIcon.iconset
/usr/bin/ditto --noextattr --norsrc build/sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework \
  "$APP/Contents/Frameworks/Sparkle.framework"
cp -X build/sparkle/LICENSE "$APP/Contents/Resources/Sparkle-LICENSE.txt"
cp -X Resources/revoked-update-keys.json "$APP/Contents/Resources/"
cp -X "$BIN" "$APP/Contents/MacOS/KerbSwitch"
# Remove SwiftPM's build-machine and adjacent-file search paths before signing.
executable="$APP/Contents/MacOS/KerbSwitch"
paths="$(/usr/bin/otool -l "$executable" | awk '/cmd LC_RPATH/{getline; getline; sub(/^ *path /,""); sub(/ \(offset [0-9]+\)$/,""); print}' | sort -u)"
while IFS= read -r path; do
  case "$path" in
    @executable_path/../Frameworks|/usr/lib/swift) ;;
    "") echo "Missing library search paths" >&2; exit 1 ;;
    *) /usr/bin/install_name_tool -delete_rpath "$path" "$executable" ;;
  esac
done <<< "$paths"
cp -X Resources/Info.plist "$APP/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$APP/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace KerbSwitchSourceCommit -string "$commit" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

swift scripts/render-icon.swift
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"

scripts/sign-app.sh "$APP" "${SIGN_ID:--}" "${SIGN_KEYCHAIN:-}"
ditto -c -k --norsrc --noextattr --keepParent "$APP" build/KerbSwitch.zip
ditto "$APP" build/KerbSwitch.app
echo "Built build/KerbSwitch.app and build/KerbSwitch.zip ($VERSION)"
