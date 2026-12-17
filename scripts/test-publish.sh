#!/bin/bash
# Exercise the exact publication command offline with isolated git and gh fixtures.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage"/{bin,scripts,docs/releases,dist}
cp scripts/{release-version,check-release-ref,release-notes,publish-release}.sh "$stage/scripts/"
cd "$stage"
export RUNNER_TEMP="$stage" GITHUB_REPOSITORY=test/repo GITHUB_EVENT_NAME=push
export GITHUB_SHA=1234567890123456789012345678901234567890
cat > bin/git <<'EOF'
#!/bin/bash
echo "$GITHUB_SHA"
EOF
cat > bin/gh <<'EOF'
#!/bin/bash
case "$1 $2" in
  "api repos/test/repo/git/ref/heads/main") echo "$GITHUB_SHA" ;;
  "api repos/test/repo/git/ref/tags/$GITHUB_REF_NAME") echo "commit $GITHUB_SHA" ;;
  "release create") printf '%s\n' "$@" > "$RUNNER_TEMP/arguments" ;;
  *) exit 1 ;;
esac
EOF
cat > bin/sha256sum <<'EOF'
#!/bin/bash
exec shasum -a 256 "$@"
EOF
chmod +x bin/*
export PATH="$stage/bin:/usr/bin:/bin"
(
  cd dist
  echo "$GITHUB_SHA" > SOURCE_COMMIT.txt
  touch KerbScope.dmg KerbScope.zip KerbScope.cdx.json THIRD_PARTY_LICENSES.txt appcast.xml SHA256SUMS.txt.sig
  sha256sum SOURCE_COMMIT.txt KerbScope.dmg KerbScope.zip KerbScope.cdx.json THIRD_PARTY_LICENSES.txt appcast.xml > SHA256SUMS.txt
)
MANIFEST_SHA="$(cd dist && sha256sum SHA256SUMS.txt SHA256SUMS.txt.sig | sha256sum | cut -d ' ' -f1)"
export MANIFEST_SHA
publish() {
  export GITHUB_REF_NAME="$1" GITHUB_REF="refs/tags/$1"
  echo "Release notes" > "docs/releases/$1.md"
  scripts/publish-release.sh
}
publish v1.2.3
grep -Fxq v1.2.3 arguments
if grep -Eq '^--(prerelease|latest)' arguments; then exit 1; fi
publish v1.2.3-rc.1
grep -Fxq v1.2.3-rc.1 arguments
grep -Fxq -- --verify-tag arguments
grep -Fxq -- --prerelease arguments
grep -Fxq -- --latest=false arguments
test "$(grep -c '^dist/' arguments)" = 8
rm arguments
for bad in v1.2.3-rc v1.2.3-rc.0 v1.2.3-rc.01 v1.2.3-rc.256 v1.2.3-rc.1x v1.2.3fc1 v18446744073709551616.0.0; do
  if publish "$bad"; then exit 1; fi
done
if GITHUB_EVENT_NAME=workflow_dispatch publish v1.2.3-rc.1 >/dev/null 2>&1; then exit 1; fi
echo changed > dist/KerbScope.dmg
if publish v1.2.3-rc.1 >/dev/null 2>&1; then exit 1; fi
test ! -e arguments
echo "Stable and prerelease publication checks passed."
