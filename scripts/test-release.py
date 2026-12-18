"""Offline release checks. No network, signing identity or live GitHub session required."""
import base64
import hashlib
import json
import os
import plistlib
import runpy
import shutil
import stat
import subprocess  # nosec B404 # Exercise repository scripts with synthetic inputs.
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RULES = ROOT / ".github/rulesets"
VERIFY = runpy.run_path(str(ROOT / "scripts/verify-package.py"))


class ReleasePolicy(unittest.TestCase):
    def test_update_policy(self):
        info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        data = (ROOT / "Resources/revoked-update-keys.json").read_bytes()
        check = VERIFY["check_update_policy"]
        check(info, data)
        digest = hashlib.sha256(base64.b64decode(info["SUPublicEDKey"])).hexdigest()
        for value in ({"version": 1, "revoked": [digest]}, {"version": 1, "revoked": ["invalid"]},
                      {"version": True, "revoked": []}):
            with self.assertRaises(SystemExit):
                check(info, json.dumps(value).encode())
        for name in ("SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction", "SURequireFeedBundleIdentifier",
                     "SUAllowsPackageUpdates", "SUAllowsKeyRotationBeforeExtraction", "SUAutomaticallyUpdate"):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                check({**info, name: not info[name]}, data)
        with self.assertRaises(SystemExit):
            check({**info, "SUFeedURL": "https://example.com/appcast.xml"}, data)
        for value in (False, None, 1728000):
            with self.subTest(value=value), self.assertRaises(SystemExit):
                check({**info, "SUSignedFeedFailureExpirationInterval": value}, data)

    def test_main(self):
        main = json.loads((RULES / "main.json").read_text())
        self.assertEqual(main["enforcement"], "disabled")
        self.assertEqual(main["target"], "branch")
        self.assertEqual(main["conditions"]["ref_name"], {"include": ["refs/heads/main"], "exclude": []})
        self.assertEqual(main["bypass_actors"], [])
        rules = {rule["type"]: rule.get("parameters") for rule in main["rules"]}
        self.assertEqual(set(rules), {"deletion", "non_fast_forward", "pull_request", "required_status_checks",
                                     "code_scanning"})
        self.assertEqual(rules["code_scanning"]["code_scanning_tools"], [
            {"tool": "CodeQL", "alerts_threshold": "errors", "security_alerts_threshold": "high_or_higher"}
        ])
        self.assertEqual(rules["pull_request"]["required_approving_review_count"], 0)
        self.assertTrue(rules["pull_request"]["required_review_thread_resolution"])
        checks = rules["required_status_checks"]
        self.assertTrue(checks["strict_required_status_checks_policy"])
        jobs = {"build": ["test", "build"], "dependency-review": ["dependency-review"],
                "osv-security": ["osv-scan"]}
        workflows = ROOT / ".github/workflows"
        required = []
        for file, names in jobs.items():
            lines = (workflows / f"{file}.yml").read_text().splitlines()
            for name in names:
                self.assertIn(f"  {name}:", lines)
                required.append(name)
        codeql = (workflows / "codeql.yml").read_text()
        self.assertIn("name: Analyze (${{ matrix.language }})", codeql)
        for language in ("actions", "python", "swift"):
            self.assertIn(f"- language: {language}", codeql)
            required.append(f"Analyze ({language})")
        self.assertEqual(checks["required_status_checks"],
                         [{"context": name, "integration_id": 15368} for name in required])

    def test_tags(self):
        tags = json.loads((RULES / "release-tags.json").read_text())
        self.assertEqual(tags["enforcement"], "disabled")
        self.assertEqual(tags["target"], "tag")
        self.assertEqual(tags["conditions"]["ref_name"], {"include": ["refs/tags/v*"], "exclude": []})
        self.assertEqual(tags["bypass_actors"],
                         [{"actor_type": "RepositoryRole", "actor_id": 5, "bypass_mode": "always"}])
        self.assertEqual(tags["rules"], [{"type": "creation"}])

    def test_existing_tags_have_no_admin_bypass(self):
        lock = json.loads((RULES / "immutable-tags.json").read_text())
        self.assertEqual(lock["enforcement"], "disabled")
        self.assertEqual(lock["target"], "tag")
        self.assertEqual(lock["conditions"]["ref_name"], {"include": ["refs/tags/v*"], "exclude": []})
        self.assertEqual(lock["bypass_actors"], [])
        self.assertEqual({rule["type"] for rule in lock["rules"]}, {"update", "deletion"})

    def test_ref_gate(self):
        sha, other = "a" * 40, "b" * 40
        with tempfile.TemporaryDirectory() as temp:
            git, gh = Path(temp, "git"), Path(temp, "gh")
            git.write_text('#!/bin/bash\necho "$CHECKOUT"\n')
            gh.write_text("""#!/bin/bash
case "$2" in
  repos/test/repo/git/ref/heads/main) echo "$MAIN" ;;
  repos/test/repo/git/ref/tags/v1.2.3) echo "$TAG" ;;
  repos/test/repo/git/tags/"$ANNOTATION") echo "$RESOLVED" ;;
  *) exit 1 ;;
esac
""")
            git.chmod(0o700)
            gh.chmod(0o700)

            def allowed(**overrides):
                env = dict(PATH=temp, CHECKOUT=sha, GITHUB_SHA=sha, MAIN=sha, GITHUB_REPOSITORY="test/repo",
                           GITHUB_EVENT_NAME="push", GITHUB_REF="refs/tags/v1.2.3",
                           TAG=f"commit {sha}", ANNOTATION=other, RESOLVED=f"commit {sha}")
                env.update(overrides)
                # The ref check runs against the git and gh fixtures above.
                result = subprocess.run([ROOT / "scripts/check-release-ref.sh"], env=env, capture_output=True)  # nosec B603
                return result.returncode == 0

            self.assertTrue(allowed())
            self.assertTrue(allowed(TAG=f"tag {other}"))
            self.assertTrue(allowed(GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/main"))
            self.assertFalse(allowed(GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/other"))
            self.assertFalse(allowed(GITHUB_EVENT_NAME="pull_request"))
            self.assertFalse(allowed(GITHUB_REF="refs/tags/v1.2.3-rc"))
            self.assertFalse(allowed(GITHUB_REF="refs/tags/v1.2.4"))
            self.assertFalse(allowed(CHECKOUT=other))
            self.assertFalse(allowed(MAIN=other))
            self.assertFalse(allowed(TAG=f"commit {other}"))
            self.assertFalse(allowed(TAG=f"tag {other}", RESOLVED=f"commit {other}"))

    def test_release_notes(self):
        script = ROOT / "scripts/release-notes.sh"
        for version, archive in (("v0.4.0", "KerbSwitch.dmg"), ("v0.6.0", "KerbScope.dmg"),
                                 ("v0.7.0-rc.1", "KerbScope.dmg"), ("v0.7.0-rc.2", "KerbScope.dmg"),
                                 ("v0.7.0-rc.3", "KerbScope.dmg"), ("v0.7.0-rc.4", "KerbScope.dmg"),
                                 ("v0.7.1-rc.1", "KerbScope.dmg")):
            notes = subprocess.check_output([script, version], text=True)  # nosec B603 # Fixed local release notes.
            self.assertIn(archive, notes)
            self.assertIn("Intel", notes)
            self.assertNotIn("New Contributors", notes)
        with tempfile.TemporaryDirectory() as temp:
            gh = Path(temp, "gh")
            gh.write_text("""#!/bin/bash
cat <<'EOF'
## What's Changed
* Change by @owner

## New Contributors
* @owner made their first contribution

**Full Changelog** link
EOF
""")
            gh.chmod(0o700)
            env = dict(PATH=temp + ":/usr/bin:/bin", GH_REPO="test/repo")
            # A fixed version exercises the fallback with the local gh fixture.
            result = subprocess.check_output([script, "v12345.0.0"], env=env, text=True)  # nosec B603
            self.assertIn("Change by @owner", result)
            self.assertNotIn("New Contributors", result)
            self.assertNotIn("first contribution", result)
            self.assertIn("Full Changelog", result)


class PackageInventory(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.app, self.sdk, self.archive = root / VERIFY["APP"], root / "sdk", root / "app.zip"
        source = self.sdk / VERIFY["SDK_FRAMEWORK"]
        version = source / "Versions/B"
        (version / "Resources").mkdir(parents=True)
        (version / "Resources/Info.plist").write_bytes(b"fixture")
        (version / "Sparkle").write_bytes(b"upstream signature")
        (source / "Versions/Current").symlink_to("B")
        (source / "Resources").symlink_to("Versions/Current/Resources")
        (self.sdk / "LICENSE").write_bytes(b"license")
        for directory in VERIFY["DIRS"]:
            (self.app / directory).mkdir(exist_ok=True, parents=True)
        for name in VERIFY["FILES"]:
            (self.app / name).write_bytes(b"app")
        shutil.copyfile(self.sdk / "LICENSE", self.app / VERIFY["LICENSE"])
        shutil.copyfile(ROOT / "Resources/revoked-update-keys.json", self.app / VERIFY["REVOCATIONS"])
        self.framework = self.app / VERIFY["FRAMEWORK"]
        shutil.copytree(source, self.framework, symlinks=True)
        (self.framework / "Versions/B/Sparkle").write_bytes(b"new signature")

    def pack(self, extra=None):
        with zipfile.ZipFile(self.archive, "w") as stream:
            for path in [self.app, *self.app.rglob("*")]:
                mode = path.lstat().st_mode
                name = path.relative_to(self.app.parent).as_posix()
                if stat.S_ISLNK(mode):
                    data = os.fsencode(os.readlink(path))
                elif stat.S_ISDIR(mode):
                    name += "/"
                    data = b""
                else:
                    data = path.read_bytes()
                info = zipfile.ZipInfo(name)
                info.external_attr = mode << 16
                stream.writestr(info, data)
            if extra:
                stream.writestr(extra, b"extra")

    def check_zip(self):
        VERIFY["check_zip"](self.archive, VERIFY["FILES"], self.sdk)

    def check_app(self):
        VERIFY["check_inventory"](self.app, VERIFY["FILES"], self.sdk)

    def reject_both(self):
        self.pack()
        with self.assertRaises(SystemExit):
            self.check_zip()
        with self.assertRaises(SystemExit):
            self.check_app()

    def test_inventory(self):
        self.pack()
        self.check_zip()
        self.check_app()
        for name in ("other.txt", "../other.txt", "KerbScope.app/Contents/._Info.plist",
                     "KerbScope.app/Contents/Frameworks/Sparkle.framework/Resources/new"):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                self.pack(name)
                self.check_zip()

    def test_missing_and_changed_resources(self):
        for path in (self.framework / "Versions/B/Resources/Info.plist", self.app / VERIFY["LICENSE"]):
            original = path.read_bytes()
            path.write_bytes(b"x" * len(original))
            self.reject_both()
            path.unlink()
            self.reject_both()
            path.write_bytes(original)

    def test_unexpected_and_redirected_links(self):
        current = self.framework / "Versions/Current"
        for target in ("../../outside", str(self.sdk.resolve()), "missing", "Current"):
            with self.subTest(target=target):
                current.unlink()
                current.symlink_to(target)
                self.reject_both()
        current.unlink()
        current.write_bytes(b"B")
        self.reject_both()
        current.unlink()
        current.symlink_to("B")
        extra = self.framework / "other"
        extra.symlink_to("Versions/B")
        self.reject_both()
        extra.unlink()
        info = self.app / "Contents/Info.plist"
        info.unlink()
        info.symlink_to("MacOS/KerbScope")
        self.reject_both()


if __name__ == "__main__":
    unittest.main()
