#!/bin/bash
# Keep the private key alive for a single codesign invocation on a GitHub runner.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == macOS ]] || exit 1
case "${1:-}" in
  app) target=build/KerbSwitch.app ;;
  dmg) target=build/KerbSwitch.dmg; options=(--identifier io.github.kerbswitch.dmg) ;;
  *) echo "Usage: $0 app|dmg" >&2; exit 2 ;;
esac
p12="${MACOS_CERTIFICATE_P12:?Missing certificate}"
passphrase="${MACOS_CERTIFICATE_PASSWORD:?Missing certificate password}"
identity="${MACOS_SIGN_IDENTITY:?Missing Developer ID identity}"
unset MACOS_CERTIFICATE_P12 MACOS_CERTIFICATE_PASSWORD MACOS_SIGN_IDENTITY

umask 077
# Keep the original search list including the runner's login keychain.
original=()
chains="$(/usr/bin/security list-keychains -d user)"
while IFS= read -r entry; do
  [[ -z "$entry" ]] || original+=("$entry")
done < <(printf '%s\n' "$chains" | /usr/bin/sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')
[[ -n "${original[0]:-}" ]] || { echo "::error::Could not read the runner keychain search list."; exit 1; }

stage="$(mktemp -d "${RUNNER_TEMP:?}/sign.XXXXXXXX")"
kc="$stage/sign.keychain-db"
cleanup() {
  /usr/bin/security list-keychains -d user -s "${original[@]}" || echo "::warning::Could not restore the runner keychain search list."
  if [[ -f "$kc" ]]; then /usr/bin/security delete-keychain "$kc" || echo "::warning::Removing temporary keychain files directly"; fi
  rm -rf "$stage"
}
trap cleanup EXIT
password="$(/usr/bin/openssl rand -hex 24)"
echo "::add-mask::$password"
/usr/bin/security create-keychain -p "$password" "$kc"
[[ -f "$kc" ]] || { echo "::error::Temporary signing keychain missing."; exit 1; }
/usr/bin/security set-keychain-settings -lut 300 "$kc"
/usr/bin/security unlock-keychain -p "$password" "$kc"
/usr/bin/security list-keychains -d user -s "$kc" "${original[@]}"
printf '%s' "$p12" | /usr/bin/base64 --decode > "$stage/cert.p12"
unset p12
/usr/bin/security import "$stage/cert.p12" -k "$kc" -x -P "$passphrase" -T /usr/bin/codesign
unset passphrase
rm -f "$stage/cert.p12"
if ! /usr/bin/security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$kc" >/dev/null; then
  echo "::error::Could not grant codesign access to the temporary signing key."
  exit 1
fi
unset password

# Check the imported identity without printing certificate details or user names.
identities="$(/usr/bin/security find-identity -v -p codesigning "$kc")"
fingerprint="$(printf '%s\n' "$identities" | /usr/bin/awk '/"Developer ID Application: / { print $2 }')"
if [[ ! "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]] ||
   [[ "$identities" != *"\"$identity\""* && "$fingerprint" != "$identity" ]]; then
  echo "::error::Expected one valid, configured Developer ID Application identity."
  exit 1
fi
unset identities identity
umask 022
if [[ "$1" == app ]]; then
  scripts/sign-app.sh "$target" "$fingerprint" "$kc"
else
  /usr/bin/codesign --force --timestamp "${options[@]}" --sign "$fingerprint" --keychain "$kc" "$target"
fi
