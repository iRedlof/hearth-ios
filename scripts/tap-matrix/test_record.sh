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
CASES='{"groups":[{"id":"g","method":"m1","cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}'
echo "$CASES" > docs/tap-matrix/cases.json
echo '{"rows":{}}' > docs/tap-matrix/known-failing.json
git add -A; git commit -qm base; sha="$(git rev-parse HEAD)"; tree="$(git rev-parse "$sha^{tree}")"
h="$(printf 'a%.0s' $(seq 1 64))"
echo '{"anchors":1,"unmapped":0,"stagesCovered":1,"problems":[]}' > "$t/cov.json"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$sha" "$tree" "$h" "$h" "$h" > "$t/build.json"
echo '{"clean":true}' > "$t/clean.json"; echo '{"clean":false,"only":"testCpWidget00"}' > "$t/dirty.json"
res() { printf '{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"%s"}\n' "$1" > "$t/r.jsonl"; }
echo m1 > "$t/meant.txt"; echo '{"method":"m1","rc":0,"watchdog":false}' > "$t/methods.jsonl"
run() { rm -f "$t/out.json"; python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" \
          --out "$t/out.json" --build "$t/build.json" --mode "${1:-$t/clean.json}" --methods "$t/methods.jsonl" \
          --expected-methods "$t/meant.txt" >/dev/null; python3 -I -c '
import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x["result"] for x in r["rows"]}; print(r["result"], v["R-BUG"])' "$t/out.json"; }
check() { got="$(run "${3:-}")"; [ "$got" = "$1" ] && echo "ok   $2" || { echo "FAIL $2: got '$got', wanted '$1'"; exit 1; }; }
res passed;  check "failed unexpectedPass" "review 2: an open-bug row that passes is an unexpected pass, and the record fails"
res failed;  check "failed knownFailing"   "review 2: an open-bug row that fails is knownFailing (its bug), blocking without a ruling"
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999"}}}' > docs/tap-matrix/known-failing.json
res failed;  check "passed knownFailing"   "review 2: with the owner's ruling the known bug is allowed (and logged)"
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999","approval":"TF-9"}}}' > docs/tap-matrix/known-failing.json
res failed;  check "failed knownFailing"   "a known bug bound to a scope approval is NOT allowed in a full run"
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999"}}}' > docs/tap-matrix/known-failing.json
res failed;  check "failed knownFailing"   "review 3: a run with --only fails the record" "$t/dirty.json"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$(printf 'b%.0s' $(seq 1 40))" "$tree" "$h" "$h" "$h" > "$t/build.json"
res failed;  check "failed knownFailing"   "C1: a build from another commit fails the record"
# Review C2: a crashed, stopped or partial method never passes.
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$sha" "$tree" "$h" "$h" "$h" > "$t/build.json"
res failed;  check "passed knownFailing"   "C2: (control) a complete run with every method at exit 0 passes"
echo '{"method":"m1","rc":65,"watchdog":false}' > "$t/methods.jsonl"
res failed;  check "failed knownFailing"   "C2: a method whose xcodebuild exited non-zero fails the record"
echo '{"method":"m1","rc":0,"watchdog":true}' > "$t/methods.jsonl"
res failed;  check "failed knownFailing"   "C2: a method the watchdog stopped fails the record"
: > "$t/methods.jsonl"
res failed;  check "failed knownFailing"   "C2: a method with no exit status (crashed) fails the record"
echo '{"method":"m1","rc":0,"watchdog":false}' > "$t/methods.jsonl"
printf '{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n' > "$t/r.jsonl"
got="$(run)"; [ "${got%% *}" = "failed" ] && echo "ok   C2: a case with no result (a partial method) fails the record" || { echo "FAIL C2 partial: $got"; exit 1; }
printf '{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"failed"}\n' > "$t/r.jsonl"
got="$(run)"; [ "${got%% *}" = "failed" ] && echo "ok   C2: a case answered twice fails the record" || { echo "FAIL C2 duplicate: $got"; exit 1; }
printf '{"group":"g","case":"g#0","row":"R-BUG","target":"a","result":"passed"}\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"failed"}\n' > "$t/r.jsonl"
got="$(run)"; [ "${got%% *}" = "failed" ] && grep -q 'names g/R-BUG, not g/R-OK' "$t/out.json" \
  && echo "ok   C2: a result naming another row than its case's fails the record (for its own reason)" \
  || { echo "FAIL C2 row: $got"; exit 1; }
echo '{"groups":[{"id":"g","method":"m1","discover":{"rules":[{"row":"R-OK"}]},"cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}' > docs/tap-matrix/cases.json
res failed;  check "failed knownFailing"   "C2: a discovering group with no DISCOVERY result (it read nothing) fails the record"
printf '{"group":"g","row":"DISCOVERY","target":"labels","result":"passed"}\n' >> "$t/r.jsonl"
check "passed knownFailing"   "C2: with its DISCOVERY result it passes"
echo "$CASES" > docs/tap-matrix/cases.json; rm -f "$t/meant.txt"
res failed;  check "failed knownFailing"   "C2: a record with no list of the methods meant to run fails"
echo m1 > "$t/meant.txt"
# A substitute is a verdict only with its sign-off: unsigned, the row is notRun and the record fails.
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$sha" "$tree" "$h" "$h" "$h" > "$t/build.json"
printf '{"group":"g","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","row":"R-OK","target":"b","result":"passed"}\n' > "$t/r.jsonl"
echo '{"notAutomated":{"R-BUG":{"why":"w","substitute":true}}}' > docs/tap-matrix/cases.json
got="$(run)"; [ "$got" = "failed notRun" ] && echo "ok   an unsigned substitute is notRun (the record fails)" || { echo "FAIL unsigned: $got"; exit 1; }
echo '{"notAutomated":{"R-BUG":{"why":"w","substitute":true,"approval":{"by":"glimpse-82","date":"2026-12-20"}}}}' > docs/tap-matrix/cases.json
got="$(run)"; [ "$got" = "passed substitute" ] && echo "ok   a signed substitute is a verdict" || { echo "FAIL signed: $got"; exit 1; }
python3 -I -c 'import json,sys; a=json.load(open(sys.argv[1]))["approvals"]; assert a and a[0]["by"]=="glimpse-82" and a[0]["id"]=="R-BUG"' "$t/out.json" \
  && echo "ok   the record lists the sign-off in its approvals" || { echo "FAIL approvals"; exit 1; }
