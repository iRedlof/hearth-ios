#!/bin/bash
# The gate's own tests, in a throwaway git repo: a passing record covers its commit and its
# record-only child; a failing record, a later code change, a changed table, or no record are refused.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
cd "$t"; git init -q; git config user.email t@example.com; git config user.name t
mkdir -p docs/tap-matrix releases/ios
printf '| ID | Target | Expected | Today | Flag |\n|---|---|---|---|---|\n| R-1 | a | no-op | x | OK |\n' > docs/tap-matrix/intent-table.md
echo '{"rows":[{"id":"R-1"}]}' > docs/tap-matrix/intent-table.json
echo code > app.swift; git add -A; git commit -qm base
x="$(git rev-parse HEAD)"; th="$(shasum -a 256 docs/tap-matrix/intent-table.md | cut -d' ' -f1)"
rec() { printf '{"sha":"%s","result":"%s","harness":"1","cases":{"total":3,"passed":3,"failed":%s},"counts":{"passed":1},"coverage":{"unmapped":0},"drawnWithoutRow":[],"harnessFaults":[],"table":{"sha256":"%s","rows":1},"endedAt":"t"}\n' "$1" "$2" "$3" "$4"; }
expect() { if python3 -I "$here/check_record.py" "$2" --repo "$t" >/dev/null; then got=0; else got=1; fi
  [ "$got" = "$1" ] && echo "ok   $3" || { echo "FAIL $3 (exit $got, wanted $1)"; exit 1; }; }
expect 1 "$x" "no record is refused"
rec "$x" passed 0 "$th" > "releases/ios/$x.json"; git add -A; git commit -qm record; y="$(git rev-parse HEAD)"
expect 0 "$y" "a passing record covers its record-only child"
echo more >> app.swift; git commit -qam code; z="$(git rev-parse HEAD)"
expect 1 "$z" "a code change after the run is refused"
git checkout -q "$y"; rec "$x" failed 1 "$th" > "releases/ios/$x.json"; git commit -qam bad; expect 1 "$(git rev-parse HEAD)" "a failing record is refused"
git checkout -q "$y"; echo '| R-2 | b | no-op | x | OK |' >> docs/tap-matrix/intent-table.md; git commit -qam table
expect 1 "$(git rev-parse HEAD)" "a changed table is refused"
echo "check_record: all gate tests passed"
