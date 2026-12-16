"""Generate or check the runtime CycloneDX document after verify.sh --notarized."""
import argparse
import hashlib
import json
import os
import plistlib
import re
import runpy
import tempfile
import uuid
import zipfile
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = runpy.run_path(str(ROOT / "scripts/verify-package.py"))
APP_URL = "https://github.com/FiraSenax/kerbswitch"
SPARKLE_URL = "https://github.com/sparkle-project/Sparkle"
FRAMEWORK = PACKAGE["FRAMEWORK"] + "/"
OUTPUT = "KerbSwitch.cdx.json"

# The mapping below was reviewed against these exact license files. Revisit it
# when either notice changes. The Sparkle notice covers the whole upstream SDK.
MIT_SHA = "38f1239c7db47e40301d3b99b7c18f6be9dc8f7027a49d17d7a52373e9501b42"
SPARKLE_LICENSE_SHA = "389a4e4e9a32f059775b13a06e25a591445ba229d2838d26dd3e7c0c45127cfe"
NOTICES = {
    "bsdiff 4.3 (bspatch.c and bsdiff.c)": "BSD-2-Clause",
    "sais-lite (2010/08/07)": "MIT",
    "orlp/ed25519": "Zlib",
    "SUSignatureVerifier.m": "BSD-2-Clause",
}


def require(condition, message):
    if not condition:
        raise SystemExit(f"SBOM check failed. {message}")


def regular(path):
    require(path.is_file() and not path.is_symlink() and path.stat().st_size, f"Missing or invalid {path.name}.")
    return path


def digest(path):
    with regular(path).open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def hashes(value):
    return [{"alg": "SHA-256", "content": value}]


def pin(root):
    # SwiftPM verifies this exact archive before scripts/prepare-sparkle.sh copies it.
    manifest = regular(root / "Package.swift").read_text(encoding="utf-8")
    target = re.search(
        r'\.binaryTarget\(\s*name:\s*"Sparkle",\s*url:\s*"([^"]+)",\s*checksum:\s*"([a-f0-9]{64})"\s*\)',
        manifest,
    )
    require(target and manifest.count(".binaryTarget(") == 1 and ".package(" not in manifest,
            "Review the runtime dependency inventory in Package.swift.")
    url, checksum = target.groups()
    version = url.split("/")[-2] if "/" in url else ""
    require(PACKAGE["VERSION"].fullmatch(version)
            and url == f"{SPARKLE_URL}/releases/download/{version}/Sparkle-for-Swift-Package-Manager.zip",
            "Unexpected Sparkle distribution.")
    return version, url, checksum


def distributions(build, version):
    sums = regular(build / "SHA256SUMS.txt").read_text(encoding="utf-8").splitlines()
    refs = []
    for name in ("KerbSwitch.zip", "KerbSwitch.dmg"):
        value = digest(build / name)
        require([line for line in sums if line.endswith(" " + name)] == [f"{value}  {name}"],
                f"Expected one verified checksum for {name}.")
        refs.append({"type": "distribution", "url": f"{APP_URL}/releases/download/v{version}/{name}",
                     "hashes": hashes(value)})
    return refs


