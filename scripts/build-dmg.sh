#!/bin/bash
# Package the exact app in the ZIP, including any stapled ticket.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
case "${1:-}" in
  ""|--prepare)
    if [[ ! -x build/dmg-env/bin/dmgbuild ]]; then
      python3 -m venv build/dmg-env
    fi
    build/dmg-env/bin/python -m pip install --disable-pip-version-check --require-hashes \
      --only-binary=:all: -r Resources/Installer/requirements.txt
    swift scripts/render-installer.swift
    if [[ "${1:-}" == --prepare ]]; then exit 0; fi
    ;;
  --prepared) ;;
  *) echo "Usage: $0 [--prepare|--prepared]" >&2; exit 2 ;;
esac

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
DMG="KerbSwitch.dmg"
rm -f "build/$DMG" build/SHA256SUMS.txt{,.sig} build/KerbSwitch.cdx.json \
  build/SOURCE_COMMIT.txt build/THIRD_PARTY_LICENSES.txt build/appcast.xml

cp -X build/Installer.png build/Installer@2x.png "$STAGE/"
ditto -x -k build/KerbSwitch.zip "$STAGE"
cd "$STAGE"
/usr/bin/codesign --verify --strict KerbSwitch.app
"$ROOT/build/dmg-env/bin/dmgbuild" -s "$ROOT/Resources/Installer/dmg.json" KerbSwitch "$DMG"
hdiutil verify "$DMG"

if [[ "${SIGN_ID:--}" != "-" ]]; then
  bundle_id="$(plutil -extract CFBundleIdentifier raw KerbSwitch.app/Contents/Info.plist)"
  /usr/bin/codesign --force --timestamp --identifier "$bundle_id.dmg" --sign "$SIGN_ID" \
    ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} "$DMG"
  /usr/bin/codesign --verify --verbose=2 "$DMG"
fi
mv "$DMG" "$ROOT/build/"
echo "Built build/$DMG"
