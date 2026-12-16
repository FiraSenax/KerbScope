#!/bin/bash
# Query all shipped and build-time pins without executing the package manifest.
set -euo pipefail
cd "$(dirname "$0")/.."

for file in Package.swift .github/bandit/requirements.txt Resources/Installer/requirements.txt; do
  [[ -f "$file" && ! -L "$file" ]] || { echo "Missing or linked dependency file: $file" >&2; exit 1; }
done

# SwiftPM binary targets are absent from Package.resolved. Check the exact SDK
# version as a SwiftURL package in addition to the two hash-locked Python sets.
request="$(jq -cn --rawfile swift Package.swift \
    --rawfile bandit .github/bandit/requirements.txt \
    --rawfile installer Resources/Installer/requirements.txt '
  def pypi:
    [gsub("\\\\\r?\n"; " ") | split("\n")[] | select(test("^\\s*(#|$)") | not)
     | if test("^\\s*[A-Za-z0-9][A-Za-z0-9._-]*==[A-Za-z0-9.!+_-]+(\\s+--hash=sha256:[a-f0-9]{64})+\\s*$")
       then capture("^\\s*(?<name>[^=]+)==(?<version>\\S+)")
          | {package: {ecosystem: "PyPI", name: (.name | ascii_downcase | gsub("[-_.]+"; "-"))}, version}
       else error("Expected a version and SHA-256 pin for every Python dependency") end]
    | if length == 0 then error("Empty requirements file") else . end;
  def sparkle:
    ("\\.binaryTarget\\(\\s*name:\\s*\"Sparkle\",\\s*url:\\s*\"" +
     "https://github\\.com/sparkle-project/Sparkle/releases/download/" +
     "(?<version>[0-9]+\\.[0-9]+\\.[0-9]+)/Sparkle-for-Swift-Package-Manager\\.zip\"," +
     "\\s*checksum:\\s*\"[a-f0-9]{64}\"\\s*\\)") as $target
    | [capture($target; "g")]
    | if length != 1 then error("Expected a single pinned Sparkle SDK") else
        [{package: {ecosystem: "SwiftURL", name: "github.com/sparkle-project/Sparkle"}, version: .[0].version}]
      end;
  {queries: (($bandit | pypi) + ($installer | pypi) + ($swift | sparkle))}
')"

# Only public dependency names, ecosystems and versions leave the runner.
# Batch results are ordered. OSV returns an empty object for a clean package.
curl --disable --proto '=https' --fail --silent --show-error --retry 2 --max-time 30 \
  --header 'Content-Type: application/json' --data-binary "$request" \
  https://api.osv.dev/v1/querybatch |
  jq -er --argjson request "$request" '
    $request.queries as $pins
    | if (.results | type) != "array" or (.results | length) != ($pins | length)
      then error("Incomplete OSV response") else .results end
    | to_entries[]
    | $pins[.key] as $pin
    | "\($pin.package.name) \($pin.version)" as $name
    | if .value == {} or .value == {vulns: []} then "Checked \($name)"
      elif (.value.vulns | length) > 0 then error("\($name) has known advisories: \([.value.vulns[].id] | join(", "))")
      else error("Unrecognized OSV result for \($name)") end
  '
