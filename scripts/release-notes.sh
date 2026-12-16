#!/bin/bash
# Prefer reviewed notes. Keep the changelog but omit GitHub's first-contribution block.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?Expected release tag}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
if [[ -s "docs/releases/$tag.md" ]]; then
  cat "docs/releases/$tag.md"
else
  gh api --method POST "repos/${GH_REPO:?}/releases/generate-notes" -f tag_name="$tag" --jq .body |
    awk '/^## New Contributors[[:space:]]*$/ { skip=1; next }
         /^## / || /^\*\*Full Changelog\*\*/ { skip=0 }
         !skip { print }'
fi
