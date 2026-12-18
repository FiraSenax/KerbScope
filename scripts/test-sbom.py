"""Offline tests for the runtime inventory using synthetic package contents."""
import hashlib
import json
import plistlib
import runpy
import shutil
import stat
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
SBOM = runpy.run_path(str(ROOT / "scripts/generate-sbom.py"))
PACKAGE = SBOM["PACKAGE"]
VERSION, COMMIT = "1.2.3", "1234abcd" * 5


class RuntimeInventory(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.build = self.root / "build"
        self.sdk = self.build / "sparkle"
        self.sdk.mkdir(parents=True)
        self.output = self.build / SBOM["OUTPUT"]
        for name in ("Package.swift", "LICENSE"):
            shutil.copyfile(ROOT / name, self.root / name)
        self.sparkle, _, self.pin = SBOM["pin"](self.root)
        self.notice = self.sdk / "LICENSE"
        self.notice.write_bytes(b"fixture notices")
        # Substitute the digest of the one synthetic file absent from a clean checkout.
        self.enterContext(patch.dict(SBOM["runtime"].__globals__, SPARKLE_LICENSE_SHA=SBOM["digest"](self.notice)))
        self.info = {"CFBundleIdentifier": PACKAGE["BUNDLE_ID"], "CFBundleExecutable": "KerbScope",
                     "CFBundleShortVersionString": VERSION, "CFBundleVersion": VERSION,
                     "KerbScopeSourceCommit": COMMIT, "UnrelatedSetting": "must not appear in output"}
        self.framework = self.sdk / PACKAGE["SDK_FRAMEWORK"]
        for path, (target, identifier) in PACKAGE["SPARKLE_CODE"].items():
            binary = self.framework / path
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_bytes(b"original signature")
            if target == path:
                continue
            base = "Versions/B/Resources" if target == "." else f"{target}/Contents"
            plist = self.framework / base / "Info.plist"
            plist.parent.mkdir(parents=True, exist_ok=True)
            plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier, "CFBundleExecutable": binary.name,
                                            "CFBundleShortVersionString": self.sparkle}))
        self.pack()

    def pack(self):
        entries = PACKAGE["inventory"](PACKAGE["FILES"] | {"Contents/CodeResources"}, self.sdk)
        with zipfile.ZipFile(self.build / "KerbScope.zip", "w") as archive:
            for name, (kind, content) in {"": (stat.S_IFDIR, b""), **entries}.items():
                member = "KerbScope.app/" + name
                entry = zipfile.ZipInfo(member + ("/" if name and kind == stat.S_IFDIR else ""))
                entry.external_attr = (kind | 0o755) << 16
                if name == "Contents/Info.plist":
                    content = plistlib.dumps(self.info)
                archive.writestr(entry, content if content is not None else f"signed {name}".encode())
        (self.build / "KerbScope.dmg").write_bytes(b"verified image")
        sums = "".join(f"{SBOM['digest'](self.build / name)}  {name}\n"
                       for name in ("KerbScope.dmg", "KerbScope.zip"))
        (self.build / "SHA256SUMS.txt").write_text(sums)

    def generate(self, version=VERSION, commit=COMMIT, check=False):
        SBOM["generate"](self.root, version, commit, check)
        return json.loads(self.output.read_text())

    def test_inventory(self):
        bom = self.generate()
        self.assertEqual(self.generate(check=True), bom)
        self.assertEqual((bom["bomFormat"], bom["specVersion"]), ("CycloneDX", "1.7"))
        self.assertEqual(bom["$schema"], "http://cyclonedx.org/schema/bom-1.7.schema.json")
        app = bom["metadata"]["component"]
        self.assertEqual((app["name"], app["version"]), ("KerbScope", VERSION))
        sparkle, = bom["components"]
        self.assertEqual((sparkle["name"], sparkle["version"]), ("Sparkle", self.sparkle))
        self.assertEqual(bom["dependencies"][0], {"ref": app["bom-ref"], "dependsOn": [sparkle["bom-ref"]]})
        for component in (app, sparkle):
            self.assertEqual(component["licenses"][0]["license"]["id"], "MIT")
        self.assertEqual(len(sparkle["properties"]), 4)
        self.assertEqual(sparkle["externalReferences"][0]["hashes"][0]["content"], self.pin)
        shipped = {r["url"].split("/")[-1]: r["hashes"][0]["content"]
                   for r in app["externalReferences"] if r["type"] == "distribution"}
        self.assertEqual(shipped, {n: SBOM["digest"](self.build / n) for n in ("KerbScope.zip", "KerbScope.dmg")})
        components = [app, sparkle, *sparkle["components"]]
        self.assertEqual(len({c["bom-ref"] for c in components}), 6)
        for component in components:
            member = component["evidence"]["occurrences"][0]["location"]
            expected = hashlib.sha256(f"signed {member.removeprefix('KerbScope.app/')}".encode()).hexdigest()
            self.assertEqual(component["hashes"], [{"alg": "SHA-256", "content": expected}])
        for value in (str(self.root), str(ROOT), self.info["UnrelatedSetting"], "Bandit", "dmgbuild"):
            self.assertNotIn(value, self.output.read_text())

    def test_release_candidate(self):
        version = f"{VERSION}-rc.12"
        with self.assertRaises(SystemExit):
            self.generate(version)
        self.info["CFBundleVersion"] = f"{VERSION}fc12"
        self.pack()
        bom = self.generate(version)
        self.assertEqual(self.generate(version, check=True), bom)
        app = bom["metadata"]["component"]
        self.assertEqual(app["version"], version)
        self.assertEqual(app["purl"], f"pkg:github/firasenax/kerbscope@v{version}")
        self.assertEqual({r["url"] for r in app["externalReferences"] if r["type"] == "distribution"},
                         {f"{SBOM['APP_URL']}/releases/download/v{version}/KerbScope.{ext}" for ext in ("dmg", "zip")})
        for other in (VERSION, f"{VERSION}-rc.11", f"{VERSION}fc12"):
            with self.subTest(version=other), self.assertRaises(SystemExit):
                self.generate(other)
        self.info["CFBundleShortVersionString"] = version
        self.pack()
        with self.assertRaises(SystemExit):
            self.generate(version)

    def test_bundle_versions(self):
        parse = PACKAGE["bundle_versions"]
        self.assertEqual(parse(VERSION), (VERSION, VERSION))
        for field in range(3):
            parts = VERSION.split(".")
            parts[field] = str(2**64 - 1)
            base = ".".join(parts)
            self.assertEqual(parse(f"{base}-rc.1"), (base, f"{base}fc1"))
            parts[field] = str(2**64)
            with self.subTest(field=field), self.assertRaises(SystemExit):
                parse(".".join(parts))
        for number in (1, 9, 10, 255):
            self.assertEqual(parse(f"{VERSION}-rc.{number}"), (VERSION, f"{VERSION}fc{number}"))
        base = ".".join(("1" * 20, "1" * 20, "1" * 17))
        self.assertEqual(parse(f"{base}-rc.1"), (base, f"{base}fc1"))
        with self.assertRaises(SystemExit):
            parse(f"{base}-rc.10")
        for value in ("01.2.3-rc.1", "1.02.3-rc.1", "1.2.03-rc.1", "1.2.3-rc.0", "1.2.3-rc.01",
                      "1.2.3-rc.256", "1.2.3-rc.1-rc.2", "1.2.3-rc.1\n", "1.2.3-rc.١", "1.2.3fc1",
                      "1" * 61 + ".2.3", "1" * 56 + ".2.3-rc.1"):
            with self.subTest(version=value), self.assertRaises(SystemExit):
                parse(value)

    def test_invalid_or_mismatched_metadata(self):
        for version, commit in (("", COMMIT), ("01.2.3", COMMIT), ("1.2.4", COMMIT),
                                (VERSION, ""), (VERSION, "a" * 39), (VERSION, "b" * 40)):
            with self.assertRaises(SystemExit):
                self.generate(version, commit)
        del self.info["KerbScopeSourceCommit"]
        self.pack()
        with self.assertRaises(SystemExit):
            self.generate()
        self.assertFalse(self.output.exists())

    def test_changed_artifacts_and_missing_checksum(self):
        dmg = self.build / "KerbScope.dmg"
        dmg.write_bytes(b"changed")
        with self.assertRaises(SystemExit):
            self.generate()
        self.pack()
        (self.build / "SHA256SUMS.txt").unlink()
        with self.assertRaises(SystemExit):
            self.generate()

    def test_changed_notices_and_manifest(self):
        self.notice.write_bytes(b"unreviewed terms")
        self.pack()
        with self.assertRaises(SystemExit):
            self.generate()
        self.notice.write_bytes(b"fixture notices")
        self.pack()
        manifest = self.root / "Package.swift"
        manifest.write_text(manifest.read_text().replace(self.pin, "bad checksum"))
        with self.assertRaises(SystemExit):
            self.generate()

    def test_wrong_framework_version(self):
        plist = self.framework / "Versions/B/Resources/Info.plist"
        info = plistlib.loads(plist.read_bytes())
        info["CFBundleShortVersionString"] = "0.0.0"
        plist.write_bytes(plistlib.dumps(info))
        self.pack()
        with self.assertRaises(SystemExit):
            self.generate()

    def test_document_tampering(self):
        bom = self.generate()
        bom["components"][0]["components"].pop()
        self.output.write_text(json.dumps(bom, indent=2) + "\n")
        with self.assertRaises(SystemExit):
            self.generate(check=True)


if __name__ == "__main__":
    unittest.main()
