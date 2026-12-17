#!/bin/bash
# Source this helper to map a public release version to the two macOS bundle fields.
parse_release_version() {
  local LC_ALL=C version="${1-}"
  local base="${version%%-rc.*}" rc="" part
  [[ ${#version} -le 64 && "$base" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || return 1
  # Match the updater's UInt64 limit without overflowing Bash's signed arithmetic.
  for part in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"; do
    if [[ ${#part} -gt 20 || ( ${#part} -eq 20 && "$part" > 18446744073709551615 ) ]]; then
      return 1
    fi
  done
  if [[ "$base" != "$version" ]]; then
    rc="${version#*-rc.}"
    [[ "$rc" =~ ^[1-9][0-9]{0,2}$ ]] || return 1
    (( rc <= 255 )) || return 1
  fi
  RELEASE_BASE="$base"
  RELEASE_RC="$rc"
  RELEASE_BUILD="$base${rc:+fc$rc}"
}
