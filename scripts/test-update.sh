#!/bin/bash
# Exercise the release scripts with a throwaway key. No app, keychain or network access.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/scripts" "$stage/build"
cp scripts/{sign-update,release-version}.sh "$stage/scripts/"
ln -s "$PWD/build/sparkle" "$stage/build/sparkle"
swift -F "$PWD/build/sparkle/Sparkle.xcframework/macos-arm64_x86_64" -framework Sparkle -e '
import Sparkle
let comparator = SUStandardVersionComparator()
let versions = ["1.2.2", "1.2.3fc1", "1.2.3fc2", "1.2.3fc10", "1.2.3fc255", "1.2.3", "1.2.4fc1"]
for (earlier, later) in zip(versions, versions.dropFirst()) {
    precondition(comparator.compareVersion(earlier, toVersion: later) == .orderedAscending)
    precondition(comparator.compareVersion(later, toVersion: earlier) == .orderedDescending)
}
'
swiftc scripts/verify-update.swift -o "$stage/verify"
cd "$stage"
export GITHUB_SHA=1234567890123456789012345678901234567890
printf 'zip fixture' > build/KerbScope.zip
printf 'dmg fixture' > build/KerbScope.dmg
printf '{}' > build/KerbScope.cdx.json
pair="$(swift -e '
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
print(key.publicKey.rawRepresentation.base64EncodedString(), key.rawRepresentation.base64EncodedString())
')"
public="${pair%% *}"
cd build
sign_fixture() {
  shasum -a 256 KerbScope.dmg KerbScope.zip > SHA256SUMS.txt
  EXPECTED_VERSION="$1" SPARKLE_PRIVATE_KEY="${pair#* }" ../scripts/sign-update.sh
}
verify() { ../verify "$1" "$2" "$public"; }
reject() {
  if verify "$1" "$2" > rejection.log 2>&1; then
    echo "Expected the altered release to be rejected." >&2
    exit 1
  fi
  if [[ -n "${3:-}" ]]; then
    grep -Fq "$3" rejection.log || { cat rejection.log >&2; exit 1; }
  fi
}
# Re-sign the edited XML and manifest so tests also exercise metadata checks.
sign() { printf '%s' "${pair#* }" | sparkle/bin/sign_update --ed-key-file - "$@"; }
reject_edited_feed() {
  sed -e "$2" appcast.xml > edited.xml
  mv edited.xml appcast.xml
  sign appcast.xml
  shasum -a 256 KerbScope.dmg KerbScope.zip KerbScope.cdx.json SOURCE_COMMIT.txt THIRD_PARTY_LICENSES.txt appcast.xml > SHA256SUMS.txt
  { printf 'KerbScope release checksums v1\nv%s\n' "$1"; cat SHA256SUMS.txt; } > payload
  sign -p payload > SHA256SUMS.txt.sig
  reject "$1" "$GITHUB_SHA" "$3"
}
for version in 1.2.3 1.2.3-rc.1 1.2.3-rc.255; do
  sign_fixture "$version"
  verify "$version" "$GITHUB_SHA"
  reject 1.2.4 "$GITHUB_SHA"
  reject 1.2.3-rc.2 "$GITHUB_SHA"
  reject "$version" 0123456789012345678901234567890123456789
  for file in KerbScope.zip appcast.xml KerbScope.cdx.json SHA256SUMS.txt SHA256SUMS.txt.sig; do
    cp "$file" "$file.good"
    printf x >> "$file"
    reject "$version" "$GITHUB_SHA"
    mv "$file.good" "$file"
  done
  if [[ "$version" == 1.2.3 ]]; then
    reject 1.2.3-rc.1 "$GITHUB_SHA"
    reject_edited_feed "$version" 's|<item>|<item><sparkle:channel>rc</sparkle:channel>|' 'Stable release has a channel'
  else
    reject 1.2.3 "$GITHUB_SHA"
    reject_edited_feed "$version" '/<sparkle:channel>/d' 'incorrect release candidate channel'
  fi
done
sign_fixture 1.2.3-rc.1
reject_edited_feed 1.2.3-rc.1 's|1\.2\.3fc1|1.2.3|' 'Wrong appcast identifier, version'
sign_fixture 1.2.3-rc.1
reject_edited_feed 1.2.3-rc.1 's|v1\.2\.3-rc\.1/|v1.2.3/|' 'Invalid archive reference'
reject 18446744073709551616.0.0 "$GITHUB_SHA" 'Invalid release data'
unset pair
