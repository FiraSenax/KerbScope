"""Check an archive before extraction and the exact code that will be shipped."""
import argparse
import base64
import hashlib
import json
import os
import plistlib
import re
import stat
import subprocess  # nosec B404 # Run system verification tools with argument lists.
import zipfile
from pathlib import Path

APP = "KerbScope.app"
BUNDLE_ID = "io.github.kerbswitch"
VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
FILES = {
    "Contents/Info.plist", "Contents/MacOS/KerbScope", "Contents/Resources/AppIcon.icns",
    "Contents/_CodeSignature/CodeResources",
}
DIRS = {"Contents", "Contents/MacOS", "Contents/Resources", "Contents/_CodeSignature", "Contents/Frameworks"}
DMG_FILES = {".DS_Store", ".VolumeIcon.icns", ".background.tiff"}
ROOT = Path(__file__).resolve().parents[1]
SDK = ROOT / "build/sparkle"
REVOCATIONS = "Contents/Resources/revoked-update-keys.json"
SDK_FRAMEWORK = "Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
FRAMEWORK = "Contents/Frameworks/Sparkle.framework"
LICENSE = "Contents/Resources/Sparkle-LICENSE.txt"
# Paths within the pinned framework. Only these binaries and their resource seals
# change when the build and signing jobs re-sign the nested code.
SPARKLE_CODE = {
    "Versions/B/Sparkle": (".", "org.sparkle-project.Sparkle"),
    "Versions/B/Autoupdate": ("Versions/B/Autoupdate", "org.sparkle-project.Autoupdate"),
    "Versions/B/Updater.app/Contents/MacOS/Updater":
        ("Versions/B/Updater.app", "org.sparkle-project.Sparkle.Updater"),
    "Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer":
        ("Versions/B/XPCServices/Installer.xpc", "org.sparkle-project.InstallerLauncher"),
    "Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader":
        ("Versions/B/XPCServices/Downloader.xpc", "org.sparkle-project.DownloaderService"),
}
RESIGNED = set(SPARKLE_CODE) | {
    "Versions/B/_CodeSignature/CodeResources",
    "Versions/B/Updater.app/Contents/_CodeSignature/CodeResources",
    "Versions/B/XPCServices/Installer.xpc/Contents/_CodeSignature/CodeResources",
    "Versions/B/XPCServices/Downloader.xpc/Contents/_CodeSignature/CodeResources",
}


def require(condition, message):
    if not condition:
        raise SystemExit(f"Package verification failed. {message}")


def bundle_versions(version):
    """Return the numeric short version and the build version for a release tag without its v."""
    require(isinstance(version, str) and len(version) <= 64, "Invalid release version.")
    base, suffix, rc = version.partition("-rc.")
    match = VERSION.fullmatch(base)
    require(match and all(int(part) < 2**64 for part in match.groups()), "Invalid release version.")
    if not suffix:
        return base, base
    require(re.fullmatch(r"[1-9][0-9]{0,2}", rc) and int(rc) <= 255, "Invalid release candidate number.")
    return base, f"{base}fc{rc}"


def check_update_policy(info, deny_list):
    key = base64.b64decode(info["SUPublicEDKey"], validate=True)
    require(len(key) == 32, "Invalid update key.")
    require(len(deny_list) < 65536, "Update key deny list is too large.")
    doc = json.loads(deny_list)
    require(isinstance(doc, dict) and len(doc) == 2 and type(doc.get("version")) is int and doc["version"] == 1,
            "Invalid update key deny list.")
    revoked = doc.get("revoked")
    require(isinstance(revoked, list) and len(revoked) <= 256
            and all(isinstance(s, str) and re.fullmatch(r"[a-f0-9]{64}", s) for s in revoked),
            "Invalid update key fingerprint.")
    require(hashlib.sha256(key).hexdigest() not in revoked, "The update signing key is revoked.")
    grace = info.get("SUSignedFeedFailureExpirationInterval")
    require(type(grace) is int and grace == 0, "Signed feed failures must never expire.")
    for field in ("SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"):
        require(info.get(field) is True, f"Missing update protection {field}.")
    for field in ("SUAutomaticallyUpdate", "SUAllowsKeyRotationBeforeExtraction", "SUAllowsPackageUpdates",
                  "SUSendsSystemProfile"):
        require(info.get(field) is False, f"Unexpected update option {field}.")
    require(info.get("SUFeedURL") == "https://github.com/FiraSenax/KerbScope/releases/latest/download/appcast.xml",
            "Unexpected update feed.")


