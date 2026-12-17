#!/bin/bash
# Prefer reviewed notes. Keep the changelog but omit GitHub's first-contribution block.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?Expected release tag}"
source scripts/release-version.sh
[[ "$tag" == v* ]] && parse_release_version "${tag#v}" || exit 1
if [[ -s "docs/releases/$tag.md" ]]; then
  cat "docs/releases/$tag.md"
else
  if [[ -n "$RELEASE_RC" ]]; then
    printf 'Release candidate %s for KerbScope %s. Download KerbScope.dmg to test this prerelease. Stable installations stay on the stable channel.\n\n' "$RELEASE_RC" "$RELEASE_BASE"
  fi
  gh api --method POST "repos/${GH_REPO:?}/releases/generate-notes" -f tag_name="$tag" --jq .body |
    awk '/^## New Contributors[[:space:]]*$/ { skip=1; next }
         /^## / || /^\*\*Full Changelog\*\*/ { skip=0 }
         !skip { print }'
fi
