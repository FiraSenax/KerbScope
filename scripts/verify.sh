#!/bin/bash
# Inspect exactly what a user would extract or mount, without launching KerbSwitch.
set -euo pipefail
cd "$(dirname "$0")/../build"
case "${1:-}" in
  --notarized|"") ;;
  *) echo "Usage: $0 [--notarized]" >&2; exit 2 ;;
esac

stage="$(mktemp -d)"
volume="$stage/volume"
cleanup() {
  if [[ -d "$volume" ]]; then
    hdiutil detach "$volume" -quiet || return 1
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
ditto -x -k KerbSwitch.zip "$stage"
hdiutil attach -nobrowse -readonly -mountpoint "$volume" -quiet KerbSwitch.dmg
[[ "$(readlink "$volume/Applications")" == /Applications ]]
for file in .DS_Store .VolumeIcon.icns .background.tiff; do
  test -s "$volume/$file"
done
for app in "$stage/KerbSwitch.app" "$volume/KerbSwitch.app"; do
  codesign --verify --strict --verbose=2 "$app"
  plutil -lint "$app/Contents/Info.plist"
  test -s "$app/Contents/Resources/AppIcon.icns"
  for arch in arm64 x86_64; do
    lipo "$app/Contents/MacOS/KerbSwitch" -verify_arch "$arch"
  done
  if [[ "${1:-}" == --notarized ]]; then
    xcrun stapler validate "$app"
  fi
done
diff -qr "$stage/KerbSwitch.app" "$volume/KerbSwitch.app"
if [[ "${1:-}" == --notarized ]]; then
  codesign --verify --verbose=2 KerbSwitch.dmg
  xcrun stapler validate KerbSwitch.dmg
fi
shasum -a 256 KerbSwitch.dmg KerbSwitch.zip > SHA256SUMS.txt
cat SHA256SUMS.txt
