#!/bin/bash
# Exercise the release scripts with a throwaway key. No app, keychain or network access.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/scripts" "$stage/build"
cp scripts/sign-update.sh "$stage/scripts/"
ln -s "$PWD/build/sparkle" "$stage/build/sparkle"
swiftc scripts/verify-update.swift -o "$stage/verify"
cd "$stage"
export EXPECTED_VERSION=1.2.3 GITHUB_SHA=1234567890123456789012345678901234567890
printf 'zip fixture' > build/KerbSwitch.zip
printf 'dmg fixture' > build/KerbSwitch.dmg
printf '{}' > build/KerbSwitch.cdx.json
(cd build && shasum -a 256 KerbSwitch.dmg KerbSwitch.zip > SHA256SUMS.txt)
pair="$(swift -e '
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString(), key.rawRepresentation.base64EncodedString())
')"
public="${pair%% *}"
SPARKLE_PRIVATE_KEY="${pair#* }" scripts/sign-update.sh
unset pair
cd build
verify() { ../verify "$1" "$2" "$public"; }
reject() {
  if verify "$1" "$2" >/dev/null 2>&1; then
    echo "Expected the altered release to be rejected." >&2
    exit 1
  fi
}
verify "$EXPECTED_VERSION" "$GITHUB_SHA"
reject 1.2.4 "$GITHUB_SHA"
reject "$EXPECTED_VERSION" 0123456789012345678901234567890123456789
for file in KerbSwitch.zip appcast.xml KerbSwitch.cdx.json SHA256SUMS.txt SHA256SUMS.txt.sig; do
  cp "$file" "$file.good"
  printf x >> "$file"
  reject "$EXPECTED_VERSION" "$GITHUB_SHA"
  mv "$file.good" "$file"
done
verify "$EXPECTED_VERSION" "$GITHUB_SHA"
