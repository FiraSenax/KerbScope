#!/bin/bash
# Only publish an artifact matching the signing job and the current protected ref.
set -euo pipefail
source scripts/release-version.sh
tag="${GITHUB_REF_NAME:?}"
[[ "${GITHUB_EVENT_NAME:?}" == push && "${GITHUB_REF:?}" == "refs/tags/$tag" && "$tag" == v* ]] || exit 1
parse_release_version "${tag#v}" || exit 1
(
  cd dist
  test "${MANIFEST_SHA:?}" = "$(sha256sum SHA256SUMS.txt SHA256SUMS.txt.sig | sha256sum | cut -d ' ' -f1)"
  test "$(cat SOURCE_COMMIT.txt)" = "${GITHUB_SHA:?}"
  sha256sum --strict --check SHA256SUMS.txt
)
notes="${RUNNER_TEMP:?}/notes.md"
scripts/release-notes.sh "$tag" > "$notes"
test -s "$notes"
options=(--verify-tag --notes-file "$notes" --title "KerbScope ${tag#v}")
if [[ -n "$RELEASE_RC" ]]; then
  options+=(--prerelease --latest=false)
fi
scripts/check-release-ref.sh
gh release create "$tag" "${options[@]}" dist/KerbScope.dmg dist/KerbScope.zip \
  dist/KerbScope.cdx.json dist/SOURCE_COMMIT.txt dist/THIRD_PARTY_LICENSES.txt \
  dist/appcast.xml dist/SHA256SUMS.txt dist/SHA256SUMS.txt.sig
