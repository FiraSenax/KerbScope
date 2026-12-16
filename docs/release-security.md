# Release security

The workflow tests and compiles KerbSwitch without distribution credentials. A
signed rehearsal must come from the current tip of `main`. A release must have
a numeric `vX.Y.Z` tag pointing to that same commit. The workflow checks the
checkout, event SHA and live refs before requesting the signing environment,
before signing each artifact and before publishing. A missing ref, a changed
commit or an unavailable API stops the run. Both lightweight and single-level
annotated tags are supported.

The signing job runs on a separate macOS runner. It checks the SHA-256 digest
from the build job, the ZIP inventory and the extracted app before importing
the Developer ID. Each signing step imports a non-exportable key into a new
temporary keychain and deletes the keychain on exit. Compiling, installing
dependencies, creating the DMG and submitting to Apple run outside those
steps. Use the **KerbSwitch** artifact for distribution. The one-day
**unsigned-input** artifact is an intermediate ZIP for the signing job.

## Release notes

Put reviewed notes in `docs/releases/vX.Y.Z.md` before merging the release
commit. With no matching file, the workflow uses GitHub's changelog and
omits the first-contribution section. Review the rendered release and
compare the SHA-256 digests of the published files.

## Local checks

Run these checks at the repository root. The tests use fake Git and GitHub
responses, a synthetic ZIP and the local ruleset files. They need no secrets,
GitHub access or changes to keychains.

```bash
python3 -I scripts/test-release.py
for script in scripts/*.sh; do bash -n "$script" || exit 1; done
actionlint .github/workflows/build.yml
```

The Python checks validate the intended rules and job names. Only GitHub can
confirm that a specific account supports the rules, that an import succeeds
and which actors have permission to bypass them.

Run `scripts/test-bandit.sh` on macOS with Python 3.13 and `jq` to reproduce
the Bandit step of the required `test` job. It downloads hash-checked wheels
into a temporary environment and scans every Git-tracked `.py` file. Stage
new scripts before testing locally. Findings at any severity, parsing errors
and missing files fail the check. The subprocess exceptions identify the
reviewed lines and rules (`B404` or `B603`) with a reason at each site.

To verify existing notarized archives, put the DMG and ZIP in `build/` and
set `EXPECTED_VERSION` and `APPLE_TEAM_ID` independently from trusted release
records. Then run `scripts/verify.sh --notarized`. Verification requires the
expected Developer ID team and the fixed bundle ID `io.github.kerbswitch`.
Both copies must have the expected version, the two supported architectures,
hardened runtime, no entitlements and the exact file inventory. The check
mounts the DMG read-only and writes fresh checksums. Compare any previously
issued checksums separately before replacing them.

## GitHub protections to activate separately

**The JSON templates are disabled and have no effect on a repository by
themselves.** A matching commit proves ref consistency. Review and access
controls decide who can put code on those refs. Someone able to change an
unprotected workflow could also change its checks.

1. If your repository supports rulesets, first run the updated PR checks.
   Confirm that the checks are named `test` and `build` and come from GitHub
   Actions. Review the [branch template](../.github/rulesets/main.json) and
   [creation rule](../.github/rulesets/release-tags.json) together with the
   [existing tag protection](../.github/rulesets/immutable-tags.json) under
   **Settings → Rules → Rulesets**. Import each as disabled. Check target
   patterns, providers and bypass actors in the UI before activating the rules.
2. The branch template requires a PR, resolved review conversations, an
   up-to-date branch and both checks. It blocks force pushes and deletion.
   It allows a sole maintainer to merge their own passing PR. Where a second
   reviewer is available, require an independent approval and review changes
   to workflows, packaging scripts and the rules themselves.
3. The creation template restricts new `v*` tags to the repository
   administrator role. Confirm that your release operator has this role
   or designate a trusted release identity before activation. Activate
   both tag templates. The second blocks movement and deletion of existing
   release tags with no bypass. Protect release assets separately by enabling
   immutable releases where available.
4. Keep signing credentials only in the `release-signing` environment. Allow
   the `main` branch and `v*` tags only. Leave `test-build` free of credentials.
   Where supported and staffed, require an independent reviewer for signing
   and disable administrative bypass. Verify the SHA before approving.
   See [GitHub environment controls](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments).
5. If these controls are unavailable, restrict repository write access and
   review the exact commit and scripts before enabling signing. Use a manual
   signed rehearsal from `main` to validate the setup before a release. If
   `main` advances during signing, review the new commit and use a fresh
   version for a new release attempt. Never move a published tag.

The existing six secrets still work. With app-specific passwords, the
noninteractive Apple tools receive passwords as process arguments during
certificate import and notarization. This leaves a residual risk on a
shared host. Keep signing on disposable hosted runners, avoid debug tracing
and use a Keychain profile for local notarization. Avoid putting a literal
password in a command or shell history. See [GitHub guidance on secrets](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets?tool=cli).
