#!/bin/bash
# SwiftPM checks the archive against the SHA-256 pin in Package.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
swift package resolve
sdks=(.build/artifacts/*/Sparkle)
[[ ${#sdks[@]} == 1 && -x "${sdks[0]}/bin/sign_update" ]] || {
  echo "Expected exactly one Sparkle distribution." >&2
  exit 1
}
mkdir -p build
rm -rf build/sparkle
/usr/bin/ditto --noextattr --norsrc "${sdks[0]}" build/sparkle
