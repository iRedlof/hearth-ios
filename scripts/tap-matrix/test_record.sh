#!/bin/bash
# record.py's own tests: an open-bug row is never "passed" (review 2); a non-clean run (review 3), a
# build from another commit (C1) or a missing row (I1) fail the record; a clean full run passes.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
mkdir -p "$t/repo/docs/tap-matrix" "$t/repo/scripts/tap-matrix"; cp "$here"/{record,symptoms,tile_times}.py "$t/repo/scripts/tap-matrix/"
# This test's own symptom rule in place of the real rows' (symptoms.py itself is tested in test_cases.sh).
cat >> "$t/repo/scripts/tap-matrix/symptoms.py" <<'P'
APPROVAL = "TF-1"
RULES = {"R-BUG": [dict(HOME, groups=["g"], target="b")]}
LIMITS = {"R-BUG": "a limit"}
SOURCES = {"R-BUG": [("app.swift", "^code", 1)]}
EXCEPTION_ROWS = ("R-BUG",)
P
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
echo '{"clean":true}' > "$t/clean.json"; echo '{"clean":false,"only":"testCpWidget00A"}' > "$t/dirty.json"
# The verdict tests below write only what they test: each result's number and method, the method's count, and (unless
# the test writes its own) what a pass sent, nothing, are added here.
rec() {
  python3 -I - "$t/r.jsonl" "$t/methods.jsonl" <<'P'
import json, sys
lines = [json.loads(x) for x in open(sys.argv[1]) if x.strip()]
for i, r in enumerate(lines):
    r.update(n=i + 1, method="m1")
    if r["result"] == "passed" and "facts" not in r: r.update(outcome="noop", facts={"sent": [], "opens": [], "rechecks": []})
open(sys.argv[1], "w").write("".join(json.dumps(r) + "\n" for r in lines))
ms = [dict(json.loads(x), stored=len(lines), faults=0) for x in open(sys.argv[2]) if x.strip()]
open(sys.argv[2], "w").write("".join(json.dumps(m) + "\n" for m in ms))
P
  python3 -I scripts/tap-matrix/record.py "$@"
}
res() { printf '{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"%s"}\n' "$1" > "$t/r.jsonl"; }
echo m1 > "$t/meant.txt"; echo '{"method":"m1","rc":0,"watchdog":false}' > "$t/methods.jsonl"
run() { rm -f "$t/out.json"; rec --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" \
          --out "$t/out.json" --build "$t/build.json" --mode "${1:-$t/clean.json}" --methods "$t/methods.jsonl" \
          --expected-methods "$t/meant.txt" >/dev/null; python3 -I -c '
import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x["result"] for x in r["rows"]}; print(r["result"], v["R-BUG"])' "$t/out.json"; }
check() { got="$(run "${3:-}")"; [ "$got" = "$1" ] && echo "ok   $2" || { echo "FAIL $2: got '$got', wanted '$1'"; exit 1; }; }
res passed;  check "failed unexpectedPass" "review 2: an open-bug row that passes is an unexpected pass, and the record fails"
res failed;  check "failed knownFailing"   "review 2: an open-bug row that fails is knownFailing (its bug), blocking without a ruling"
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999"}}}' > docs/tap-matrix/known-failing.json
res failed;  check "failed knownFailing"   "a known bug with a ruling and no scope approval is NOT allowed in a full run"
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999","approval":"TF-9"}}}' > docs/tap-matrix/known-failing.json
res failed;  check "failed knownFailing"   "a known bug bound to a scope approval is NOT allowed in a full run"
# The verdict tests below run with no open bug: only what each breaks may fail them.
echo '{"rows":[{"id":"R-OK","flag":"OK"},{"id":"R-BUG","flag":"OK"}]}' > docs/tap-matrix/intent-table.json
res passed;  check "failed passed"   "review 3: a run with --only fails the record" "$t/dirty.json"
res passed; sed -i.bak '1s/"result"/"practice":"named cases only, no sweep","result"/' "$t/r.jsonl"; check "failed passed" "one result of a practice run (named cases only) fails the record, though the run says it was clean"
res passed;  check "passed passed" "... and without it the same results pass"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$(printf 'b%.0s' $(seq 1 40))" "$tree" "$h" "$h" "$h" > "$t/build.json"
res passed;  check "failed passed"   "C1: a build from another commit fails the record"
# Review C2: a crashed, stopped or partial method never passes.
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$sha" "$tree" "$h" "$h" "$h" > "$t/build.json"
res passed;  check "passed passed"   "C2: (control) a complete run with every method at exit 0 passes"
echo '{"method":"m1","rc":65,"watchdog":false}' > "$t/methods.jsonl"
res passed;  check "failed passed"   "C2: a method whose xcodebuild exited non-zero fails the record"
echo '{"method":"m1","rc":0,"watchdog":true}' > "$t/methods.jsonl"
res passed;  check "failed passed"   "C2: a method the watchdog stopped fails the record"
: > "$t/methods.jsonl"
res passed;  check "failed passed"   "C2: a method with no exit status (crashed) fails the record"
echo '{"method":"m1","rc":0,"watchdog":false}' > "$t/methods.jsonl"
printf '{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n' > "$t/r.jsonl"
got="$(run)"; [ "${got%% *}" = "failed" ] && echo "ok   C2: a case with no result (a partial method) fails the record" || { echo "FAIL C2 partial: $got"; exit 1; }
printf '{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"passed"}\n' > "$t/r.jsonl"
got="$(run)"; [ "${got%% *}" = "failed" ] && echo "ok   C2: a case answered twice fails the record" || { echo "FAIL C2 duplicate: $got"; exit 1; }
printf '{"group":"g","case":"g#0","row":"R-BUG","target":"a","result":"passed"}\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"passed"}\n' > "$t/r.jsonl"
got="$(run)"; [ "${got%% *}" = "failed" ] && grep -q 'names g/R-BUG, not g/R-OK' "$t/out.json" \
  && echo "ok   C2: a result naming another row than its case's fails the record (for its own reason)" \
  || { echo "FAIL C2 row: $got"; exit 1; }
