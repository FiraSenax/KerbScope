#!/bin/bash
# Keep the private key alive for a single codesign invocation on a GitHub runner.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == macOS ]] || exit 1
case "${1:-}" in
  app) target=build/KerbSwitch.app; options=(--options runtime) ;;
  dmg) target=build/KerbSwitch.dmg; options=(--identifier io.github.kerbswitch.dmg) ;;
  *) echo "Usage: $0 app|dmg" >&2; exit 2 ;;
esac
p12="${MACOS_CERTIFICATE_P12:?Missing certificate}"
passphrase="${MACOS_CERTIFICATE_PASSWORD:?Missing certificate password}"
identity="${MACOS_SIGN_IDENTITY:?Missing Developer ID identity}"
unset MACOS_CERTIFICATE_P12 MACOS_CERTIFICATE_PASSWORD MACOS_SIGN_IDENTITY

umask 077
stage="$(mktemp -d "${RUNNER_TEMP:?}/sign.XXXXXXXX")"
kc="$stage/sign.keychain-db"
cleanup() {
  if [[ -f "$kc" ]]; then /usr/bin/security delete-keychain "$kc" || echo "::warning::Removing temporary keychain files directly"; fi
  rm -rf "$stage"
}
trap cleanup EXIT
password="$(/usr/bin/openssl rand -hex 24)"
echo "::add-mask::$password"
/usr/bin/security create-keychain -p "$password" "$kc"
/usr/bin/security set-keychain-settings -lut 300 "$kc"
/usr/bin/security unlock-keychain -p "$password" "$kc"
printf '%s' "$p12" | /usr/bin/base64 --decode > "$stage/cert.p12"
unset p12
/usr/bin/security import "$stage/cert.p12" -k "$kc" -x -P "$passphrase" -T /usr/bin/codesign
unset passphrase
rm -f "$stage/cert.p12"
/usr/bin/security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$kc" >/dev/null
unset password
umask 022
/usr/bin/codesign --force --timestamp "${options[@]}" --sign "$identity" --keychain "$kc" "$target"