def runtime(root, version, commit):
    """Measure files in the release ZIP, including the re-signed nested code."""
    build = root / "build"
    sdk = build / "sparkle"
    archive = build / "KerbSwitch.zip"
    sparkle_version, url, checksum = pin(root)
    require(digest(root / "LICENSE") == MIT_SHA, "Review the KerbSwitch license.")
    require(digest(sdk / "LICENSE") == SPARKLE_LICENSE_SHA, "Review the Sparkle third-party notices.")
    refs = distributions(build, version)
    PACKAGE["check_zip"](archive, PACKAGE["FILES"] | {"Contents/CodeResources"}, sdk)
    with zipfile.ZipFile(archive) as release:
        def measured(name):
            member = PACKAGE["APP"] + "/" + name
            require(release.getinfo(member).file_size > 0, "Empty executable in release ZIP.")
            with release.open(member) as stream:
                sha = hashlib.file_digest(stream, "sha256").hexdigest()
            return {"hashes": hashes(sha), "evidence": {"occurrences": [{"location": member}]}}

        def info(name):
            return plistlib.loads(release.read(PACKAGE["APP"] + "/" + name))

        app_info = info("Contents/Info.plist")
        require(app_info.get("CFBundleIdentifier") == PACKAGE["BUNDLE_ID"]
                and app_info.get("CFBundleExecutable") == "KerbSwitch"
                and app_info.get("CFBundleShortVersionString") == app_info.get("CFBundleVersion") == version
                and app_info.get("KerbSwitchSourceCommit") == commit, "Wrong application, version or source revision.")
        app = {
            "type": "application", "name": "KerbSwitch", "version": version, "bom-ref": "kerbswitch",
            "purl": f"pkg:github/firasenax/kerbswitch@v{version}",
            "licenses": [{"license": {"id": "MIT"}}],
            "externalReferences": [
                {"type": "vcs", "url": f"{APP_URL}/commit/{commit}"},
                {"type": "license", "url": f"https://raw.githubusercontent.com/FiraSenax/kerbswitch/{commit}/LICENSE",
                 "hashes": hashes(MIT_SHA)},
                *refs,
            ],
            **measured("Contents/MacOS/KerbSwitch"),
        }

        # Model the helper binaries as files contained in one Sparkle framework.
        framework = None
        helpers = []
        for binary, (target, identifier) in PACKAGE["SPARKLE_CODE"].items():
            if target != binary:  # Autoupdate is a standalone binary without a plist.
                base = "Versions/B/Resources" if target == "." else f"{target}/Contents"
                bundle = info(f"{FRAMEWORK}{base}/Info.plist")
                require(bundle.get("CFBundleIdentifier") == identifier
                        and bundle.get("CFBundleExecutable") == Path(binary).name
                        and bundle.get("CFBundleShortVersionString") == sparkle_version,
                        "Sparkle bundle does not match the pinned distribution.")
            if target == ".":
                framework = measured(FRAMEWORK + binary)
            else:
                helpers.append({"type": "file", "name": Path(binary).name, "bom-ref": identifier,
                                **measured(FRAMEWORK + binary)})

    require(framework, "Missing Sparkle framework executable.")
    # The notice file alone does not establish which SDK source files were linked.
    framework["evidence"]["licenses"] = [{"license": {"id": s}} for s in sorted(set(NOTICES.values()))]
    sparkle = {
        "type": "framework", "name": "Sparkle", "version": sparkle_version, "bom-ref": "sparkle",
        "purl": f"pkg:github/sparkle-project/sparkle@{sparkle_version}",
        "licenses": [{"license": {"id": "MIT", "acknowledgement": "declared"}}],
        "externalReferences": [
            {"type": "distribution", "url": url, "hashes": hashes(checksum),
             "comment": "Upstream SwiftPM archive pinned in Package.swift, before re-signing."},
            {"type": "license", "url": f"https://raw.githubusercontent.com/sparkle-project/Sparkle/{sparkle_version}/LICENSE",
             "hashes": hashes(SPARKLE_LICENSE_SHA)},
        ],
        "properties": [{"name": "kerbswitch:third-party-notice", "value": f"{item} ({license_id})"}
                       for item, license_id in NOTICES.items()],
        "components": helpers, **framework,
    }
    return app, sparkle


def generate(root, version, commit, check=False):
    require(PACKAGE["VERSION"].fullmatch(version), "Set EXPECTED_VERSION to a numeric release version.")
    require(re.fullmatch(r"[a-f0-9]{40}", commit) and commit != "0" * 40, "Set GITHUB_SHA to the release commit.")
    output = root / "build" / OUTPUT
    app, sparkle = runtime(root, version, commit)
    if check:
        previous = json.loads(regular(output).read_bytes())
        serial = uuid.UUID(previous["serialNumber"], version=4)
        when = datetime.fromisoformat(previous["metadata"]["timestamp"])
    else:
        serial = uuid.uuid4()
        when = datetime.now(timezone.utc)
    bom = {
        "$schema": "http://cyclonedx.org/schema/bom-1.6.schema.json",
        "bomFormat": "CycloneDX", "specVersion": "1.6", "version": 1, "serialNumber": serial.urn,
        "metadata": {
            "timestamp": when.astimezone(timezone.utc).isoformat(timespec="seconds"),
            "component": app,
            "tools": {"components": [{"type": "application", "name": "kerbswitch-sbom", "version": commit}]},
            "properties": [{"name": "kerbswitch:source-commit", "value": commit},
                           {"name": "kerbswitch:scope", "value": "Bundled macOS runtime binaries"}],
        },
        "components": [sparkle],
        "dependencies": [{"ref": app["bom-ref"], "dependsOn": [sparkle["bom-ref"]]},
                         {"ref": sparkle["bom-ref"], "dependsOn": []}],
    }
    data = (json.dumps(bom, indent=2) + "\n").encode()
    if check:
        require(output.read_bytes() == data, "Document differs from the verified release.")
    else:
        with tempfile.NamedTemporaryFile(dir=output.parent, delete=False) as stream:
            stream.write(data)
        Path(stream.name).replace(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Compare the existing document against release inputs")
    try:
        generate(ROOT, os.getenv("EXPECTED_VERSION", ""), os.getenv("GITHUB_SHA", ""), parser.parse_args().check)
    except (OSError, ValueError, TypeError, AttributeError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException):
        raise SystemExit("SBOM check failed. Invalid release input or document.") from None
    print(f"SBOM check passed for {OUTPUT}.")