echo '{"groups":[{"id":"g","method":"m1","discover":{"rules":[{"row":"R-OK"}]},"cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}' > docs/tap-matrix/cases.json
res passed;  check "failed passed"   "C2: a discovering group with no DISCOVERY result (it read nothing) fails the record"
printf '{"group":"g","row":"DISCOVERY","target":"labels","result":"passed"}\n' >> "$t/r.jsonl"
check "passed passed"   "C2: with its DISCOVERY result it passes"
echo '{"groups":[{"id":"g","method":"m1","near":[{"row":"R-OK"}],"cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}' > docs/tap-matrix/cases.json
res passed;  check "failed passed"   "QA-177: a near-key group that never read its card fails the record"
printf '{"group":"g","row":"DISCOVERY","target":"near","result":"passed"}\n' >> "$t/r.jsonl"
check "passed passed"   "QA-177: with its card read it passes"
echo '{"groups":[{"id":"g","method":"m1","onlyKeys":["a"],"cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}' > docs/tap-matrix/cases.json
res passed;  check "failed passed"   "a stage whose full list of keys was never read fails the record"
printf '{"group":"g","row":"DISCOVERY","target":"keys","result":"passed"}\n' >> "$t/r.jsonl"
check "passed passed"   "with its list of keys read it passes"
echo "$CASES" > docs/tap-matrix/cases.json; rm -f "$t/meant.txt"
res passed;  check "failed passed"   "C2: a record with no list of the methods meant to run fails"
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
# A row nothing tapped: only by its own ruling until its day, never as passed or a substitute; the record names it with the ruling's words.
said() { printf '{"notAutomated":{"R-BUG":{"why":"w","substitute":%s,"approval":{"by":"glimpse-82","date":"2026-12-20"},"exception":{"by":"glimpse-82","date":"%s","until":"%s","ruling":"NOT tapped"}}}}\n' "$3" "$1" "$2" > docs/tap-matrix/cases.json; }
today="$(date -u +%Y-%m-%d)"
said 2026-12-20 "$today" false; got="$(run)"; [ "$got" = "passed not tapped (exception)" ] || { echo "FAIL an exception on its last day: $got"; exit 1; }
python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); assert [(e["id"], e["ruling"], e["result"]) for e in r["exceptions"]] == [("R-BUG", "NOT tapped", "not tapped (exception)")] and not r["approvals"] and not r["overrides"] and r["counts"].get("passed") == 1 and not r["counts"].get("substitute"), r["counts"]' "$t/out.json"
echo "ok   an untapped row with its exception is recorded as not tapped, with the ruling, and counted as nothing else"
said 2026-12-20 "$today" true; got="$(run)"; [ "$got" = "passed not tapped (exception)" ] && echo "ok   also when it says it is a substitute" || { echo "FAIL a substitute with an exception: $got"; exit 1; }
said 2026-12-20 2026-12-21 false; got="$(run)"; [ "$got" = "failed notRun" ] && echo "ok   after its last day the row is notRun (the record fails)" || { echo "FAIL a late exception: $got"; exit 1; }
said 2999-01-01 2999-01-02 false; got="$(run)"; [ "$got" = "failed notRun" ] && echo "ok   before its day too" || { echo "FAIL an early exception: $got"; exit 1; }
echo '{"notAutomated":{"R-BUG":{"why":"w","exception":{"by":"glimpse-82"}}}}' > docs/tap-matrix/cases.json; got="$(run)"
[ "$got" = "failed notRun" ] && echo "ok   an exception without its ruling and days is none" || { echo "FAIL half an exception: $got"; exit 1; }
# A scoped run: only the scope's rows get verdicts; the rest are outOfScope, with the owner approval.
echo '{"notAutomated":{}}' > docs/tap-matrix/cases.json
cat > docs/tap-matrix/scopes.json <<'J'
{"s": {"rows": ["R-OK"], "surfaces": [], "outOfScope": "unchanged since TF 101, not gated",
       "approval": {"id": "TF-1", "text": "scoped gate approved by owner", "by": "owner", "date": "2026-12-20"}}}
J
printf '{"group":"g","row":"R-OK","target":"a","result":"passed"}\n{"group":"g","row":"R-BUG","target":"b","result":"failed"}\n' > "$t/r.jsonl"
echo '{"clean":true,"scope":"s"}' > "$t/scoped.json"; rm -f "$t/out.json"
rec --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
  --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$t/methods.jsonl" --expected-methods "$t/meant.txt" >/dev/null
python3 -I -c '
import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x["result"] for x in r["rows"]}
assert r["result"]=="passed" and v=={"R-OK":"passed","R-BUG":"outOfScope"} and r["scope"]=="s" and r["scopeApproval"]["id"]=="TF-1", r
assert r["outOfScope"]["why"]=="unchanged since TF 101, not gated"' "$t/out.json" \
  && echo "ok   scoped: out-of-scope rows are outOfScope (their failures not gated); the approval is in the record" || { echo "FAIL scoped record"; exit 1; }
# Ruling B (2026-12-22): a scoped run doesn't tap out-of-scope rows: listed with counts, never passed.
scoped() { rm -f "$t/out.json"; rec --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
  --build "$t/build.json" --mode "$1" ${2:+--scope "$2"} --methods "$t/methods.jsonl" --expected-methods "$t/meant.txt" >/dev/null; }
