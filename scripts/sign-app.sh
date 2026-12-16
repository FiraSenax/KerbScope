#!/bin/bash
# Sign the nested code from the inside out. Use an ad hoc identity for CI tests.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:?Missing app path}"
identity="${2:?Missing identity}"
fw="$app/Contents/Frameworks/Sparkle.framework"
parts="$fw/Versions/B"
flags=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then flags+=(--timestamp); fi
if [[ -n "${3:-}" ]]; then flags+=(--keychain "$3"); fi
for target in "$parts"/XPCServices/{Downloader,Installer}.xpc "$parts/Updater.app"; do
  /usr/bin/codesign "${flags[@]}" "$target"
done
/usr/bin/codesign "${flags[@]}" --identifier org.sparkle-project.Autoupdate "$parts/Autoupdate"
/usr/bin/codesign "${flags[@]}" "$fw"
# An ad hoc executable has no Team ID for library validation. Only the local
# host app uses this mode. Distribution builds always enable hardened runtime.
if [[ "$identity" == "-" ]]; then flags=(--force --sign -); fi
/usr/bin/codesign "${flags[@]}" "$app"
/usr/bin/codesign --verify --strict --deep --all-architectures "$app"
