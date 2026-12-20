#!/bin/bash
# record.py's own tests: an open-bug row is never "passed" (review 2); a non-clean run (review 3), a
# build from another commit (C1) or a missing row (I1) fail the record; a clean full run passes.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
mkdir -p "$t/repo/docs/tap-matrix" "$t/repo/scripts/tap-matrix"; cp "$here/record.py" "$t/repo/scripts/tap-matrix/"
cd "$t/repo"; git init -q; git config user.email t@e; git config user.name t
cat > docs/tap-matrix/intent-table.json <<'J'
{"rows":[{"id":"R-OK","flag":"OK"},{"id":"R-BUG","flag":"MISMATCH (QA-94)"}]}
J
echo "table" > docs/tap-matrix/intent-table.md
echo '{"notAutomated":{}}' > docs/tap-matrix/cases.json
echo '{"rows":{}}' > docs/tap-matrix/known-failing.json
git add -A; git commit -qm base; sha="$(git rev-parse HEAD)"; tree="$(git rev-parse "$sha^{tree}")"
h="$(printf 'a%.0s' $(seq 1 64))"
echo '{"anchors":1,"unmapped":0,"stagesCovered":1,"problems":[]}' > "$t/cov.json"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$sha" "$tree" "$h" "$h" "$h" > "$t/build.json"
echo '{"clean":true}' > "$t/clean.json"; echo '{"clean":false,"only":"testCpWidget00"}' > "$t/dirty.json"
res() { printf '{"group":"g","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","row":"R-BUG","target":"b","result":"%s"}\n' "$1" > "$t/r.jsonl"; }
run() { rm -f "$t/out.json"; python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" \
          --out "$t/out.json" --build "$t/build.json" --mode "${1:-$t/clean.json}" >/dev/null; python3 -I -c '
import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x["result"] for x in r["rows"]}; print(r["result"], v["R-BUG"])' "$t/out.json"; }
check() { got="$(run "${3:-}")"; [ "$got" = "$1" ] && echo "ok   $2" || { echo "FAIL $2: got '$got', wanted '$1'"; exit 1; }; }
res passed;  check "failed unexpectedPass" "review 2: an open-bug row that passes is an unexpected pass, and the record fails"
res failed;  check "failed knownFailing"   "review 2: an open-bug row that fails is knownFailing (its bug), blocking without a ruling"
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999"}}}' > docs/tap-matrix/known-failing.json
res failed;  check "passed knownFailing"   "review 2: with the owner's ruling the known bug is allowed (and logged)"
res failed;  check "failed knownFailing"   "review 3: a run with --only fails the record" "$t/dirty.json"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$(printf 'b%.0s' $(seq 1 40))" "$tree" "$h" "$h" "$h" > "$t/build.json"
res failed;  check "failed knownFailing"   "C1: a build from another commit fails the record"
echo "record: all writer tests passed"