says() { python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); v={x["id"]:x for x in r["rows"]}; assert eval(sys.argv[2]), r' "$t/out.json" "$1" && echo "ok   $2" || { echo "FAIL $2"; exit 1; }; }
echo '{"groups":[{"id":"g","surface":"x","method":"m1","cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]}],"notAutomated":{}}' > docs/tap-matrix/cases.json
ok='{"group":"g","case":"g#0","row":"R-OK","target":"a","result":"passed"}'
skip() { printf '{"group":"g","case":"%s","row":"%s","target":"b","result":"outOfScope","detail":"outOfScope, not tapped"}' "$1" "$2"; }
printf '%s\n%s\n' "$ok" "$(skip g#1 R-BUG)" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="passed" and v["R-BUG"]["result"]=="outOfScope" and v["R-BUG"]["notTapped"]==1 and r["outOfScopeNotTapped"]["count"]==1 and r["outOfScopeNotTapped"]["controls"][0]["result"]=="outOfScope, not tapped" and r["cases"]["total"]==1 and r["cases"]["passed"]==1' "scoped: a row not tapped is listed and counted, and is no pass"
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
# A known-failing row may fail in one way only (review of d140f8d2): its approved symptom, in full.
CASES1='{"groups":[{"id":"g","surface":"x","method":"m1","cases":[{"id":"g#0","row":"R-OK"},{"id":"g#1","row":"R-BUG"}]%s}],"notAutomated":{}}'
printf "$CASES1" "" > docs/tap-matrix/cases.json; cp docs/tap-matrix/scopes.json "$t/scopes.keep"; cp docs/tap-matrix/known-failing.json "$t/known.keep"
echo '{"s": {"rows": ["R-OK","R-BUG"], "surfaces": [], "outOfScope": "x", "approval": {"id": "TF-1", "text": "ok", "by": "owner", "date": "2026-12-20"}}}' > docs/tap-matrix/scopes.json
echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999","approval":"TF-1"}}}' > docs/tap-matrix/known-failing.json
echo '{"rows":[{"id":"R-OK","flag":"OK"},{"id":"R-BUG","flag":"MISMATCH (QA-94)"}]}' > docs/tap-matrix/intent-table.json
sha0="$sha"; build() { sha="$(git rev-parse HEAD)"; tree="$(git rev-parse "$sha^{tree}")"; printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$sha" "$tree" "$h" "$h" "$h" > "$t/build.json"; }
echo code > app.swift; git add app.swift; git commit -qm source; build
FACTS='"tapped":true,"front":"hearth","screen":"home","sent":[],"opens":[]'
bug() { printf '%s\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"failed"%s}\n' "$ok" "$1" > "$t/r.jsonl"; }
bug ",\"facts\":{$FACTS}"; scoped "$t/scoped.json" s
says 'r["result"]=="passed" and v["R-BUG"]["result"]=="knownFailing" and v["R-BUG"]["limit"]=="a limit" and v["R-BUG"]["failures"][0]["facts"]["screen"]=="home" and r["cases"]=={"total":2,"passed":1,"failed":0,"knownFailing":1}' "symptom: (control) the exact approved failure is allowed, listed with its facts and limit, and counted apart"
refused() { scoped "$t/scoped.json" s; says 'r["result"]=="failed" and v["R-BUG"]["result"]=="failed"' "symptom: $1 fails the record"; }
bug ""; refused "a failure with no facts (HARNESS FAULT, a crash, a missing widget)"
bug ",\"facts\":{$(sed 's/"sent":\[\]/"sent":["lock.unlock"]/' <<<"$FACTS")}"; refused "a tap that unlocks the door"
bug ",\"facts\":{$FACTS,\"fault\":\"base not shown\"}"; refused "a harness fault"
bug ",\"facts\":{${FACTS/home/alarm}}"; refused "another screen"
bug ",\"facts\":{${FACTS/hearth/com.apple.Maps}}"; refused "another app in front"
bug ",\"facts\":{$FACTS}"; printf '{"group":"g","row":"R-BUG","target":"c","result":"failed"}\n' >> "$t/r.jsonl"; refused "the symptom beside a failure of another kind"
bug ",\"facts\":{$FACTS}"; echo other > app.swift; git commit -qam moved; build; refused "a source that no longer gives the symptom"
echo code > app.swift; git commit -qam back; build
cp docs/tap-matrix/known-failing.json "$t/bound"; echo '{"rows":{"R-BUG":{"bug":"QA-94","ruling":"F-999"}}}' > docs/tap-matrix/known-failing.json
bug ",\"facts\":{$FACTS}"; refused "the symptom of a row whose ruling names no scope approval"; cp "$t/bound" docs/tap-matrix/known-failing.json
bug ",\"facts\":{$FACTS}"; scoped "$t/clean.json"; says 'r["result"]=="failed" and v["R-BUG"]["result"]=="knownFailing"' "symptom: none is allowed in a full run"
printf '%s\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"passed"}\n' "$ok" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and v["R-BUG"]["result"]=="unexpectedPass"' "symptom: a known bug that passes is an unexpected pass"
# A reset means a tap sent an alarm, lock or garage command.
cp "$t/known.keep" docs/tap-matrix/known-failing.json
echo '{"rows":[{"id":"R-OK","flag":"OK"},{"id":"R-BUG","flag":"OK"}]}' > docs/tap-matrix/intent-table.json
fine="$ok"$'\n{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"passed"}'
rst() { printf '%s\n{"group":"g","row":"RESET","target":"alarm state","result":"reset","detail":"cleared x","facts":{"sent":[%s],"expected":[%s]}}\n' "$fine" "$1" "$2" > "$t/r.jsonl"; }
rst '"lock.unlock"' '"lock.unlock"'; scoped "$t/clean.json"
says 'r["result"]=="passed" and r["resets"]==[{"group":"g","detail":"cleared x","facts":{"sent":["lock.unlock"],"expected":["lock.unlock"]}}]' "reset: (control) a full run's own expected command; it is in the record with what it cleared, and is no case"
scoped "$t/scoped.json" s; says 'r["result"]=="failed" and "nothing in this run may" in r["harnessFaults"][0]["detail"]' "reset: any reset fails a scoped run"
rst '"lock.unlock"' ''; scoped "$t/clean.json"; says 'r["result"]=="failed"' "reset: a command its case doesn't expect fails a full run"
rst '"lock.unlock","lock.unlock"' '"lock.unlock"'; scoped "$t/clean.json"; says 'r["result"]=="failed"' "reset: the expected command sent twice fails a full run"
printf '%s\n{"group":"g","row":"RESET","target":"alarm state","result":"reset"}\n' "$fine" > "$t/r.jsonl"; scoped "$t/clean.json"; says 'r["result"]=="failed"' "reset: one that doesn't say what was sent fails"
# A pass sent and opened only what its case declares (review of 7f18434f, A): judged again from cases.json.
SENDS='{"groups":[{"id":"g","surface":"x","method":"m1","discover":{"rules":[{"match":"^Checked","row":"R-OK","expect":{"outcome":"reads"}}]},"cases":[{"id":"g#0","row":"R-OK","expect":{"outcome":"opensUrl","url":"hearth://brain-page"}},{"id":"g#1","row":"R-BUG","expect":{"outcome":"sends","command":"join"}}]}],"notAutomated":{}}'
echo "$SENDS" > docs/tap-matrix/cases.json
tap() {   # the last argument, if given: what each command named (else none)
  local named="${6:-$(sed 's/"[a-zA-Z]*"/"none"/g' <<<"$4")}"
  printf '{"group":"g","case":"%s","row":"%s","target":"key K","result":"passed","outcome":"%s","facts":{"sent":[%s],"opens":[%s],"rechecks":[],"chargers":[%s]}}\n' "$1" "$2" "$3" "$4" "$5" "$named"; }
page='"hearth://brain-page"'; read_='{"group":"g","row":"DISCOVERY","target":"labels","result":"passed"}'
{ tap g#0 R-OK opensUrl "" "$page"; tap g#1 R-BUG sends '"join"' ""; echo "$read_"; } > "$t/r.jsonl"; scoped "$t/clean.json"
says 'r["result"]=="passed" and [(x["case"], x["facts"]["sent"], x["facts"]["opens"]) for x in r["sentOrOpened"]]==[("g#0",[],["hearth://brain-page"]),("g#1",["join"],[])]' "sends: (control) what each case declares; the record lists every tap that sent or opened"
undeclared() { echo "$read_" >> "$t/r.jsonl"; scoped "$t/clean.json"; says 'r["result"]=="failed" and any("'"$2"'" in h["detail"] for h in r["harnessFaults"])' "sends: $1"; }
{ tap g#0 R-OK opensUrl '"leave"' "$page"; tap g#1 R-BUG sends '"join"' ""; } > "$t/r.jsonl"; undeclared "Sign in that also sent leave can't pass" "it sent ['leave']"
{ tap g#0 R-OK opensUrl "" "$page,\"tesla://\""; tap g#1 R-BUG sends '"join"' ""; } > "$t/r.jsonl"; undeclared "nor one that opened another app" "tesla"
{ tap g#0 R-OK opensUrl "" "$page"; tap g#1 R-BUG sends '"join","join"' ""; } > "$t/r.jsonl"; undeclared "nor a send made twice" "not exactly what the case declares"
{ tap g#0 R-OK opensUrl "" "$page"; tap g#1 R-BUG sends '"join"' "" '"wrong"'; } > "$t/r.jsonl"; undeclared "nor one that names another charger" "not exactly what the case declares"
{ tap g#0 R-OK opensUrl "" "$page"; echo '{"group":"g","case":"g#1","row":"R-BUG","target":"b","result":"passed","outcome":"sends","facts":null}'; } > "$t/r.jsonl"; undeclared "nor a pass with no facts" "a pass with no facts"
{ tap g#0 R-OK opensUrl "" "$page"; tap g#1 R-BUG sends '"join"' ""; echo '{"group":"g","row":"R-OK","target":"text Front door","result":"passed","outcome":"reads","facts":{"sent":[],"opens":[],"rechecks":[]}}'; } > "$t/r.jsonl"; undeclared "nor a discovered pass no rule of its card expects" "no case or rule"
# Each group answers for its own gated keys, and each method has one exit status.
printf "$CASES1" ',"gated":[{"row":"R-OK","label":"Check again","target":"^button Check again( |$)","ruling":"r"}]' > docs/tap-matrix/cases.json
printf '%s\n' "$fine" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and any("no result for its gated key (R-OK)" in h["detail"] for h in r["harnessFaults"])' "gated: a card without its own gated key fails, whatever the row's other results"
printf '%s\n{"group":"other","row":"R-OK","target":"button Check again","result":"passed"}\n' "$fine" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and any("gated key" in h["detail"] for h in r["harnessFaults"])' "gated: another group's key doesn't stand for it"
printf '%s\n{"group":"g","row":"R-OK","target":"button Check again (1 of 2)","result":"passed"}\n' "$fine" > "$t/r.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="passed"' "gated: (control) with its own result it passes"
echo '{"method":"m1","rc":65,"watchdog":false}' > "$t/methods.jsonl"; echo '{"method":"m1","rc":0,"watchdog":false}' >> "$t/methods.jsonl"; scoped "$t/scoped.json" s
says 'r["result"]=="failed" and any("2 exit statuses" in h["detail"] for h in r["harnessFaults"])' "two exit statuses for one method fail the record (the first was a failure)"
echo '{"method":"m1","rc":0,"watchdog":false}' > "$t/methods.jsonl"
git reset -q --hard "$sha0"; build; cp "$t/scopes.keep" docs/tap-matrix/scopes.json; cp "$t/known.keep" docs/tap-matrix/known-failing.json
echo '{"rows":[{"id":"R-OK","flag":"OK"},{"id":"R-BUG","flag":"MISMATCH (QA-94)"}]}' > docs/tap-matrix/intent-table.json
echo '{"notAutomated":{}}' > docs/tap-matrix/cases.json
echo '{"s": {"rows": ["R-OK"], "outOfScope": "x"}}' > docs/tap-matrix/scopes.json
rec --sha "$sha" --results "$t/r.jsonl" --coverage "$t/cov.json" --out "$t/out2.json" \
  --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$t/methods.jsonl" --expected-methods "$t/meant.txt" >/dev/null && { echo "FAIL scoped with no approval wrote a record"; exit 1; } \
  || echo "ok   scoped: a scope with no owner approval writes no record"
# No result is ever lost (rerun L, 2026-12-22): a method's results come from the harness's own file, checked
# line by line against the log. sim_session.sh itself runs here, with a stub Simulator and a stub xcodebuild
# that plays the harness: $PLAY/log is its output, $PLAY/file its result file, $PLAY/rc its exit.
s="$t/session"; bin="$s/bin"; play="$s/play"; mkdir -p "$bin" "$play" "$s/ev" "$s/w"; export PLAY="$play"
# A Simulator that stops and starts as it is told ($PLAY/state), or stays as it is ($STUCK).
cat > "$bin/xcrun" <<'X'
#!/bin/bash
case "$*" in
  *"list devices"*) echo "{\"devices\":{\"iOS\":[{\"udid\":\"U-1\",\"name\":\"tapmatrix-r1\",\"state\":\"$(cat "$PLAY/state")\",\"isAvailable\":true}]}}" ;;
  *get_app_container*groups*) printf 'group.com.rohit.hearth\t%s\n' "$PLAY/group" ;;
  "simctl shutdown "*) [ -n "${STUCK:-}" ] || echo Shutdown > "$PLAY/state" ;;
  "simctl boot "*) echo Booted > "$PLAY/state" ;;
esac
exit 0
X
echo Booted > "$play/state"; mkdir -p "$play/group"
printf '#!/bin/bash\ncat "$PLAY/log"\n[ -f "$PLAY/file" ] && cp "$PLAY/file" "$TEST_RUNNER_TAPMATRIX_RESULTS"\nexit "$(cat "$PLAY/rc")"\n' > "$bin/xcodebuild"
printf '#!/bin/bash\n[ "$1" = -b ] && shift\nexec "$@"\n' > "$bin/taskpolicy"; printf '#!/bin/bash\n/bin/sleep 0.1\n' > "$bin/sleep"; printf '#!/bin/bash\n' > "$bin/sync"   # the session's 5 s poll and disk sync
printf '#!/bin/bash\necho "{}"\n' > "$bin/plutil"
printf '#!/bin/bash\necho "{\\"ok\\": true}"\n' > "$bin/curl"; echo $$ > "$s/w/stub.pid"   # a stub that runs and answers (the real one: test_shard_path.sh)
chmod +x "$bin"/*
echo U-1 > "$s/w/udid"; echo http://127.0.0.1:1 > "$s/w/stub.url"; echo "$s/ev/stub-log.jsonl" > "$s/w/stub.log-path"
cat > docs/tap-matrix/cases.json <<'J'
{"groups":[{"id":"w","surface":"widget","method":"testW","seed":{},"discover":{"rules":[{"row":"R-OK"}]},"cases":[]}],"notAutomated":{}}
J
cat > docs/tap-matrix/scopes.json <<'J'
{"s": {"rows": ["R-OK"], "surfaces": [], "outOfScope": "x", "approval": {"id": "TF-1", "text": "ok", "by": "owner", "date": "2026-12-20"}}}
J
cat > "$s/play.py" <<'P'
# The harness's two outputs for a list of results, then damaged as the test says.
import json, os, sys
play, damage = sys.argv[1], sys.argv[2]
D = {"group": "w", "row": "DISCOVERY", "target": "labels", "result": "passed", "detail": "17 labels"}
OK = {"group": "w", "row": "R-OK", "target": "key A", "result": "passed", "outcome": "noop", "facts": {"sent": [], "opens": [], "rechecks": []}, "detail": "x" * 3000}
BAD = {"group": "w", "row": "R-OK", "target": "key B", "result": "failed", "detail": "y" * 3000}
MISSING = {"group": "w", "row": "*", "target": "locate Hallway", "result": "failed", "detail": "the widget isn't on the Home Screen (texts drawn: " + "z" * 1500}
rows = {"missing": [MISSING], "missing-rc0": [MISSING], "none": []}.get(damage, [D, OK, BAD] if damage.startswith("bad") else [D, OK])
rows = [dict(r, n=i + 1) for i, r in enumerate(rows)]
file = [json.dumps(r) for r in rows]
log = ["Test Case started"] + ["2026 Runner[1:2] TAPMATRIX-RESULT " + json.dumps({k: r[k] for k in ("n", "group", "row", "result")}) for r in rows]
failed = sum(r["result"] == "failed" for r in rows)
end = ["2026 Runner[1:2] TAPMATRIX-END " + json.dumps({"method": "testW", "count": len(rows), "failed": failed, "unexpected": failed, "launches": 13 if damage == "launches" else 3})]
if damage == "end-failed": end[0] = end[0].replace('"failed": 0', '"failed": 1')
if damage == "end-old": end = ["x TAPMATRIX-END " + json.dumps({"method": "testW", "count": len(rows), "unexpected": failed})]
rc = 65 if failed and not damage.endswith("rc0") else 0
if damage == "old-cut":        # as L was: the whole result in one log line, cut; nothing else says so
    r = dict(MISSING); log, end, file, rc = ["x TAPMATRIX-RESULT " + json.dumps(r)[:1000]], [], [json.dumps(r)], 0
if damage == "log-cut": log[-1] = log[-1][:-9]
if damage == "file-cut": file[-1] = file[-1][:1000]
if damage == "file-short": file.pop()
if damage == "log-short": log.pop()
if damage == "bad-lost-both-rc0": file.pop(); log.pop()                 # the end count still says 3
if damage == "crash": file[-1] = file[-1][:700]; end = []; rc = 65      # died while writing a long line
if damage == "watchdog": file[-1] = file[-1][:700]; log[-1] = log[-1][:60]; end = []; rc = 143
if damage == "crash-rc0": file[-1] = file[-1][:700]; log[-1] = log[-1][:60]; end = []
if damage == "no-file": file = None
if damage == "swapped": log[-1] = log[-1].replace("passed", "failed")
open(play + "/log", "w").write("\n".join(log + end) + "\n"); open(play + "/rc", "w").write(str(rc))
if os.path.exists(play + "/file"): os.remove(play + "/file")
if file is not None: open(play + "/file", "w").write("\n".join(file) + ("\n" if file and not damage.startswith(("crash", "watchdog")) else ""))
P
session() {   # session <method>: what sim_session.sh's method step does with $PLAY; $code is its exit
  : > "$s/r.jsonl"; : > "$s/w/methods.jsonl"; echo "$1" > "$s/w/expected-methods.txt"; code=0
  : > "$s/ev/stub-log.jsonl"; echo 0 > "$s/w/stop.mark"; rm -f "$s/ev/STOPPED"   # the stub step's: a home nobody asked anything, read up to here (stop_rule.py)
  out="$(env PATH="$bin:$PATH" TAPMATRIX_WORK="$s/w" TAPMATRIX_EVIDENCE="$s/ev" TAPMATRIX_RESULTS_FILE="$s/r.jsonl" TAPMATRIX_XCTESTRUN=x TAPMATRIX_RUN=r1 \
    TAPMATRIX_SHORT=x TAPMATRIX_DEVICE=x TAPMATRIX_ONLY= TAPMATRIX_APP=x bash "$SESSION" method "$@" 2>&1)" || code=$?
}
SESSION="${SESSION:-$here/sim_session.sh}"
judged() {   # judged <damage> <want exit 0|1|86> <want record> <words in the session's log> <label>; 86: the stop rule couldn't read the harness's own file
  local stop=0
  python3 -I "$s/play.py" "$play" "$1"; session testW; case "$code" in 0|86) ;; *) code=1 ;; esac
  [ "$2" != 86 ] || stop=1
  rm -f "$t/out.json"; python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$s/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
    --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$s/w/methods.jsonl" --expected-methods "$s/w/expected-methods.txt" >/dev/null
  got="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' "$t/out.json")"
  if [ "$code" = "$2" ] && [ "$got" = "$3" ] && grep -q -- "$4" <<<"$out" && [ "$(grep -c "STOP: can't be checked: JSONDecodeError" <<<"$out")" = $stop ] && [ "$(grep -c "STOP:" <<<"$out")" = $stop ]; then echo "ok   $5"
  else echo "FAIL $5: exit $code, record $got, log: $out"; exit 1; fi
}
judged fine 0 passed "testW: 2 passed, 0 failed" "results: (control) 3,000-character results are stored whole, and the record passes"
grep -q 'xxxxxxxxxx' "$s/r.jsonl" && [ -f "$s/ev/logs/runner-testW.jsonl" ] && echo "ok   results: the whole detail is stored, and the harness's own file kept with the evidence" || { echo "FAIL detail"; exit 1; }
judged old-cut 1 failed "LOST" "results: rerun L's own case (a failed result cut in the log, exit 0) fails the method and the record"
judged missing 1 failed "0 passed, 1 failed" "results: a missing widget is a stored failure"
judged missing-rc0 1 failed "but xcodebuild exited 0" "results: a recorded failure with exit 0 fails the method"
judged none 1 failed "no result at all" "results: a method with no result fails, and the log says so"
judged log-cut 1 failed "don't parse" "results: a log line that doesn't parse fails the method"
judged file-cut 86 failed "don't parse" "results: a stored line that doesn't parse fails the method"
judged file-short 1 failed "3 results logged, 2 stored\|2 results logged, 1 stored" "results: a result logged and not stored fails the method"
judged log-short 1 failed "1 results logged, 2 stored" "results: a result stored and not logged fails the method"
judged bad-lost-both-rc0 1 failed "the end line says 3 results" "results: a failed result missing from both is caught by the end count"
judged crash 86 failed "didn't finish" "results: a crash in the middle of a long line fails the method"
judged crash-rc0 86 failed "didn't finish" "results: the same with exit 0 fails the method"
judged watchdog 86 failed "didn't finish" "results: a stop in the middle of a long line fails the method"
judged no-file 1 failed "2 results logged, 0 stored" "results: no result file fails the method"
judged launches 1 failed "13 app launches" "results: more app launches than 12 in one method fails it"
judged end-failed 1 failed "the end line says 1 failed, the results say 0" "results: the end line's failed count must match"
judged end-old 1 failed "None failed" "results: an end line with no failed count fails the method"
judged swapped 1 failed "same results" "results: a verdict that differs between log and file fails the method"
# Safety alerts left on by a method are off again before the next one starts; without the App Group's folder no method starts.
switch="$play/group/Library/Preferences/group.com.rohit.hearth.plist"; mkdir -p "${switch%/*}"
python3 -I -c 'import plistlib, sys; plistlib.dump({"houseFeatures.safetyEnabled": True, "widget.blankTaps": 7}, open(sys.argv[1], "wb"))' "$switch"
python3 -I "$s/play.py" "$play" fine; session testW
[ "$code" = 0 ] && grep -q "Safety alerts off for this method, left on by an earlier one" <<<"$out" && python3 -I -c 'import plistlib, sys; assert plistlib.load(open(sys.argv[1], "rb")) == {"widget.blankTaps": 7}' "$switch" \
  && echo "ok   Safety alerts left on by an earlier method are off again, nothing else is touched, and the log says so" || { echo "FAIL safety alerts: $code $out"; exit 1; }
session testW; [ "$code" = 0 ] && ! grep -q "Safety alerts" <<<"$out" && echo "ok   (control) off already: nothing said" || { echo "FAIL safety alerts, off: $code $out"; exit 1; }
python3 -I -c 'import plistlib, sys; plistlib.dump({"houseFeatures.safetyEnabled": True}, open(sys.argv[1], "wb"))' "$switch"; cp "$switch" "$t/switch.was"
rm -f "$s/w/test-testW.log"; STUCK=1 session testW
[ "$code" = 1 ] && grep -q "NOT STARTED: the Simulator didn't shut down (it says: Booted)" <<<"$out" && cmp -s "$switch" "$t/switch.was" && [ ! -s "$s/w/methods.jsonl" ] && [ ! -e "$s/w/test-testW.log" ] \
  && echo "ok   a Simulator that stays up: its settings aren't touched and the method isn't started" || { echo "FAIL safety alerts, still up: $code $out"; exit 1; }
session testW; [ "$code" = 0 ] && grep -q "left on by an earlier one" <<<"$out" && echo "ok   (control) the same one, once it stops" || { echo "FAIL safety alerts, control: $code $out"; exit 1; }
rm -f "$s/w/test-testW.log"; mv "$play/group" "$play/gone"; session testW; mv "$play/gone" "$play/group"
[ "$code" = 1 ] && grep -q "NOT STARTED: Safety alerts couldn't be set" <<<"$out" && [ ! -s "$s/w/methods.jsonl" ] && [ ! -s "$s/r.jsonl" ] && [ ! -e "$s/w/test-testW.log" ] \
  && echo "ok   the switch can't be set: the method isn't started, and has no result" || { echo "FAIL safety alerts, no folder: $code $out"; exit 1; }
python3 -I "$s/play.py" "$play" none; echo "Test passed" > "$play/log"; session testSelfX
[ "$code" = 0 ] && grep -q "testSelfX: 0 passed, 0 failed" <<<"$out" && echo "ok   results: a self-test needs no results" || { echo "FAIL self-test: $code $out"; exit 1; }
# The wait for a calm machine (settle.sh): only when the shard names a record for it, and before the tests, never beside them.
printf '#!/bin/bash\necho "{ $LOAD 1 1 }"\n' > "$bin/sysctl"; chmod +x "$bin/sysctl"
python3 -I "$s/play.py" "$play" fine; LOAD=500 session testW
[ "$code" = 0 ] && ! grep -q settle <<<"$out" && echo "ok   settle: this Mac's runs don't wait, at any load" || { echo "FAIL settle on this Mac: $code $out"; exit 1; }
rm -f "$s/settle.jsonl" "$s/w/test-testW.log"; LOAD=500 session testW "$s/settle.jsonl"
[ "$code" = 75 ] && [ ! -s "$s/w/methods.jsonl" ] && [ ! -s "$s/r.jsonl" ] && [ ! -e "$s/w/test-testW.log" ] && [ "$(wc -l < "$s/settle.jsonl" | tr -d ' ')" = 41 ] \
  && echo "ok   settle: a machine that isn't calm: 40 looks, then no test is started and nothing is recorded as a result" || { echo "FAIL settle, restless: $code $out"; exit 1; }
rm -f "$s/settle.jsonl"; LOAD=12 session testW "$s/settle.jsonl"
[ "$code" = 0 ] && grep -q "testW: 2 passed" <<<"$out" && grep -q '"settled":true,"looks":2' "$s/settle.jsonl" && echo "ok   settle: a calm one runs its test as ever" || { echo "FAIL settle, calm: $code $out"; exit 1; }
[ "$(grep -c '"method":"testW","during":true,"at":[0-9]*,"load":"12"' "$s/settle.jsonl")" = 1 ] && tail -1 "$s/settle.jsonl" | grep -q during && echo "ok   settle: the load as the tests start is kept" || { echo "FAIL settle, during: $(cat "$s/settle.jsonl")"; exit 1; }
# A test of 65 s by a clock of its own (each look at the time is 13 s later): the load every 30 s.
printf '#!/bin/bash\n[ "$*" = +%%s ] || exec /bin/date "$@"\nn=$(($(cat "$PLAY/clock") + 13)); echo $n | tee "$PLAY/clock"\n' > "$bin/date"; chmod +x "$bin/date"
mv "$bin/xcodebuild" "$s/xcodebuild"; printf '#!/bin/bash\n/bin/sleep 2\nexec "%s/xcodebuild"\n' "$s" > "$bin/xcodebuild"; chmod +x "$bin/xcodebuild"
echo 1000 > "$play/clock"; rm -f "$s/settle.jsonl"; LOAD=12 session testW "$s/settle.jsonl"
python3 -I -c 'import json,sys; at=[d["at"] for d in map(json.loads, open(sys.argv[1])) if "during" in d]; sys.exit(not (len(at) > 2 and all(30 <= b - a <= 65 for a, b in zip(at, at[1:]))))' "$s/settle.jsonl" && [ "$code" = 0 ] \
  && echo "ok   settle: ... and about every 30 s while they run" || { echo "FAIL settle, every 30 s: $code $(cat "$s/settle.jsonl")"; exit 1; }
# An xcodebuild that hangs after the method's last line, its suite never ended (2026-12-23): stopped soon, every result kept, the method failed, the next
# one started. By the same clock, 13 s a look; the stand-in is Python, as a shell can't answer a signal its parent ignores.
cat > "$s/hang.py" <<'P'
import os, shutil, signal, sys, time
play = os.environ["PLAY"]
def asked(*_): open(play + "/asked", "a").write("INT\n"); os._exit(int(os.environ.get("ANSWER", "75"))) if os.environ.get("DEAF") != "1" else None
signal.signal(signal.SIGINT, asked)
print(open(play + "/log").read(), flush=True); shutil.copy(play + "/file", os.environ["TEST_RUNNER_TAPMATRIX_RESULTS"])
end = time.time() + float(os.environ.get("HANG", "40"))
while time.time() < end: time.sleep(0.1)
os._exit(65)
P
printf '#!/bin/bash\nexec python3 -I "%s/hang.py"\n' "$s" > "$bin/xcodebuild"
hung() {   # hung <what the rows are> <results stored> <label>: the clock says how long it was left
  python3 -I "$s/play.py" "$play" "$1"; rm -f "$play/asked"; echo 1000 > "$play/clock"; LOAD=12 session testW "$s/settle.jsonl"
  local took=$(($(cat "$play/clock") - 1000))
  python3 -I - "$s/w/methods.jsonl" "$s/r.jsonl" "$2" <<'P' && [ "$code" != 0 ] && [ "$code" != 75 ] && [ "$code" != 86 ] && [ "$took" -lt 600 ] && grep -q "its last line was written, but xcodebuild hung" <<<"$out" && ! grep -q "LOST" <<<"$out" && [ "$(cat "$play/asked")" = INT ] \
    && echo "ok   hang: $3" || { echo "FAIL hang, $3: exit $code after $took s, $(cat "$s/w/methods.jsonl") $out"; exit 1; }
import json, sys
e, r = [[json.loads(l) for l in open(f) if l.strip()] for f in sys.argv[1:3]]
assert len(e) == 1 and e[0]["watchdog"] is True and e[0]["rc"] not in (0, 75) and e[0]["faults"] == 0 and e[0]["stored"] == len(r) == int(sys.argv[3]), (e, r)
P
}
hung bad 3 "a method with a failed row: stopped soon after its last line, its 3 results kept, failed (its exit 75 isn't read as a busy lock)"
hung fine 2 "one whose rows all passed: its results kept, and it hasn't passed either"
rm -f "$t/out.json"; python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$s/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
  --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$s/w/methods.jsonl" --expected-methods "$s/w/expected-methods.txt" >/dev/null
python3 -I -c 'import json,sys; sys.exit(json.load(open(sys.argv[1]))["result"] != "failed" or "stopped by the watchdog" not in open(sys.argv[1]).read())' "$t/out.json" \
  && echo "ok   hang: ... and the record fails, saying that the watchdog stopped it" || { echo "FAIL hang: the record"; exit 1; }
ANSWER=0 hung fine 2 "one that ends with exit 0 when asked to stop hasn't passed"
DEAF=1 hung bad 3 "one that doesn't answer the request to stop is ended all the same"
# Not this method's last line, or none: nothing is stopped early, the method's own limit applies (the stand-in ends by itself after 8 s, minutes by the clock).
unhung() {   # unhung <the exit code> <label>: 86 only where the result file itself is cut, so that the stop rule can't read it
  rm -f "$play/asked"; echo 1000 > "$play/clock"; HANG=8 LOAD=12 session testW "$s/settle.jsonl"
  local took=$(($(cat "$play/clock") - 1000))
  [ "$took" -gt 240 ] && [ ! -e "$play/asked" ] && ! grep -q "hung" <<<"$out" && [ "$code" = "$1" ] && grep -q "\"rc\": $1," "$s/w/methods.jsonl" && grep -q '"watchdog": false' "$s/w/methods.jsonl" \
    && [ "$(grep -c "STOP:" <<<"$out")" = "$([ "$1" = 86 ] && echo 1 || echo 0)" ] \
    && echo "ok   hang: (control) $2" || { echo "FAIL hang control, $2: $took s, exit $code, $out"; exit 1; }
}
python3 -I "$s/play.py" "$play" crash; unhung 86 "without a last line nothing is stopped early"
python3 -I "$s/play.py" "$play" bad; sed 's/"method": "testW"/"method": "testW2"/' "$play/log" > "$play/log.2"; mv "$play/log.2" "$play/log"; unhung 65 "nor on another method's last line"
cp "$s/xcodebuild" "$bin/xcodebuild"; python3 -I "$s/play.py" "$play" fine; LOAD=12 session testW "$s/settle.jsonl"
[ "$code" = 0 ] && grep -q "testW: 2 passed" <<<"$out" && ! grep -q "hung" <<<"$out" && echo "ok   hang: the next method runs as ever" || { echo "FAIL after a hang: $code $out"; exit 1; }
echo 1000 > "$play/clock"; LOAD=12 session testW; [ "$code" = 0 ] && ! grep -q "sysctl\|syntax" <<<"$out" && echo "ok   settle: none of it on this Mac" || { echo "FAIL during on this Mac: $code $out"; exit 1; }
rm "$bin/date"; mv "$s/xcodebuild" "$bin/xcodebuild"
# record.py on its own, without the session's check: each loss is still refused.
alone() {   # alone <label>: r.jsonl and methods.jsonl as they are now
  rm -f "$t/out.json"; echo testW > "$s/w/expected-methods.txt"
  python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$s/r.jsonl" --coverage "$t/cov.json" --out "$t/out.json" \
    --build "$t/build.json" --mode "$t/scoped.json" --scope s --methods "$s/w/methods.jsonl" --expected-methods "$s/w/expected-methods.txt" >/dev/null
  says "r['result']=='failed' and any('$2' in h['detail'] for h in r['harnessFaults'])" "record alone: $1"
}
m='{"method":"testW","rc":0,"watchdog":false,"stored":%s,"faults":0}\n'
d='{"method":"testW","n":1,"group":"w","row":"DISCOVERY","target":"labels","result":"passed"}'
o='{"method":"testW","n":2,"group":"w","row":"R-OK","target":"a","result":"passed","outcome":"noop","facts":{"sent":[],"opens":[],"rechecks":[]}}'
printf "$m" 0 > "$s/w/methods.jsonl"; : > "$s/r.jsonl"; alone "a discovering group with no result and exit 0 (rerun L's testWidget01) is refused" "discovery never read this card"
printf "$m" 3 > "$s/w/methods.jsonl"; printf '%s\n%s\n' "$d" "$o" > "$s/r.jsonl"; alone "a lost line after discovery passed is refused" "3 results stored, 2 here"
printf '%s\n%s\n%s\n' "$d" "$o" '{"method":"testW","n":3,"group":"w","row":"R-OK","resu' > "$s/r.jsonl"; alone "a cut line is refused, not skipped" "a line that doesn"
printf '{"method":"testW","rc":0,"watchdog":false}\n' > "$s/w/methods.jsonl"; printf '%s\n%s\n' "$d" "$o" > "$s/r.jsonl"; alone "a method whose results were never counted is refused" "None results stored"
printf '{"method":"testW","rc":0,"watchdog":false,"stored":2,"faults":1}\n' > "$s/w/methods.jsonl"; printf '%s\n%s\n' "$d" "$o" > "$s/r.jsonl"; alone "a method the session found a fault in is refused" "2 here, 1 faults"
# Each tile's measured time is in the record, and one over 5 s is named in the summary though it passed.
python3 -I - "$here" <<'P'
import subprocess, sys, tempfile, json
sys.path.insert(0, sys.argv[1]); import tile_times as tt
r = lambda target, s, m="m1": {"method": m, "group": "g", "row": "W-FAV-TILE", "target": target, "result": "passed", "facts": {"tile": {"seconds": s, "notYet": 0.1}}}
got = [r("quick", 1.24), r("edge", 5.0), r("slow", 6.13, "m2"), r("never", None, "m2"), {"row": "R", "facts": {"sent": []}}, {"row": "RESET"}]
times = tt.tile_times(got); assert [t["target"] for t in times] == ["never", "slow", "edge", "quick"], times
said = tt.lines(times)
assert said == ["tiles: 3 of 4 drew their new state, 1.2 to 6.1 s after the command; 2 over 5 s",
                "  SLOW TILE g never: not drawn in time", "  SLOW TILE g slow: 6.1 s"], said
assert tt.lines([]) == []
with tempfile.NamedTemporaryFile("w", suffix=".jsonl") as f:
    f.write("".join(json.dumps(x) + "\n" for x in got) + '{"cut'); f.flush()
    out = subprocess.run([sys.executable, "-I", sys.argv[1] + "/tile_times.py", f.name, "m1"], capture_output=True, text=True, check=True).stdout
assert out.strip() == "tiles: 2 of 2 drew their new state, 1.2 to 5.0 s after the command; 0 over 5 s", out
P
python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))["tileTimes"] == [], "no tile times in the record"' "$t/out.json"
echo "ok   tile times: measured, slowest first; over 5 s or never drawn is named"
echo "record: all writer tests passed"
