#!/bin/bash
# Notarize and staple build/KerbSwitch.app, then rebuild build/KerbSwitch.zip.
# Needs APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD (app-specific password).
set -euo pipefail
cd "$(dirname "$0")/.."
: "${APPLE_ID:?}" "${APPLE_TEAM_ID:?}" "${APPLE_APP_PASSWORD:?}"

APP="build/KerbSwitch.app"
SUBMIT="build/KerbSwitch-notarize.zip"
ditto -c -k --keepParent "$APP" "$SUBMIT"
xcrun notarytool submit "$SUBMIT" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
  --password "$APPLE_APP_PASSWORD" --wait --timeout 30m
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
rm -f "$SUBMIT" build/KerbSwitch.zip
(cd build && ditto -c -k --keepParent KerbSwitch.app KerbSwitch.zip)
echo "Notarized and stapled $APP"
