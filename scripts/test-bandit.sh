#!/bin/bash
# Run the same check locally and in the required test job.
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

git ls-files -z -- '*.py' > "$stage/files"
files=()
while IFS= read -r -d '' file; do
  [[ -f "$file" && ! -L "$file" ]] || { echo "Expected a regular Python file: $file" >&2; exit 1; }
  files+=("$PWD/$file")
done < "$stage/files"
[[ -s "$stage/files" ]] || { echo "No tracked Python files." >&2; exit 1; }

python3 -I -m venv "$stage/env"
python="$stage/env/bin/python"
"$python" -I -m pip --isolated --disable-pip-version-check install --quiet --no-cache-dir \
  --only-binary=:all: --require-hashes -r .github/bandit/requirements.txt

status=0
"$python" -I -m bandit --quiet --severity-level all --confidence-level all \
  --format json --output "$stage/report.json" "${files[@]}" || status=$?

# Bandit can return success when a file fails to parse. Check coverage too.
jq -c '.errors[], (.results[] | {filename, line_number, test_id, issue_severity, issue_text})' "$stage/report.json"
jq -er --args '
  if .errors != [] or .results != [] then error("Bandit reported errors or findings")
  elif (.metrics | del(._totals) | keys) != ($ARGS.positional | sort) then error("Incomplete Bandit coverage")
  elif .metrics._totals.nosec != 0 then error("Specify a rule ID for each Bandit exception")
  else "Bandit scanned \($ARGS.positional | length) files, \(.metrics._totals.skipped_tests) reviewed exceptions"
  end' "${files[@]}" < "$stage/report.json"
exit "$status"
