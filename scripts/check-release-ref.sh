#!/bin/bash
# Called before granting the signing job, before accessing keys and before publishing.
set -euo pipefail

fail() { echo "::error::$1" >&2; exit 1; }
sha="$(git rev-parse HEAD)"
[[ "$sha" == "${GITHUB_SHA:?}" ]] || fail "Checkout differs from the workflow commit."
api="repos/${GITHUB_REPOSITORY:?}/git"
main="$(gh api "$api/ref/heads/main" --jq '.object.sha')"
[[ "$sha" == "$main" ]] || fail "Signing requires the current commit on main."

case "${GITHUB_EVENT_NAME:?}:${GITHUB_REF:?}" in
  workflow_dispatch:refs/heads/main) exit 0 ;;
  push:refs/tags/v*)
    tag="${GITHUB_REF#refs/tags/}"
    source "${BASH_SOURCE[0]%/*}/release-version.sh"
    parse_release_version "${tag#v}" || fail "Invalid release tag."
    # Resolve a lightweight or annotated tag without a branch-name fallback.
    object="$(gh api "$api/ref/tags/$tag" --jq '.object | .type + " " + .sha')"
    if [[ "$object" =~ ^tag\ ([a-f0-9]{40})$ ]]; then
      object="$(gh api "$api/tags/${BASH_REMATCH[1]}" --jq '.object | .type + " " + .sha')"
    fi
    [[ "$object" == "commit $sha" ]] || fail "Release tag no longer matches the tested commit."
    ;;
  *) fail "Use a release tag or run a signed rehearsal from main." ;;
esac
