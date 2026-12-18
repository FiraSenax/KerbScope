# Build and test KerbScope

Use Xcode 16 or newer for Swift Testing. To build the DMG, use macOS 15 or
newer with Python 3.11+ on your PATH. The packaging script installs pinned
Python wheels into `build/dmg-env` and runs without Finder automation.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
python3 -I scripts/test-release.py
python3 -I scripts/test-sbom.py
scripts/build-app.sh 0.7.1
scripts/test-update.sh
scripts/build-dmg.sh
scripts/verify.sh
```

Local test builds use ad hoc signing without hardened runtime on the host
executable because they lack a signing team. Developer ID builds require
hardened runtime throughout. The scripts generate a universal
binary, the icon set, a Retina disk image and a ZIP. Verification mounts the
image read-only, checks the Applications link and both architectures, compares
both copies of the app and writes `build/SHA256SUMS.txt`. It never launches
KerbScope. A cloud sync service may add Finder metadata
to the loose `build/KerbScope.app` after signing.

## Distribution builds

For a local signed build, use a Developer ID Application identity and an
existing [notarytool profile](https://developer.apple.com/documentation/technotes/tn3147-migrating-to-the-latest-notarization-tool).
Set `SIGN_ID`, `NOTARY_PROFILE`, `APPLE_TEAM_ID` and `EXPECTED_VERSION` in your
local shell. The first submission covers the app in the ZIP. The second covers
the disk image containing that same stapled app.

```bash
scripts/build-app.sh "$EXPECTED_VERSION"
scripts/notarize.sh app
scripts/build-dmg.sh
scripts/notarize.sh dmg
scripts/verify.sh --notarized
```

See [Release security](release-security.md) for the automated workflow,
signed rehearsals and verification of published downloads.
