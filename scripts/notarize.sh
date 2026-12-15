#!/bin/bash
# Notarize one distribution at a time. Run "app" before building the DMG.
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-app}" in
  app) archive=KerbSwitch.zip; target=KerbSwitch.app ;;
  dmg) archive=KerbSwitch.dmg; target=KerbSwitch.dmg ;;
  *) echo "Usage: $0 [app|dmg]" >&2; exit 2 ;;
esac
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  auth=(--keychain-profile "$NOTARY_PROFILE")
else
  auth=(--apple-id "${APPLE_ID:?}" --team-id "${APPLE_TEAM_ID:?}" --password "${APPLE_APP_PASSWORD:?}")
fi

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp -X "build/$archive" "$stage/"
if [[ "$target" == *.app ]]; then
  ditto -x -k "$stage/$archive" "$stage"
fi
codesign --verify --strict "$stage/$target"
if ! codesign --display --verbose=2 "$stage/$target" 2>&1 | grep '^Authority=Developer ID Application:'; then
  echo "Sign $target with a Developer ID Application certificate before notarizing." >&2
  exit 1
fi

echo "Submitting $archive to Apple"
result="$stage/result.json"
if ! xcrun notarytool submit "$stage/$archive" "${auth[@]}" --wait --timeout 30m \
    --output-format json > "$result" ||
    [[ "$(plutil -extract status raw "$result")" != "Accepted" ]]; then
  cat "$result" >&2
  if id="$(plutil -extract id raw "$result" 2>/dev/null)"; then
    xcrun notarytool log "$id" "${auth[@]}" >&2 || true
  fi
  exit 1
fi
cat "$result"
xcrun stapler staple "$stage/$target"
xcrun stapler validate "$stage/$target"
if [[ "$target" == *.app ]]; then
  spctl --assess --type execute --verbose=4 "$stage/$target"
  # A ZIP can't be stapled. Rebuild it with the stapled app inside.
  rm "$stage/$archive"
  ditto -c -k --keepParent "$stage/$target" "$stage/$archive"
  ditto "$stage/$target" "build/$target"
  rm -f build/KerbSwitch.dmg
else
  spctl --assess --type open --context context:primary-signature --verbose=4 "$stage/$target"
fi
rm -f build/SHA256SUMS.txt
mv -f "$stage/$archive" "build/$archive"
echo "Notarized and stapled $target"