def walk(root):
    """Visit every entry without following links or swallowing directory errors."""
    for path in root.iterdir():
        kind = stat.S_IFMT(path.lstat().st_mode)
        yield path, kind
        if kind == stat.S_IFDIR:
            yield from walk(path)


def inventory(files, sdk):
    """Map app-relative names to file types and, for immutable entries, exact bytes."""
    expected = {name: (stat.S_IFDIR, b"") for name in DIRS | {FRAMEWORK}}
    expected.update({name: (stat.S_IFREG, None) for name in files})
    expected[LICENSE] = (stat.S_IFREG, (sdk / "LICENSE").read_bytes())
    expected[REVOCATIONS] = (stat.S_IFREG, (ROOT / "Resources/revoked-update-keys.json").read_bytes())
    source = sdk / SDK_FRAMEWORK
    require(source.is_dir() and not source.is_symlink(), "Missing trusted Sparkle framework.")
    for path, kind in walk(source):
        relative = path.relative_to(source).as_posix()
        if kind == stat.S_IFLNK:
            target = Path(os.readlink(path))
            require(not target.is_absolute() and ".." not in target.parts
                    and path.resolve(strict=True).is_relative_to(source.resolve()),
                    "Unsafe link in Sparkle reference.")
            content = os.fsencode(os.readlink(path))
        elif kind == stat.S_IFDIR:
            content = b""
        else:
            require(kind == stat.S_IFREG, "Unexpected Sparkle reference file type.")
            content = None if relative in RESIGNED else path.read_bytes()
        expected[FRAMEWORK + "/" + relative] = (kind, content)
    return expected


def check_zip(path, files, sdk=SDK):
    expected = {APP + "/": (stat.S_IFDIR, b"")}
    for name, spec in inventory(files, sdk).items():
        expected[APP + "/" + name + ("/" if spec[0] == stat.S_IFDIR else "")] = spec
    with zipfile.ZipFile(path) as archive:
        for entry in archive.infolist():
            require(entry.orig_filename == entry.filename and entry.filename in expected,
                    "Unexpected or duplicate ZIP entry.")
            kind, content = expected.pop(entry.filename)
            require(stat.S_IFMT(entry.external_attr >> 16) == kind, "Unexpected ZIP entry type.")
            # Opening each entry also checks its local header against the central directory.
            with archive.open(entry) as stream:
                if content is not None:
                    require(entry.file_size == len(content) and stream.read(len(content) + 1) == content,
                            "Invalid ZIP link or resource.")
        require(not expected, "Incomplete ZIP.")


def check_inventory(app, files, sdk=SDK):
    require(app.is_dir() and not app.is_symlink(), "Invalid app bundle.")
    expected = inventory(files, sdk)
    for entry, actual_kind in walk(app):
        name = entry.relative_to(app).as_posix()
        require(name in expected, "Unexpected app bundle entry.")
        kind, content = expected.pop(name)
        require(kind == actual_kind, "Unexpected app bundle entry type.")
        if kind == stat.S_IFLNK:
            require(os.fsencode(os.readlink(entry)) == content, "Unexpected Sparkle link target.")
        elif kind == stat.S_IFREG:
            info = entry.stat()
            require(info.st_size and info.st_nlink == 1, "Invalid bundle file.")
            if content is not None:
                require(info.st_size == len(content) and entry.read_bytes() == content,
                        "Unexpected Sparkle resource.")
    require(not expected, "Incomplete app bundle.")


def check_volume(root):
    require({item.name for item in root.iterdir()} == DMG_FILES | {"Applications", APP},
            "Unexpected disk image contents.")
    link = root / "Applications"
    require(link.is_symlink() and os.readlink(link) == "/Applications", "Invalid Applications link.")
    for name in DMG_FILES:
        path = root / name
        require(not path.is_symlink() and path.is_file() and path.stat().st_size,
                "Invalid disk image resource.")


