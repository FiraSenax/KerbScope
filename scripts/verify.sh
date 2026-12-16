#!/bin/bash
# Inspect exactly what a user would extract or mount, without launching KerbScope.
set -euo pipefail
cd "$(dirname "$0")/../build"
check=(python3 -I ../scripts/verify-package.py)
case "${1:-}" in
  --notarized) check+=(--notarized) ;;
  "") ;;
  *) echo "Usage: $0 [--notarized]" >&2; exit 2 ;;
esac

if [[ -e SHA256SUMS.txt.sig ]]; then
  key="$(/usr/bin/plutil -extract SUPublicEDKey raw ../Resources/Info.plist)"
  /usr/bin/swift ../scripts/verify-update.swift "${EXPECTED_VERSION:?Missing release version}" \
    "${GITHUB_SHA:?Missing source revision}" "$key"
fi

stage="$(mktemp -d)"
volume="$stage/volume"
cleanup() {
  if [[ -d "$volume" ]]; then
    hdiutil detach "$volume" -quiet || return 1
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
"${check[@]}" zip KerbScope.zip
ditto -x -k KerbScope.zip "$stage"
"${check[@]}" app "$stage/KerbScope.app"
if [[ "${1:-}" == --notarized ]]; then
  "${check[@]}" dmg KerbScope.dmg
  xcrun stapler validate KerbScope.dmg
fi
hdiutil attach -nobrowse -readonly -mountpoint "$volume" -quiet KerbScope.dmg
"${check[@]}" volume "$volume"
diff --no-dereference -qr "$stage/KerbScope.app" "$volume/KerbScope.app"
if [[ "${1:-}" == --notarized ]]; then
  xcrun stapler validate "$stage/KerbScope.app"
  xcrun stapler validate "$volume/KerbScope.app"
fi
if [[ -e SHA256SUMS.txt.sig ]]; then
  shasum -a 256 -c SHA256SUMS.txt
else
  shasum -a 256 KerbScope.dmg KerbScope.zip > SHA256SUMS.txt
  cat SHA256SUMS.txt
fi
