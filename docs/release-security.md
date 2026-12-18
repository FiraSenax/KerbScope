# Release security

## Verify a release from 0.6.0 onward

Start with a trusted, clean checkout of the expected release commit on macOS.
Confirm the version, commit and Developer ID team independently of the
downloads. The verifier uses the Sparkle public key from that checkout.
If you suspect a key compromise, stop and follow the [security policy](../SECURITY.md).

Place all eight published files in `build/`. Set `EXPECTED_VERSION` to the
full version without the leading `v` (such as `0.7.0-rc.1` or `0.7.0`)
and `APPLE_TEAM_ID` to the trusted team.
Run from the repository root with Xcode and Python 3.13 available.

```bash
(
  set -eu
  export EXPECTED_VERSION="${EXPECTED_VERSION:?Set the release version}"
  export APPLE_TEAM_ID="${APPLE_TEAM_ID:?Set the trusted team}"
  GITHUB_SHA="$(git rev-parse HEAD)"
  export GITHUB_SHA
  test -s build/SHA256SUMS.txt.sig
  scripts/prepare-sparkle.sh
  scripts/verify.sh --notarized
  python3 -I scripts/generate-sbom.py --check
)
```

Keep the signature presence check. The build also uses `verify.sh` before
signing the checksums. Published releases must pass all three checks.

1. The [Swift verifier](../scripts/verify-update.swift) checks
   `SHA256SUMS.txt.sig` against a versioned header and the exact bytes of
   `SHA256SUMS.txt`. It checks the hashes of
   `KerbScope.dmg`, `KerbScope.zip`, `KerbScope.cdx.json`, `SOURCE_COMMIT.txt`,
   `THIRD_PARTY_LICENSES.txt` and `appcast.xml`. It also verifies the source
   revision, feed signature, release URL, archive size and ZIP signature.
2. The package verifier uses the checksum-pinned SDK fetched by SwiftPM.
   It checks the ZIP inventory, mounts the DMG read-only,
   compares both app copies and validates the stapled notarization tickets.
   It checks the app and nested code for the expected identifiers, Developer ID
   team, arm64 and x86_64 slices, hardened runtime and absence of entitlements.
3. The [CycloneDX 1.7](https://cyclonedx.org/docs/1.7/json/) check remeasures
   the shipped executables and archives. For releases through 0.7.0-rc.3,
   use the corresponding release checkout to verify the 1.6 document.
   The [inventory](../scripts/generate-sbom.py) covers the app, Sparkle and
   its four helper binaries. Changed license notices require review.
   Build tools and macOS system libraries are outside its scope. The source
   revision identifies the claimed checkout. Proving reproducibility would
   require an independent rebuild.

## Release controls

The [build workflow](../.github/workflows/build.yml) uses separate runners for
testing, building, signing and publishing. Pull requests and ordinary builds
have no distribution credentials. Use the published release assets for
installation. Test artifacts and the one-day `unsigned-input` ZIP are
intermediate builds.

1. Merge reviewed notes in `docs/releases/<tag>.md` with the release commit.
   The fallback uses GitHub's changelog without the first-contribution section.
2. Run a signed rehearsal from the tip of `main` with the intended version.
   Manual runs never publish. A recipient's base64 DER public certificate
   enables a one-day encrypted rehearsal artifact. Without it the workflow
   skips the signed artifact upload. Treat the certificate as public and
   confirm the recipient before submitting the workflow.
3. Create a `vX.Y.Z` or `vX.Y.Z-rc.N` tag on that same commit. The workflow checks
   the checkout, event SHA, live `main` and applicable tag before granting
   access to signing, before each signing stage and before publication.
   If a tag becomes stale, use a fresh version. Never move a published tag.
4. The signer validates the build digest and app inventory, replaces Sparkle
   with its own checksum-verified copy and signs nested code first. Apple
   notarization and stapling cover the app and DMG. The update signer then
   signs the final ZIP, appcast and checksum manifest with Ed25519.
5. The signing job verifies the complete distribution. The publishing job
   compares the transferred manifest and signature against the signing job's
   digest, checks the revision and hashes, then creates the GitHub release.
   Recheck the public downloads using the procedure above.

### Release candidates

Use sequential candidate numbers from 1 to 255 without leading zeros.
Each candidate goes through the full signing, notarization and verification
process. GitHub marks it as a prerelease and keeps the existing latest
release. The stable feed remains at `releases/latest/download/appcast.xml`.

For `v0.7.0-rc.1`, macOS sees short version `0.7.0` and build `0.7.0fc1`.
Sparkle compares that build with subsequent candidates and the final
`0.7.0`. The candidate feed declares channel `rc`. The display version,
asset URLs, checksum signature and SBOM all include `0.7.0-rc.1`.
The final release gets a fresh build and a signed feed without a channel.
Never relabel a candidate as final.

### Signing environment

Only the `release-signing` environment should hold signing material. Limit it
to `main` and `v*` tags. Leave `test-build` free of credentials. The signing
steps use temporary keychains with non-exportable Developer ID imports.
The update script passes its key from the environment to Sparkle through
standard input. Apple tools receive passwords as process arguments during
certificate import and notarization. Other processes on the same runner
could observe them. Use disposable runners, disable debug tracing and review
every action and script that runs there. A compromised runner could affect
both signatures.

If the update key is compromised, suspend publication and add the lowercase
SHA-256 of its raw public key bytes to `Resources/revoked-update-keys.json`
on `main`. Keep earlier entries. Publish a security advisory and distribute
a verified replacement with a new key for manual installation. The public
list relies on HTTPS and repository access controls. Someone controlling
that list could interrupt updates or withhold a new revocation.

## Repository protections

The [ruleset files](../.github/rulesets) are disabled import templates. Verify
the following controls in GitHub after applying changes.

- `main` requires an up-to-date pull request, resolved conversations and seven
  GitHub Actions checks. These are `test`, `build`, `dependency-review`,
  `osv-scan`, `Analyze (actions)`, `Analyze (python)` and `Analyze (swift)`.
  Code scanning also blocks CodeQL errors and security alerts rated high or
  critical. Force pushes and deletion are blocked.
- Dependency review targets newly introduced vulnerabilities of moderate
  severity or higher. OSV checks the pinned Sparkle and Python dependencies
  on pull requests, daily and before signing. It sends public package names,
  ecosystems and versions to OSV. An advisory, invalid response or outage
  blocks that check. CodeQL covers Swift, Python and Actions. Shell scripts
  still need manual review.
- Only repository administrators can create `v*` tags. A separate rule blocks
  tag updates and deletion without bypass. Tag protection alone leaves release
  assets mutable. The single-maintainer policy permits self-merge. Require an
  independent reviewer for sensitive changes when one is available.

## Local checks

The release and inventory tests use offline fixtures. Run from the repository root.

```bash
python3 -I scripts/test-release.py
python3 -I scripts/test-sbom.py
scripts/test-publish.sh
for script in scripts/*.sh; do bash -n "$script" || exit 1; done
actionlint .github/workflows/*.yml
```

For the network-dependent checks, run `scripts/test-bandit.sh`,
`scripts/check-dependencies.sh`, `swift test` and `scripts/prepare-sparkle.sh`.
Then `scripts/test-update.sh` uses that SDK and an ephemeral test key to
exercise update signatures and reject altered files.

Bandit installs hash-checked wheels into a temporary environment and uses
`jq` to check coverage. Stage new Python files before testing locally.
Findings at any severity, parsing errors and missing tracked files fail
`test`. Reviewed exceptions for `B404` and `B603` document the specific
subprocess calls and imports at each site.
