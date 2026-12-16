"""Check an archive before extraction and the exact code that will be shipped."""
import argparse
import os
import plistlib
import re
import stat
import subprocess  # nosec B404 # Run system verification tools with argument lists.
import zipfile
from pathlib import Path

APP = "KerbSwitch.app"
BUNDLE_ID = "io.github.kerbswitch"
VERSION = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
FILES = {
    "Contents/Info.plist", "Contents/MacOS/KerbSwitch", "Contents/Resources/AppIcon.icns",
    "Contents/_CodeSignature/CodeResources",
}
DIRS = {"Contents", "Contents/MacOS", "Contents/Resources", "Contents/_CodeSignature"}
DMG_FILES = {".DS_Store", ".VolumeIcon.icns", ".background.tiff"}


def require(condition, message):
    if not condition:
        raise SystemExit(f"Package verification failed. {message}")


def check_zip(path, files):
    expected = {APP + "/" + name for name in files}
    expected |= {APP + "/" + folder + "/" for folder in DIRS} | {APP + "/"}
    with zipfile.ZipFile(path) as archive:
        for entry in archive.infolist():
            require(entry.orig_filename in expected, "Unexpected or duplicate ZIP entry.")
            expected.remove(entry.orig_filename)
            kind = stat.S_IFMT(entry.external_attr >> 16)
            require(kind == (stat.S_IFDIR if entry.is_dir() else stat.S_IFREG),
                    "Unexpected ZIP entry type.")
        require(not expected, "Incomplete ZIP.")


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
            require(re.search(r"^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime", details, re.M),
                    "Hardened runtime is missing.")
            # The entitlement query passes the bundle path as a single codesign argument.
            entitlements = subprocess.check_output([*display, "--entitlements", "-", path],  # nosec B603
                                                    stderr=subprocess.DEVNULL)
            require(not entitlements, "The app must have no entitlements.")


def check_app(app, files, version, team):
    require(app.is_dir() and not app.is_symlink(), "Invalid app bundle.")
    expected = DIRS | files
    for entry in app.rglob("*"):
        name = str(entry.relative_to(app))
        require(name in expected and not entry.is_symlink(), "Unexpected app bundle entry.")
        expected.remove(name)
        if name in DIRS:
            require(entry.is_dir(), "Expected a bundle directory.")
        else:
            require(entry.is_file() and entry.stat().st_size, "Invalid bundle file.")
    require(not expected, "Incomplete app bundle.")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    version = version or info.get("CFBundleShortVersionString", "")
    require(isinstance(version, str) and VERSION.fullmatch(version), "Invalid version.")
    for key, value in {
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleExecutable": "KerbSwitch",
        "CFBundleVersion": version,
        "CFBundleShortVersionString": version,
    }.items():
        require(info.get(key) == value, f"Unexpected {key}.")
    binary = app / "Contents/MacOS/KerbSwitch"
    require(os.access(binary, os.X_OK), "The application is not executable.")
    # System lipo only inspects the fixed executable within the validated bundle.
    output = subprocess.check_output(["/usr/bin/lipo", "-archs", binary], text=True)  # nosec B603
    arches = output.split()
    require(sorted(arches) == ["arm64", "x86_64"], "Unexpected binary architectures.")
    check_signature(app, BUNDLE_ID, team, arches)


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
        require(version and VERSION.fullmatch(version), "Set EXPECTED_VERSION.")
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
