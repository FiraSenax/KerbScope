"""Offline release checks. No network, signing identity or live GitHub session required."""
import json
import runpy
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
    def test_main(self):
        main = json.loads((RULES / "main.json").read_text())
        self.assertEqual(main["enforcement"], "disabled")
        self.assertEqual(main["target"], "branch")
        self.assertEqual(main["conditions"]["ref_name"], {"include": ["refs/heads/main"], "exclude": []})
        self.assertEqual(main["bypass_actors"], [])
        rules = {rule["type"]: rule.get("parameters") for rule in main["rules"]}
        self.assertEqual(set(rules), {"deletion", "non_fast_forward", "pull_request", "required_status_checks"})
        self.assertEqual(rules["pull_request"]["required_approving_review_count"], 0)
        self.assertTrue(rules["pull_request"]["required_review_thread_resolution"])
        checks = rules["required_status_checks"]
        self.assertTrue(checks["strict_required_status_checks_policy"])
        self.assertEqual(checks["required_status_checks"],
                         [{"context": name, "integration_id": 15368} for name in ("test", "build")])
        workflow = (ROOT / ".github/workflows/build.yml").read_text().splitlines()
        for check in checks["required_status_checks"]:
            self.assertIn(f"  {check['context']}:", workflow)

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
        notes = subprocess.check_output([script, "v0.4.0"], text=True)  # nosec B603 # Fixed local release notes.
        self.assertIn("KerbSwitch.dmg", notes)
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

    def test_zip_inventory(self):
        files = VERIFY["FILES"]
        app = VERIFY["APP"] + "/"
        entries = [app] + [app + p + "/" for p in VERIFY["DIRS"]] + [app + p for p in files]
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp, "app.zip")

            def check(names, symlink=False):
                with zipfile.ZipFile(archive, "w") as stream:
                    for name in names:
                        info = zipfile.ZipInfo(name)
                        kind = stat.S_IFDIR if name.endswith("/") else stat.S_IFREG
                        if symlink and name.endswith(".plist"):
                            kind = stat.S_IFLNK
                        info.external_attr = (kind | 0o755) << 16
                        stream.writestr(info, b"")
                VERIFY["check_zip"](archive, files)

            check(entries)
            with self.assertRaises(SystemExit):
                check(entries[:-1])
            with self.assertRaises(SystemExit):
                check(entries, symlink=True)
            with self.assertRaises(SystemExit):
                check(entries + [app + "Contents/Resources/unlisted.txt"])
            with self.assertRaises(SystemExit):
                check(entries + ["other.txt"])
            with self.assertRaises(SystemExit):
                check(entries + [app + "Contents/._Info.plist"])


if __name__ == "__main__":
    unittest.main()