# A scoped run: only the scope's rows get verdicts; the rest are outOfScope, with the owner approval.
echo '{"notAutomated":{}}' > docs/tap-matrix/cases.json
cat > docs/tap-matrix/scopes.json <<'J'
{"s": {"rows": ["R-OK"], "surfaces": [], "outOfScope": "unchanged since TF 101, not gated",
       "approval": {"id": "TF-1", "text": "scoped gate approved by owner", "by": "owner", "date": "2026-12-20"}}}
J
printf '{"group":"g","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","row":"R-BUG","target":"b","result":"failed"}\n' > "$t/r.jsonl"
echo '{"clean":true,"scope":"s"}' > "$t/scoped.json"; rm -f "$t/out.json"
python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
  --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$t/methods.jsonl" --expected-methods "$t/meant.txt" >/dev/null
python3 -I -c '
import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x["result"] for x in r["rows"]}
assert r["result"]=="passed" and v=={"R-OK":"passed","R-BUG":"outOfScope"} and r["scope"]=="s" and r["scopeApproval"]["id"]=="TF-1", r
assert r["outOfScope"]["why"]=="unchanged since TF 101, not gated"' "$t/out.json" \
  && echo "ok   scoped: out-of-scope rows are outOfScope (their failures not gated); the approval is in the record" || { echo "FAIL scoped record"; exit 1; }
# Ruling B (2026-12-22): a scoped run doesn't tap out-of-scope rows: listed with counts, never passed.
scoped() { rm -f "$t/out.json"; python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
  --build "$t/build.json" --mode "$1" ${2:+--scope "$2"} --methods "$t/methods.jsonl" --expected-methods "$t/meant.txt" >/dev/null; }
says() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x for x in r["rows"]}; assert eval(sys.argv[2]), r' "$t/out.json" "$1" && echo "ok   $2" || { echo "FAIL $2"; exit 1; }; }
echo '{"groups":[{"id":"g","surface":"x","method":"m1","cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}' > docs/tap-matrix/cases.json
ok='{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}'
skip() { printf '{"group":"g","case":"%s","row":"%s","target":"b","result":"outOfScope","detail":"outOfScope, not tapped"}' "$1" "$2"; }
printf '%s\n%s\n{"group":"g","row":"RESET","target":"alarm state","result":"reset","detail":"cleared x"}\n' "$ok" "$(skip g#1 R-BUG)" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="passed" and v["R-BUG"]["result"]=="outOfScope" and v["R-BUG"]["notTapped"]==1 and r["outOfScopeNotTapped"]["count"]==1 and r["outOfScopeNotTapped"]["controls"][0]["result"]=="outOfScope, not tapped" and r["cases"]["total"]==1 and r["cases"]["passed"]==1' "scoped: a row not tapped is listed and counted, and is no pass"
says 'r["resets"]==[{"group":"g","detail":"cleared x"}]' "each alarm reset is in the record with what it cleared, and is no case"
printf '%s\n%s\n' "$(skip g#0 R-OK)" "$(skip g#1 R-BUG)" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and v["R-OK"]["result"]=="notRun" and any("skipped as out of scope, but it" in h["detail"] for h in r["harnessFaults"])' "scoped: an in-scope row can't be skipped"
printf '%s\n%s\n' "$ok" "$(skip g#1 R-NEW)" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and any(h["target"]=="b" for h in r["harnessFaults"])' "scoped: a skipped row the table doesn't have fails the record"
printf '%s\n' "$(skip g#1 R-BUG)" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and v["R-OK"]["result"]=="notRun"' "scoped: an in-scope row with no result fails the record"
printf '%s\n%s\n{"group":"g","row":"UNMAPPED-BUTTON","target":"New key","result":"failed"}\n' "$ok" "$(skip g#1 R-BUG)" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and r["drawnWithoutRow"][0]["target"]=="New key"' "scoped: a control with no row still fails the record"
printf '%s\n%s\n' "$ok" "$(skip g#1 R-BUG)" > "$t/r.jsonl"; scoped "$t/clean.json"
says 'r["result"]=="failed" and len(r["harnessFaults"])>=1' "a full run with any row skipped fails the record"
echo '{"notAutomated":{}}' > docs/tap-matrix/cases.json
echo '{"s": {"rows": ["R-OK"], "outOfScope": "x"}}' > docs/tap-matrix/scopes.json
python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" --out "$t/out2.json" \
  --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$t/methods.jsonl" --expected-methods "$t/meant.txt" >/dev/null && { echo "FAIL scoped with no approval wrote a record"; exit 1; } \
  || echo "ok   scoped: a scope with no owner approval writes no record"
echo "record: all writer tests passed"
