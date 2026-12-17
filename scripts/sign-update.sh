#!/bin/bash
# Called only on a verified package or a throwaway test fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
key="${SPARKLE_PRIVATE_KEY:?Missing update signing key}"
unset SPARKLE_PRIVATE_KEY
version="${EXPECTED_VERSION:?}"
revision="${GITHUB_SHA:?}"
source scripts/release-version.sh
parse_release_version "$version"
[[ "$revision" =~ ^[0-9a-f]{40}$ ]]
channel=""
if [[ -n "$RELEASE_RC" ]]; then
  channel=$'      <sparkle:channel>rc</sparkle:channel>\n'
fi
signer="$PWD/build/sparkle/bin/sign_update"
sign() { printf '%s' "$key" | "$signer" --ed-key-file - "$@"; }
cd build
shasum -a 256 -c SHA256SUMS.txt
printf '%s\n' "$revision" > SOURCE_COMMIT.txt
cp -X sparkle/LICENSE THIRD_PARTY_LICENSES.txt
signature="$(sign -p KerbScope.zip)"
size="$(/usr/bin/stat -f%z KerbScope.zip)"
cat > appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>KerbScope</title>
    <sparkle:bundleIdentifier>io.github.kerbswitch</sparkle:bundleIdentifier>
    <item>
      <title>KerbScope $version</title>
${channel}      <sparkle:version>$RELEASE_BUILD</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/FiraSenax/KerbScope/releases/download/v$version/KerbScope.zip" length="$size" type="application/octet-stream" sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
XML
sign appcast.xml
sign --verify appcast.xml
sign --verify KerbScope.zip "$signature"
shasum -a 256 KerbScope.dmg KerbScope.zip KerbScope.cdx.json SOURCE_COMMIT.txt THIRD_PARTY_LICENSES.txt appcast.xml > SHA256SUMS.txt
payload="$(mktemp)"
trap 'rm -f "$payload"' EXIT
{ printf 'KerbScope release checksums v1\nv%s\n' "$version"; cat SHA256SUMS.txt; } > "$payload"
sign -p "$payload" > SHA256SUMS.txt.sig
unset key
