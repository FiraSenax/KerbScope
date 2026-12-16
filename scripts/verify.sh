#!/bin/bash
# Inspect exactly what a user would extract or mount, without launching KerbSwitch.
set -euo pipefail
cd "$(dirname "$0")/../build"
check=(python3 -I ../scripts/verify-package.py)
case "${1:-}" in
  --notarized) check+=(--notarized) ;;
  "") ;;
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
"${check[@]}" zip KerbSwitch.zip
ditto -x -k KerbSwitch.zip "$stage"
"${check[@]}" app "$stage/KerbSwitch.app"
if [[ "${1:-}" == --notarized ]]; then
  "${check[@]}" dmg KerbSwitch.dmg
  xcrun stapler validate KerbSwitch.dmg
fi
hdiutil attach -nobrowse -readonly -mountpoint "$volume" -quiet KerbSwitch.dmg
"${check[@]}" volume "$volume"
diff -qr "$stage/KerbSwitch.app" "$volume/KerbSwitch.app"
if [[ "${1:-}" == --notarized ]]; then
  xcrun stapler validate "$stage/KerbSwitch.app"
  xcrun stapler validate "$volume/KerbSwitch.app"
fi
shasum -a 256 KerbSwitch.dmg KerbSwitch.zip > SHA256SUMS.txt
cat SHA256SUMS.txt