def check_signature(path, identifier, team, architectures=()):
    command = ["/usr/bin/codesign", "--verify", "--strict", "--all-architectures"]
    if identifier == BUNDLE_ID:
        command.append("--deep")
    if team:
        requirement = (f'=anchor apple generic and certificate leaf[subject.OU] = "{team}" '
                       'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
        command.append("--test-requirement=" + requirement)
    subprocess.run([*command, path], check=True)  # nosec B603 # Fixed codesign verifier and validated team ID.
    for arch in architectures or (None,):
        display = ["/usr/bin/codesign", "--display"] + (["--arch", arch] if arch else [])
        # Read signature metadata for each validated architecture with system codesign.
        details = subprocess.check_output([*display, "--verbose=4", path],  # nosec B603
                                          stderr=subprocess.STDOUT, text=True)
        require(f"Identifier={identifier}" in details.splitlines(), "Unexpected signing identifier.")
        if team:
            require(f"TeamIdentifier={team}" in details.splitlines(), "Unexpected signing team.")
        if arch:
            if team or identifier != BUNDLE_ID or "Signature=adhoc" not in details.splitlines():
                require(re.search(r"^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime", details, re.M),
                        "Hardened runtime is missing.")
            # The entitlement query passes the bundle path as a single codesign argument.
            entitlements = subprocess.check_output([*display, "--entitlements", "-", path],  # nosec B603
                                                    stderr=subprocess.DEVNULL)
            require(not entitlements, "The app must have no entitlements.")


def check_executable(binary, target, identifier, team):
    require(os.access(binary, os.X_OK), "The application is not executable.")
    # System lipo only inspects fixed executables within the validated bundle.
    output = subprocess.check_output(["/usr/bin/lipo", "-archs", binary], text=True)  # nosec B603
    arches = output.split()
    require(sorted(arches) == ["arm64", "x86_64"], "Unexpected binary architectures.")
    check_signature(target, identifier, team, arches)


def check_app(app, files, version, team):
    check_inventory(app, files)
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if version is None:
        # Local test builds may omit EXPECTED_VERSION. Still enforce the exact pair of bundle fields.
        build = info.get("CFBundleVersion")
        require(isinstance(build, str), "Invalid build version.")
        version = build.replace("fc", "-rc.", 1)
    short_version, build_version = bundle_versions(version)
    commit = os.getenv("GITHUB_SHA") or info.get("KerbScopeSourceCommit", "")
    require(isinstance(commit, str) and re.fullmatch("[0-9a-f]{40}", commit), "Invalid source revision.")
    template = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    template.update(CFBundleIdentifier=BUNDLE_ID, CFBundleVersion=build_version, CFBundleShortVersionString=short_version,
                    KerbScopeSourceCommit=commit)
    require(info == template, "Unexpected Info.plist values.")
    check_update_policy(info, (app / REVOCATIONS).read_bytes())
    check_executable(app / "Contents/MacOS/KerbScope", app, BUNDLE_ID, team)
    framework = app / FRAMEWORK
    for binary, (target, identifier) in SPARKLE_CODE.items():
        check_executable(framework / binary, framework / target, identifier, team)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--notarized", action="store_true")
    parser.add_argument("kind", choices=("zip", "app", "volume", "dmg"))
    parser.add_argument("path", type=Path)
    args = parser.parse_args()
    version = os.getenv("EXPECTED_VERSION")
    team = os.getenv("APPLE_TEAM_ID") if args.notarized else None
    if args.notarized:
        require(team and re.fullmatch(r"[A-Z0-9]{10}", team), "Set APPLE_TEAM_ID.")
        require(version, "Set EXPECTED_VERSION.")
        bundle_versions(version)
    files = FILES | ({"Contents/CodeResources"} if args.notarized else set())
    if args.kind == "zip":
        check_zip(args.path, files)
    elif args.kind == "app":
        check_app(args.path, files, version, team)
    elif args.kind == "volume":
        check_volume(args.path)
        check_app(args.path / APP, files, version, team)
    else:
        require(team, "A signed DMG requires --notarized.")
        check_signature(args.path, BUNDLE_ID + ".dmg", team)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"Package verification failed in {error.cmd[0]}.") from None
