#!/bin/bash
# The release gate's own tests (check_record.py), in a throwaway git repo. Each refusal the Android
# gate review asked about (C1, I1, I2) has a case here; a passing record must be accepted.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; o="$(mktemp -d)"; trap 'rm -rf "$t" "$o"' EXIT
# The gate as it is, with this test's own symptom rule in place of the real rows' (symptoms.py itself is tested in test_cases.sh).
gate="$o/gate/scripts/tap-matrix"; mkdir -p "$gate"; cp "$here"/{check_record,record,release_xcode,scope_pins,symptoms,tile_times,toolchain,vanished,conditions,mac_only,fullrun}.py "$gate/"
cat >> "$gate/symptoms.py" <<'P'
APPROVAL = "TF-1"
RULES = {"R-1": [dict(HOME, groups=["g"], target="key A")]}
LIMITS = {"R-1": "the page itself isn't observed."}
SOURCES = {"R-1": [("app.swift", "^code", 1)]}
EXCEPTION_ROWS = ("R-3",)
P
F='r["cases"]["knownFailing"]=1; r["rows"][0].update(result="knownFailing", failures=[{"group":"g","target":"key A","facts":{"tapped":True,"front":"hearth","screen":"home","sent":[],"opens":[]}}])'
cd "$t"; git init -q; git config user.email t@example.com; git config user.name t
mkdir -p docs/tap-matrix releases/ios
printf '| ID | Target | Expected | Today | Flag |\n|---|---|---|---|---|\n| R-1 | a | no-op | x | OK |\n| R-2 | b | no-op | x | OK |\n| R-3 | c | no-op | x | OK |\n' > docs/tap-matrix/intent-table.md
echo '{"rows":[{"id":"R-1"},{"id":"R-2"},{"id":"R-3"}]}' > docs/tap-matrix/intent-table.json
echo '{"notAutomated":{"R-3":{"why":"approved substitute","substitute":true,"approval":{"by":"glimpse-82","date":"2026-12-20","ruling":"approved"}}}}' > docs/tap-matrix/cases.json
echo '{"rows":{}}' > docs/tap-matrix/known-failing.json
mkdir -p .github/workflows; cp "$here/../../docs/tap-matrix/release-xcode.json" docs/tap-matrix/; cp "$here/../../.github/workflows/ios-release.yml" .github/workflows/
unset GITHUB_WORKFLOW_REF
echo code > app.swift; git add -A; git commit -qm base
x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
th="$(shasum -a 256 docs/tap-matrix/intent-table.md | cut -d' ' -f1)"
h64="$(printf 'a%.0s' $(seq 1 64))"

# rec <out> [key=value…]: a passing record, with overrides (python expressions on `r`).
rec() {
  out="$1"; shift
  python3 -I - "$out" "$x" "$tree" "$th" "$h64" "$@" <<'PY'
import json, sys
out, x, tree, th, h = sys.argv[1:6]
r = {"sha": x, "result": "passed", "harness": "1", "cases": {"total": 3, "passed": 3, "failed": 0},
     "counts": {"passed": 2, "substitute": 1}, "coverage": {"unmapped": 0}, "drawnWithoutRow": [], "harnessFaults": [], "sentOrOpened": [],
     "table": {"sha256": th, "rows": 3}, "endedAt": "t",
     "build": {"builtFrom": x, "tree": tree, "app": h, "widgets": h, "testBundle": h, "xcode": "Xcode 27.0 Build version 27A266a"},
     "mode": {"clean": True, "only": "", "noBuild": False, "overrides": "", "freshTree": True},
     "rows": [{"id": "R-1", "result": "passed"}, {"id": "R-2", "result": "passed"}, {"id": "R-3", "result": "substitute"}]}
for expr in sys.argv[6:]:
    exec(expr)
json.dump(r, open(out, "w"))
PY
}
commit_rec() { git add -A; git commit -qm "$1"; git rev-parse HEAD; }
proof=--pr-proof   # these records are the Mac's own; the rules are the same ones (a hosted record's: test_ci.sh)
expect() {
  if GITHUB_STEP_SUMMARY="$o/summary.md" python3 -I "$gate/check_record.py" "$2" --repo "$t" $proof > "$o/out.txt" 2>&1; then got=0; else got=1; fi
  if [ "$got" = "$1" ]; then echo "ok   $3"; else echo "FAIL $3 (exit $got, wanted $1)"; cat "$o/out.txt"; exit 1; fi
}
reset() { git checkout -q "$x" 2>/dev/null; git checkout -q -B "case-$RANDOM"; mkdir -p releases/ios; }
# expect_why <exit> <sha> <label> <reason>: refused, and for THIS reason (re-review I-6: no passing for the wrong one).
expect_why() {
  expect "$1" "$2" "$3"
  grep -q -- "$4" "$o/out.txt" && echo "ok   ($3: for its own reason)" || { echo "FAIL $3: refused, but not for '$4'"; cat "$o/out.txt"; exit 1; }
}

expect 1 "$x" "no record is refused"
reset; rec "releases/ios/$x.json"; y="$(commit_rec record)"
expect 0 "$y" "a passing record covers its record-only child"
grep -q "R-3: substitute: approved by glimpse-82, 2026-12-20" "$o/summary.md" && echo "ok   I2: the approved substitute is printed with its sign-off in the job summary" || { echo "FAIL I2 summary"; exit 1; }
proof=""; expect_why 1 "$y" "a Mac's own record never counts for a release" "one PR's proof, never a release's"; proof=--pr-proof
echo more >> app.swift; z="$(commit_rec code)"
expect 1 "$z" "a code change after the run is refused"
reset; rec "releases/ios/$x.json" 'r["result"]="failed"'; expect 1 "$(commit_rec bad)" "a failing record is refused"
reset; echo '| R-4 | d | no-op | x | OK |' >> docs/tap-matrix/intent-table.md; rec "releases/ios/$x.json"
expect 1 "$(commit_rec table)" "a changed table is refused"
# C1: the record must be bound to the build that ran.
reset; rec "releases/ios/$x.json" 'r["build"]["builtFrom"]="b"*40'; expect 1 "$(commit_rec c1a)" "C1: a build from another commit is refused"
reset; rec "releases/ios/$x.json" 'r["build"]["tree"]="c"*40'; expect 1 "$(commit_rec c1b)" "C1: a build of another tree is refused"
reset; rec "releases/ios/$x.json" 'r["build"]["testBundle"]=None'; expect 1 "$(commit_rec c1c)" "C1: an unhashed test bundle is refused"
reset; rec "releases/ios/$x.json" 'del r["build"]'; expect 1 "$(commit_rec c1d)" "C1: a record with no build identity is refused"
reset; rec "releases/ios/$x.json" 'r["sha"]="d"*40'; expect 1 "$(commit_rec c1e)" "C1: a record whose sha isn't its commit is refused"
# I1: unknown or missing verdicts fail; every table row needs one.
reset; rec "releases/ios/$x.json" 'r["rows"]=r["rows"][:2]'; expect 1 "$(commit_rec i1a)" "I1: a table row with no verdict is refused"
reset; rec "releases/ios/$x.json" 'r["rows"][0]["result"]="unknown"'; expect 1 "$(commit_rec i1b)" "I1: an unknown verdict is refused"
reset; rec "releases/ios/$x.json" 'r["rows"][0]["result"]="notRun"'; expect 1 "$(commit_rec i1c)" "I1: a notRun row is refused"
reset; rec "releases/ios/$x.json" 'r["rows"].append({"id":"R-9","result":"passed"})'; expect 1 "$(commit_rec i1d)" "I1: a verdict for no table row is refused"
reset; rec "releases/ios/$x.json" 'r["rows"].append({"id":"R-1","result":"passed"})'; expect 1 "$(commit_rec i1e)" "I1: two verdicts for one row are refused"
reset; rec "releases/ios/$x.json" 'r["rows"][1]["result"]="substitute"'; expect 1 "$(commit_rec i1f)" "I1: an unapproved substitute is refused"
# Review 2 and 3: an open-bug row's unexpected pass, and any non-clean run, are refused.
reset; rec "releases/ios/$x.json" 'r["rows"][0]["result"]="unexpectedPass"'; expect 1 "$(commit_rec r2a)" "review 2: an open-bug row that passed (unexpectedPass) is refused"
reset; rec "releases/ios/$x.json" 'r["mode"]["clean"]=False; r["mode"]["only"]="testCpWidget00"'; expect 1 "$(commit_rec r3a)" "review 3: a run with --only is refused"
reset; rec "releases/ios/$x.json" 'del r["mode"]'; expect 1 "$(commit_rec r3b)" "review 3: a record with no run mode is refused"
reset; rec "releases/ios/$x.json" 'del r["mode"]["freshTree"]'; expect 1 "$(commit_rec r3c)" "I-1: a record not run from a fresh tree is refused"
# Review of 7f18434f, A: every tap that sent or opened something is judged again from cases.json at the commit.
reset; python3 -I - <<'PY'
import json
d = json.load(open("docs/tap-matrix/cases.json"))
d["groups"] = [{"id": "la:X-lapsed", "cases": [{"id": "la:X-lapsed#0", "row": "R-1", "expect": {"outcome": "opensUrl", "url": "hearth://brain-page"}},
                                               {"id": "la:X-lapsed#1", "row": "R-2", "expect": {"outcome": "sends", "command": "join"}}]}]
json.dump(d, open("docs/tap-matrix/cases.json", "w"))
PY
git add -A; git commit -qm taps; xs="$x"; ts="$tree"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
TAPS='t=lambda i,row,o,sent,opens:{"group":"la:X-lapsed","case":f"la:X-lapsed#{i}","row":row,"target":"key K","outcome":o,"facts":{"sent":sent,"opens":opens,"rechecks":[],"chargers":["none"]*len(sent)}}; r["sentOrOpened"]=[t(0,"R-1","opensUrl",[],["hearth://brain-page"]),t(1,"R-2","sends",["join"],[])]'
reset; rec "releases/ios/$x.json" "$TAPS"; expect 0 "$(commit_rec tapsok)" "sends: (control) taps that sent and opened what their cases declare"
reset; rec "releases/ios/$x.json" "$TAPS" 'r["sentOrOpened"][0]["facts"]["sent"]=["leave"]'; expect_why 1 "$(commit_rec leave)" "sends: LA-X-LAPSED-SIGNIN's leave is refused by the gate too" "it sent \['leave'\]"
reset; rec "releases/ios/$x.json" "$TAPS" 'r["sentOrOpened"][1]["facts"]["opens"]=["https://example.com/"]'; expect_why 1 "$(commit_rec page)" "sends: an undeclared page is refused" "example.com"
reset; rec "releases/ios/$x.json" "$TAPS" 'r["sentOrOpened"][1]["facts"]["chargers"]=["wrong"]'; expect_why 1 "$(commit_rec charger)" "sends: a command for another charger is refused" "not exactly what the case declares"
reset; rec "releases/ios/$x.json" "$TAPS" 'del r["sentOrOpened"][1]["facts"]["chargers"]'; expect_why 1 "$(commit_rec nocharger)" "sends: a record that doesn't say which charger is refused" "not exactly what the case declares"
reset; rec "releases/ios/$x.json" "$TAPS" 'r["sentOrOpened"][0]["case"]="la:X-lapsed#1"'; expect_why 1 "$(commit_rec other)" "sends: a tap that names another row's case is refused" "no case or rule"
reset; rec "releases/ios/$x.json" "$TAPS" 'r["sentOrOpened"].pop()'; expect_why 1 "$(commit_rec unlisted)" "sends: a passed send that isn't listed is refused" "its send isn't listed"
reset; rec "releases/ios/$x.json" "$TAPS" 'del r["sentOrOpened"]'; expect_why 1 "$(commit_rec nolist)" "sends: a record with no list is refused" "doesn't list what its taps sent"
x="$xs"; tree="$ts"
# A substitute with no sign-off (who and when) in cases.json is refused.
reset; echo '{"notAutomated":{"R-3":{"why":"approved substitute","substitute":true}}}' > docs/tap-matrix/cases.json
git add -A; git commit -qm unsigned; xu="$(git rev-parse HEAD)"; xs="$x"; ts="$tree"; x="$xu"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json"; expect 1 "$(commit_rec unsigned-rec)" "a substitute with no recorded sign-off is refused"
x="$xs"; tree="$ts"
# I2: a known-failing row passes only with its bug and ruling, and is printed by row.
reset; rec "releases/ios/$x.json" 'r["rows"][1]["result"]="knownFailing"'; expect 1 "$(commit_rec i2a)" "I2: knownFailing not in known-failing.json is refused"
reset; echo '{"rows":{"R-2":{"bug":"QA-1"}}}' > docs/tap-matrix/known-failing.json; rec "releases/ios/$x.json" 'r["rows"][1]["result"]="knownFailing"'
expect 1 "$(commit_rec i2b)" "I2: knownFailing with no owner ruling is refused"
reset; echo '{"rows":{"R-2":{"bug":"QA-1","ruling":"F-999"}}}' > docs/tap-matrix/known-failing.json
git add -A; git commit -qm known; x2="$(git rev-parse HEAD)"
echo "(the ruling commit is a code change, so the run is recorded on it)"
x="$x2"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" 'r["rows"][1]["result"]="knownFailing"'; : > "$o/summary.md"
expect_why 1 "$(commit_rec i2c)" "I2: knownFailing with its bug and ruling, but no scope approval, is refused in a full record" "row R-2: knownFailing without its bug, ruling and scope approval"
# Scoped gates (owner approval 2026-12-20): the approval, once, on the commit it ran only.
reset; rec "releases/ios/$x.json" 'r["rows"][1]["result"]="outOfScope"'; expect 1 "$(commit_rec unscoped-oos)" "an unscoped record with an outOfScope row is refused"
reset
base0="$(git rev-list --max-parents=0 HEAD)"
cat > docs/tap-matrix/scopes.json <<J
{"s": {"rows": ["R-1", "R-3"], "surfaces": ["a"], "outOfScope": "unchanged since TF 101, not gated",
       "baselineCommit": "$base0", "paths": ["app.swift"], "notApp": ["docs/*", "releases/*"],
       "approval": {"id": "TF-1", "text": "scoped gate approved by owner", "by": "owner", "date": "2026-12-20", "uses": 1}}}
J
# approve <scope edits as python on s>: edit the scope, then bind its approval to the new definition.
approve() { python3 -I - "$here" "$@" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]
old = s["approval"].get("definitionDigest")
for expr in sys.argv[2:]:
    exec(expr)
new = scope_pins.definition_digest(s); s["approval"]["definitionDigest"] = new
if old and old != new:   # a visible, attributable re-digest (round-4)
    s["approval"].setdefault("reconfirmations", []).append({"old": old, "new": new, "by": "glimpse-82", "date": "2026-12-21", "reason": "test re-pin"})
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
}
approve
git add -A; git commit -qm scopes; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
SC='import hashlib; r["scope"]="s"; r["mode"]["scope"]="s"; r["rows"][1]["result"]="outOfScope"; r["outOfScope"]={"surfaces":["b"],"why":"unchanged since TF 101, not gated","rows":1}; r["scopeSha256"]=hashlib.sha256(json.dumps(json.load(open("docs/tap-matrix/scopes.json"))["s"],sort_keys=True,ensure_ascii=False).encode()).hexdigest()'
AP='r["scopeApproval"]={"id":"TF-1","text":"scoped gate approved by owner","by":"owner","date":"2026-12-20","uses":1}'
reset() { git checkout -q "$x" 2>/dev/null; git checkout -q -B "case-$RANDOM"; mkdir -p releases/ios; }
reset; rec "releases/ios/$x.json" "$SC"; expect 1 "$(commit_rec sc-noapproval)" "scoped: a record without the owner approval is refused"
reset; rec "releases/ios/$x.json" "$SC" "$AP" 'r["rows"][0]["result"]="outOfScope"'; expect 1 "$(commit_rec sc-inscope)" "scoped: an in-scope row can't be outOfScope"
reset; rec "releases/ios/$x.json" "$SC" "$AP" 'del r["rows"][0]'; expect_why 1 "$(commit_rec sc-missing)" "scoped: an in-scope row missing from the record is refused" "table rows have no verdict"
reset; rec "releases/ios/$x.json" "$SC" "$AP" 'r["mode"]["scope"]=""'; expect 1 "$(commit_rec sc-mode)" "scoped: a run whose mode doesn't name the scope is refused"
reset; rec "releases/ios/$x.json" "$SC" "$AP"; : > "$o/summary.md"; ys="$(commit_rec sc-ok)"
expect 0 "$ys" "scoped: with the owner approval, on the commit it ran, it is accepted"
grep -q "SCOPED gate 's': scoped gate approved by owner" "$o/summary.md" && grep -q "Not gated: b" "$o/summary.md" \
  && echo "ok   scoped: the summary says it is scoped, by whose approval, and what is not gated" || { echo "FAIL scoped summary"; cat "$o/summary.md"; exit 1; }
echo x > releases/ios/notes.json; expect 1 "$(commit_rec sc-later)" "scoped: reused for a later commit (even record-only) is refused"
git checkout -q "$ys"; git checkout -q -B "case-$RANDOM"; echo more >> app.swift; git add -A; git commit -qm code2; x3="$(git rev-parse HEAD)"
xo="$x"; x="$x3"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect 1 "$(commit_rec sc-twice)" "scoped: a second record citing the same approval is refused (one use)"
x="$xo"; tree="$(git rev-parse "$x^{tree}")"
# Review I5: pinned to the scope definition; out of scope must be unchanged since the baseline; once by history.
reset; rec "releases/ios/$x.json" "$SC" "$AP"; expect 0 "$(commit_rec sc-sha-control)" "I5: (control) the same record with its own scope definition is accepted"
reset; rec "releases/ios/$x.json" "$SC" "$AP" 'r["scopeSha256"]="0"*64'
expect_why 1 "$(commit_rec sc-sha)" "I5: a record for another scope definition is refused" "scope definition isn't the one"
reset; echo other > other.swift; git add -A; git commit -qm other; xb="$(git rev-parse HEAD)"; xs2="$x"; x="$xb"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-stray)" "I5: an out-of-scope app file changed since the baseline is refused" "out-of-scope app file"
x="$xs2"; tree="$(git rev-parse "$x^{tree}")"
reset; rec "releases/ios/$x.json" "$SC" "$AP"; y1="$(commit_rec sc-first)"
git rm -q "releases/ios/$x.json"; git commit -qm "drop the record"
echo again >> app.swift; git add -A; git commit -qm code3; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"; mkdir -p releases/ios
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-reuse)" "I5: a second use is refused even after the first record was deleted (history)" "already used by"
x="$xs2"; tree="$(git rev-parse "$x^{tree}")"
# A known-failing row bound to a scope approval: allowed in the scoped record citing it, refused anywhere else.
reset; echo '{"rows":{"R-1":{"bug":"QA-1","ruling":"r","approval":"TF-1"}}}' > docs/tap-matrix/known-failing.json
git add -A; git commit -qm bound; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"; xk="$x"
known() { reset; rec "releases/ios/$x.json" "$SC" "$AP" "$F" "${1:-pass}"; }
: > "$o/summary.md"; known; expect 0 "$(commit_rec sc-known)" "a known-failing row bound to the scope's approval, with its exact symptom, is allowed in that scoped record"
grep -q "R-1: knownFailing: QA-1 (r) Limit: the page itself isn't observed." "$o/summary.md" && echo "ok   I2: the known-failing row is printed by row in the job summary, with its limit" || { echo "FAIL I2 knownFailing summary"; exit 1; }
f='r["rows"][0]["failures"][0]'
sym() { known "$2"; expect_why 1 "$(commit_rec sym)" "symptom: $1 is refused" "${3:-a failure that isn.t its approved symptom}"; }
sym "a tap that also unlocked the door" "$f['facts']['sent']=['lock.unlock']"
sym "a harness fault" "$f['facts']['fault']='base not shown'"
sym "a failure with no facts" "$f.pop('facts')"
sym "another screen" "$f['facts']['screen']='alarm'"
sym "another group" "$f['group']='other'"
sym "a second failure of another kind" "r['rows'][0]['failures'].append({'group':'g','target':'key B'}); r['cases']['knownFailing']=2"
sym "a known failure with none listed" "r['rows'][0].pop('failures'); r['cases']['knownFailing']=0" "knownFailing with no failure to judge"
sym "a known failure not listed" "r['cases']['knownFailing']=2" "its known failures aren't all listed"
sym "a scoped run that sent an alarm command" "r['resets']=[{'group':'g','facts':{'sent':['lock.unlock'],'expected':['lock.unlock']}}]" "an alarm reset in g"
# The writer's own record through the gate: record.py counts an allowed failure apart, so the gate can accept it.
reset; mkdir -p "$o/gate/docs"; ln -s "$t/docs/tap-matrix" "$o/gate/docs/tap-matrix"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}\n' "$x" "$tree" "$h64" "$h64" "$h64" > "$o/build.json"
echo '{"anchors":1,"unmapped":0,"stagesCovered":1,"problems":[]}' > "$o/cov.json"; echo m > "$o/meant"; echo '{"method":"m","rc":0,"watchdog":false,"stored":1,"faults":0}' > "$o/methods"
echo '{"clean":true,"only":"","noBuild":false,"overrides":"","freshTree":true,"scope":"s"}' > "$o/mode.json"
echo '{"method":"m","n":1,"group":"g","row":"R-1","target":"key A","result":"failed","facts":{"tapped":true,"front":"hearth","screen":"home","sent":[],"opens":[]}}' > "$o/r.jsonl"
GIT_DIR="$t/.git" python3 -I "$gate/record.py" --sha "$x" --results "$o/r.jsonl" --coverage "$o/cov.json" --out "$t/releases/ios/$x.json" --build "$o/build.json" --build-xcode "Xcode 27.0 Build version 27A266a" \
  --mode "$o/mode.json" --scope s --methods "$o/methods" --expected-methods "$o/meant" > "$o/written"
grep -q "passed" "$o/written" || { cat "$o/written"; exit 1; }
expect 0 "$(commit_rec sc-written)" "a record with an allowed known failure, as record.py writes it, passes the gate"
xb="$x"; reset; echo "other" > app.swift; git add -A; git commit -qm "the symptom's source moves"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP" "$F"; expect_why 1 "$(commit_rec sc-source)" "symptom: a source that no longer gives it is refused" "its symptom's source changed"
x="$xb"; tree="$(git rev-parse "$x^{tree}")"
x="$xk"; reset; rec "releases/ios/$x.json" "$F"
expect_why 1 "$(commit_rec full-known)" "a known-failing row bound to a scope approval is refused in a full record" "row R-1: knownFailing without its bug, ruling and scope approval"
x="$xs2"; tree="$(git rev-parse "$x^{tree}")"
# A pinned (mixed) file (re-review I-3): a REAL change to a file outside `paths`, pinned by content.
reset; echo "mixed code" > mixed.swift; git add -A; git commit -qm "a mixed file changes"
approve 's["pinned"] = {"mixed.swift": scope_pins.pin(".", "HEAD", "mixed.swift")}'
git add -A; git commit -qm pin; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"; xp="$x"
rec "releases/ios/$x.json" "$SC" "$AP"; expect 0 "$(commit_rec sc-pin-ok)" "pinned: a changed mixed file with exactly its approved content is accepted"
# Mutant: without `f not in pinned` the path check refuses the pinned file, so this test must catch it.
sed 's/if f and f not in pinned and not any/if f and not any/' "$gate/check_record.py" > "$o/mut.py"; cp "$gate"/{record,release_xcode,scope_pins,symptoms,tile_times,vanished,conditions,mac_only,fullrun}.py "$o/"
grep -q 'if f and not any' "$o/mut.py" || { echo "FAIL the mutant wasn't made"; exit 1; }
x="$xp"; reset; rec "releases/ios/$x.json" "$SC" "$AP"; ym="$(commit_rec sc-pin-mut)"
if python3 -I "$o/mut.py" "$ym" --repo "$t" --pr-proof > /dev/null 2>&1; then echo "FAIL mutant (pinned files not exempt from the path check) not caught"; exit 1
else echo "ok   mutant caught: a pinned file not exempted from the path check is refused"; fi
x="$xp"; reset; echo later >> mixed.swift; git add -A; git commit -qm edit-pinned; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-pin-bad)" "pinned: a later edit to a pinned file is refused" "pinned file mixed.swift changed"
# Re-review I-2: changing the pins (or any of the definition) without a new approval is refused.
x="$xp"; reset
python3 -I - <<'PY'
import json; d = json.load(open("docs/tap-matrix/scopes.json")); d["s"]["notApp"].append("mixed.swift"); json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm widen-silently; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-def)" "I-2: a scope definition changed without a new approval is refused" "isn't the one its approval was given for"
# Round-4: a re-digest needs a reconfirmation added in the same commit.
x="$xs2"; tree="$(git rev-parse "$x^{tree}")"; reset
python3 -I - "$here" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]; s["paths"].append("other.swift")
s["approval"]["definitionDigest"] = scope_pins.definition_digest(s)   # re-digested, no reconfirmation
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "re-digest with no reconfirmation"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"; xr="$x"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-redigest)" "a re-digested approval with no reconfirmation is refused" "with no reconfirmation added"
x="$xs2"; reset
python3 -I - "$here" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]; old = s["approval"]["definitionDigest"]
s["paths"].append("other.swift"); new = scope_pins.definition_digest(s); s["approval"]["definitionDigest"] = new
s["approval"]["reconfirmations"] = [{"old": old, "new": new, "by": "glimpse-82", "date": "2026-12-21", "reason": "test"}]
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "re-digest with its reconfirmation"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect 0 "$(commit_rec sc-reconfirmed)" "a re-digest with its reconfirmation (same commit) is accepted"
x="$xr"; reset
python3 -I - "$here" <<'PY'
import json, sys; d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]
s["approval"]["reconfirmations"] = [{"old": "x", "new": s["approval"]["definitionDigest"], "by": "late", "date": "2026-12-21", "reason": "added later"}]
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "reconfirmation added a commit late"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-late)" "a reconfirmation added after the re-digest commit doesn't cover it" "with no reconfirmation added"
# Round-4 check: a broken approval (renamed, then back) is a break needing a reconfirmation, not a reset.
x="$xs2"; reset
python3 -I - <<'PY'
import json; d = json.load(open("docs/tap-matrix/scopes.json")); d["s"]["approval"]["id"] = "TF-renamed"; json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "approval renamed"
python3 -I - "$here" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]; s["approval"]["id"] = "TF-1"
s["paths"].append("other.swift"); s["approval"]["definitionDigest"] = scope_pins.definition_digest(s)
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "approval back, re-digested, no reconfirmation"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec sc-break)" "a renamed-then-restored approval with a new digest is refused" "was broken in"
# Quick check of 2779bf51: every break kind, and a reused reconfirmation, each against its mutant.
# brk <label> <python that breaks scopes.json>: break, then restore with a new digest and no entry: refused.
brk() {
  x="$xs2"; reset
  python3 -I -c "$2"
  git add -A; git commit -qm "break: $1"
  python3 -I - "$here" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins, subprocess
base = json.loads(subprocess.run(["git", "show", "HEAD~1:docs/tap-matrix/scopes.json"], capture_output=True, text=True).stdout)
s = base["s"]; s["paths"].append("other.swift"); s["approval"]["definitionDigest"] = scope_pins.definition_digest(s)
json.dump(base, open("docs/tap-matrix/scopes.json", "w"))
PY
  git add -A; git commit -qm "back: $1"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
  rec "releases/ios/$x.json" "$SC" "$AP"; BRK_SHA="$(commit_rec "brk-$RANDOM")"
}
brk "unparseable" 'open("docs/tap-matrix/scopes.json", "w").write("{ not json")'
expect_why 1 "$BRK_SHA" "an unparseable scopes.json, then a new digest, is refused (a break, not a reset)" "was broken in"
brk "approval gone" 'import json; d = json.load(open("docs/tap-matrix/scopes.json")); del d["s"]["approval"]; json.dump(d, open("docs/tap-matrix/scopes.json", "w"))'
expect_why 1 "$BRK_SHA" "a deleted approval, then a new digest, is refused" "was broken in"
brk "undigested" 'import json; d = json.load(open("docs/tap-matrix/scopes.json")); del d["s"]["approval"]["definitionDigest"]; json.dump(d, open("docs/tap-matrix/scopes.json", "w"))'
expect_why 1 "$BRK_SHA" "an undigested approval, then a new digest, is refused" "was broken in"
# Mutant: a break treated as a reset must be caught by the case above.
mkdir -p "$o/mutb"; cp "$gate"/{check_record,record,release_xcode,symptoms,tile_times,vanished,conditions,mac_only,fullrun}.py "$o/mutb/"
python3 -I - "$here/scope_pins.py" "$o/mutb/scope_pins.py" <<'PY'
import sys; s = open(sys.argv[1]).read(); old = "            if prev_digest:\n                broken = broken or commit\n            continue"
assert old in s; open(sys.argv[2], "w").write(s.replace(old, "            prev_digest, prev_entries, broken = None, [], None\n            continue"))
PY
# (the real gate refuses BRK_SHA; the mutant must ACCEPT it, which is how the test above catches it)
if python3 -I "$o/mutb/check_record.py" "$BRK_SHA" --repo "$t" --pr-proof > /dev/null 2>&1; then echo "ok   mutant caught: a break treated as a reset (it would pass the record)"
else echo "FAIL mutant (a break is a reset) changes nothing: the test can't tell"; exit 1; fi
# A reconfirmation reused: X->Y (entry), Y->X (entry), X->Y again with no NEW entry: refused.
x="$xs2"; reset
for step in a b c; do
python3 -I - "$here" "$step" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]; a = s["approval"]; old = a["definitionDigest"]
if "other.swift" in s["paths"]: s["paths"].remove("other.swift")
else: s["paths"].append("other.swift")
new = scope_pins.definition_digest(s); a["definitionDigest"] = new
if sys.argv[2] != "c":   # the third flip reuses the first flip's entry and adds none
    a.setdefault("reconfirmations", []).append({"old": old, "new": new, "by": "glimpse-82", "date": "2026-12-21", "reason": sys.argv[2]})
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "flip $step"
done
x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; REUSE="$(commit_rec sc-reuse-entry)"
expect_why 1 "$REUSE" "a re-digest that reuses an earlier reconfirmation (none added in its commit) is refused" "with no reconfirmation added"
mkdir -p "$o/mutr"; cp "$gate"/{check_record,record,release_xcode,symptoms,tile_times,vanished,conditions,mac_only,fullrun}.py "$o/mutr/"
sed 's/ and e not in prev_entries for e in entries)/ for e in entries)/' "$here/scope_pins.py" > "$o/mutr/scope_pins.py"
[ "$(grep -c 'e not in prev_entries' "$o/mutr/scope_pins.py")" = 0 ] || { echo "FAIL the mutant wasn't made"; exit 1; }
if python3 -I "$o/mutr/check_record.py" "$REUSE" --repo "$t" --pr-proof > /dev/null 2>&1; then echo "ok   mutant caught: dropping 'e not in prev_entries' (it would pass the record)"
else echo "FAIL mutant (reused reconfirmation) changes nothing: the test can't tell"; exit 1; fi
# A broken-then-restored approval that reuses an OLDER reconfirmation (already there before the break): refused.
x="$xs2"; reset
for step in a b; do
python3 -I - "$here" "$step" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]; a = s["approval"]; old = a["definitionDigest"]
if "other.swift" in s["paths"]: s["paths"].remove("other.swift")
else: s["paths"].append("other.swift")
new = scope_pins.definition_digest(s); a["definitionDigest"] = new
a.setdefault("reconfirmations", []).append({"old": old, "new": new, "by": "glimpse-82", "date": "2026-12-21", "reason": sys.argv[2]})
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "flip $step"
done
python3 -I -c 'import json; d=json.load(open("docs/tap-matrix/scopes.json")); d["s"]["approval"]["id"]="TF-gone"; json.dump(d, open("docs/tap-matrix/scopes.json","w"))'
git add -A; git commit -qm "approval renamed"
python3 -I - "$here" <<'PY'
import json, sys; sys.path.insert(0, sys.argv[1]); import scope_pins
d = json.load(open("docs/tap-matrix/scopes.json")); s = d["s"]; a = s["approval"]; a["id"] = "TF-1"
s["paths"].append("other.swift"); a["definitionDigest"] = scope_pins.definition_digest(s)   # back to flip a's digest, its entry reused
json.dump(d, open("docs/tap-matrix/scopes.json", "w"))
PY
git add -A; git commit -qm "approval restored, reusing an old reconfirmation"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"
expect_why 1 "$(commit_rec sc-break-reuse)" "a restored approval that reuses an older reconfirmation is refused" "was broken in"
# No approved scope (a retired approval, F-110): a scoped record is refused, the full matrix is needed.
x="$xs2"; reset; SPEC="$(cat docs/tap-matrix/scopes.json)"
echo '{"_doc": "none"}' > docs/tap-matrix/scopes.json; git add -A; git commit -qm "scope retired"
x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"; xn="$x"
NS='r["scope"]="s"; r["mode"]["scope"]="s"; r["rows"][1]["result"]="outOfScope"; r["scopeSha256"]="0"*64'
rec "releases/ios/$x.json" "$NS" "$AP"; expect_why 1 "$(commit_rec none-scoped)" "no approved scope: a scoped record citing the retired approval is refused" "is not in scopes.json"
reset; rec "releases/ios/$x.json" 'r["rows"][1]["result"]="outOfScope"'; expect_why 1 "$(commit_rec none-oos)" "no approved scope: a record that leaves a row out is refused" "row R-2"
reset; rec "releases/ios/$x.json"; expect 0 "$(commit_rec none-full)" "no approved scope: a full record is accepted"
# A scope defined without an approval is no scope either.
reset; python3 -I -c 'import json, sys; d = json.loads(sys.argv[1]); del d["s"]["approval"]; json.dump(d, open("docs/tap-matrix/scopes.json", "w"))' "$SPEC"
git add -A; git commit -qm "defined, not approved"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec none-unapproved)" "a scope with no approval: its scoped record is refused" "has no owner approval"
# The retired approval put back word for word is not an approval again.
x="$xn"; reset; printf '%s' "$SPEC" > docs/tap-matrix/scopes.json
git add -A; git commit -qm "retired scope put back"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec none-back)" "a retired approval put back unchanged is refused" "was broken in"
# The same through a merge that keeps the old file: git's default history hides the retirement.
x="$xs2"; reset; echo aside >> app.swift; git add -A; git commit -qm "a branch from before the retirement"
git merge -q --no-ff -s ours -m "merge main, keep the old scopes.json" "$xn"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec none-back-merge)" "a retired approval kept by a merge is refused" "was broken in"
# F-110's own approval is refused by its id, even as a new, correctly bound scope.
x="$xs2"; reset; rid=TF-QA89-109-110
sed "s/TF-1/$rid/g" docs/tap-matrix/scopes.json > "$o/s.json"; cp "$o/s.json" docs/tap-matrix/scopes.json
git add -A; git commit -qm "the given-up approval again"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"
rec "releases/ios/$x.json" "$SC" "${AP/TF-1/$rid}"; expect_why 1 "$(commit_rec retired-id)" "F-110's approval is refused by its id" "is retired: a release needs the full matrix"
# One use, by the whole history: a record added and deleted on a merged branch still counts.
x="$xs2"; tree="$(git rev-parse "$x^{tree}")"; reset; main_side="$(git branch --show-current)"
git checkout -q -b "side-$RANDOM"; side="$(git branch --show-current)"; rec "releases/ios/$x.json" "$SC" "$AP"
git add -A; git commit -qm "used on a branch"; git rm -q "releases/ios/$x.json"; git commit -qm "dropped on the branch"
git checkout -q "$main_side"; echo onward >> app.swift; git add -A; git commit -qm "main goes on"
git merge -q --no-ff -m "merge the branch" "$side"; x="$(git rev-parse HEAD)"; tree="$(git rev-parse "$x^{tree}")"; mkdir -p releases/ios
rec "releases/ios/$x.json" "$SC" "$AP"; expect_why 1 "$(commit_rec used-on-branch)" "a use added and deleted on a merged branch still counts" "already used by"
x="$xs2"
# The build under test comes from the Xcode that builds the release (release_xcode.py).
reset; rec "releases/ios/$x.json" 'r["build"]["xcode"]="Xcode 27.3 Build version 27C47"'
expect_why 1 "$(commit_rec other-xcode)" "a build by another Xcode than the release's is refused" "built with Xcode 27C47, and the release is built with 27A266a"
reset; rec "releases/ios/$x.json" 'del r["build"]["xcode"]'
expect_why 1 "$(commit_rec no-xcode)" "a record that doesn't say what built it is refused" "built with Xcode None"
reset; rec "releases/ios/$x.json"; y="$(commit_rec record)"
export GITHUB_WORKFLOW_REF="iRedlof/hearth-ios/.github/workflows/ios-release.yml@refs/heads/main"   # no Xcode 27A266a here
proof=""; expect_why 1 "$y" "in the release workflow, another Xcode than the pinned one is refused" "this release would be built with Xcode"
proof=--pr-proof; unset GITHUB_WORKFLOW_REF
# The pin and the workflow change only together.
for change in 's#/Applications/Xcode_27.app#/Applications/Xcode_27.3.app#' '1,/DEVELOPER_DIR:/s#/Applications/Xcode_27.app#/Applications/Xcode_27.3.app#' '1,/DEVELOPER_DIR:/{/DEVELOPER_DIR:/d;}'; do
  git checkout -q "$x"; git checkout -q -B "moved-$RANDOM"; sed -i.bak "$change" .github/workflows/ios-release.yml; rm .github/workflows/*.bak
  cmp -s .github/workflows/ios-release.yml "$here/../../.github/workflows/ios-release.yml" && { echo "FAIL the release workflow wasn't changed by $change"; exit 1; }
  m="$(commit_rec moved)"; mkdir -p releases/ios; rec "releases/ios/$m.json" "r['sha']=r['build']['builtFrom']='$m'; r['build']['tree']='$(git rev-parse "$m^{tree}")'"
  expect_why 1 "$(commit_rec record)" "a release moved to another Xcode without its pin is refused ($change)" "doesn't use the pinned Xcode"
done
# A row nothing tapped goes out once, by its own ruling and until its day, and is never called passed or a substitute.
today="$(date -u +%Y-%m-%d)"
# excepted <row> <until> [why the row isn't automated: more json]: a commit whose cases.json has the exception, with its record beside it ($m).
excepted() {
  git checkout -q "$x"; git checkout -q -B "excepted-$RANDOM"
  python3 -I - "$1" "$2" > docs/tap-matrix/cases.json <<'PY'
import json, sys
sub = {"why": "approved substitute", "substitute": True, "approval": {"by": "glimpse-82", "date": "2026-12-20", "ruling": "approved"}}
said = {"why": "no case", "substitute": False, "exception": {"by": "glimpse-82", "date": "2026-12-20", "until": sys.argv[2], "ruling": "NOT tapped, this once"}}
print(json.dumps({"groups": [{"id": "g", "cases": [{"row": "R-1", "expect": {"outcome": "noop"}, "target": {}}]}],
                  "notAutomated": dict({"R-3": sub}, **{sys.argv[1]: said})}))
PY
  record_excepted "$1"
}
# record_excepted <row> [change…]: the commit of what is here, and its record that says the row wasn't tapped.
record_excepted() {
  row="$1"; shift; echo "$RANDOM" > docs/tap-matrix/note.txt; m="$(commit_rec excepted)"; mkdir -p releases/ios
  rec "releases/ios/$m.json" "r['sha']=r['build']['builtFrom']='$m'; r['build']['tree']='$(git rev-parse "$m^{tree}")'" \
    "e=next(q for q in r['rows'] if q['id']=='$row'); e.update(result='not tapped (exception)', exception=json.load(open('docs/tap-matrix/cases.json'))['notAutomated']['$row']['exception'])" "$@"
}
excepted R-3 "$today"; expect 0 "$(commit_rec record)" "a row with its exception goes out untapped, on the exception's last day"
grep -q "^- R-3: NOT TAPPED (EXCEPTION): NOT tapped, this once$" "$o/out.txt" || { echo "FAIL the gate doesn't say that the row wasn't tapped"; cat "$o/out.txt"; exit 1; }
grep "R-3" "$o/out.txt" | grep -qi "substitute\|passed\|approved" && { echo "FAIL the gate calls the untapped row more than that"; exit 1; }
echo "ok   (the gate says it wasn't tapped, with the ruling)"
first="$(git rev-parse HEAD)"
record_excepted R-3; expect_why 1 "$(commit_rec record)" "a second release with the same exception is refused" "its exception was for one release and was used by"
git checkout -q "$first"; git checkout -q -B "hidden-$RANDOM"; git rm -q releases/ios/*.json; git commit -qm "the earlier record is gone"
record_excepted R-3; expect_why 1 "$(commit_rec record)" "also when the earlier record was deleted" "its exception was for one release and was used by"
excepted R-3 2026-12-21; expect_why 1 "$(commit_rec record)" "after its last day the exception is refused" "the row needs its tap case"
excepted R-2 "$today"; expect_why 1 "$(commit_rec record)" "another row can't have one" "row R-2: no exception was ruled for this row"
excepted R-3 "$today"; rec_words="$(git rev-parse HEAD)"; python3 -I -c 'import json,sys; p=sys.argv[1]; r=json.load(open(p)); r["rows"][2]["exception"]["ruling"]="fine"; json.dump(r,open(p,"w"))' "releases/ios/$rec_words.json"
expect_why 1 "$(commit_rec record)" "a record with other words than the ruling's is refused" "isn't the one in cases.json"
reset; rec "releases/ios/$x.json" 'r["rows"][2]["result"]="not tapped (exception)"'
expect_why 1 "$(commit_rec record)" "an untapped row without any exception is refused" "its exception doesn't say by whom"
git checkout -q "$x"
# Nothing may vanish: what an earlier full, passed record tapped is still in the case list, or its end is written down.
with_cases() {   # with_cases <expression on the document `d`>: cases.json with five taps, changed by it
  python3 -I - "$1" <<'PY'
import json, sys
p = "docs/tap-matrix/cases.json"; d = json.load(open(p))
case = lambda row: {"row": row, "expect": {"outcome": "noop"}, "target": {}}
d["groups"] = [{"id": "ws:a", "cases": [case("R-1"), case("R-1"), case("R-2")]}, {"id": "w:b", "cases": [], "discover": {"rules": [{"row": "R-2"}]}},
               {"id": "near:c", "cases": [], "near": [{"row": "R-1"}]}, {"id": "near:p", "cases": [], "near": [{"row": "R-1"}], "proofOnly": True}]
g = {x["id"]: x for x in d["groups"]}
exec(sys.argv[1]); json.dump(d, open(p, "w"))
PY
}
later() {   # later <expression>: the first release and its record, then a commit with the changed list and a record of its own
  reset; with_cases "pass"; git add -A; git commit -qm first; first="$(git rev-parse HEAD)"
  (x="$first"; tree="$(git rev-parse "$first^{tree}")"; rec "releases/ios/$first.json" "${2:-pass}"); git add -A; git commit -qm "first record"
  [ -z "${3:-}" ] || printf '%s' "${3//FIRST/$first}" > docs/tap-matrix/removed.json
  eval "${4:-true}"
  mkdir -p releases/ios; with_cases "$1"; echo "$RANDOM$RANDOM" >> app.swift; git add -A; git commit -qm next; next="$(git rev-parse HEAD)"
  (x="$next"; tree="$(git rev-parse "$next^{tree}")"; rec "releases/ios/$next.json"); commit_rec "next record"
}
expect 0 "$(later pass)" "nothing vanished: the same list passes"
grep -q "every case of 1 earlier full record" "$o/summary.md" && echo "ok   and the summary says what it was compared with" || { echo "FAIL the summary doesn't say it"; exit 1; }
expect 0 "$(later 'g["ws:a"]["cases"].reverse(); d["groups"].reverse(); g["ws:a"]["cases"].append(case("R-3"))')" "another order and one more case pass"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)')" "one of two cases of a row is gone" "ws:a: R-1 had 2 case entries, now 1"
expect_why 1 "$(later 'd["groups"].pop(0)')" "a whole group is gone" "2 thing(s)"
expect_why 1 "$(later 'g["w:b"]["discover"]["rules"] = []')" "a rule for what is drawn is gone" "w:b: R-2 had 1 discover entry, now 0"
expect_why 1 "$(later 'g["near:c"]["near"] = []')" "a near-key rule is gone" "near:c: R-1 had 1 near entry, now 0"
expect_why 1 "$(later 'g["near:c"]["proofOnly"] = True')" "a group only the proof runs still make" "near:c: R-1 had 1 near entry, now 0"
expect 0 "$(later 'd["groups"].pop()')" "a proof-only group was never part of the full run"
expect 0 "$(later 'd["groups"].pop(0)' 'r["result"]="failed"')" "a failed record is no measure"
gone='{"group":"ws:a","how":"case","row":"R-1","left":1,"record":"FIRST","why":"the key is gone from the app","by":"reviewer","date":"2026-12-23"}'
expect 0 "$(later 'g["ws:a"]["cases"].pop(0)' pass "[$gone]")" "an end written down with who, when and why passes"
expect_why 1 "$(later 'del g["ws:a"]["cases"][0:2]' pass "[$gone]")" "written down for one case, two are gone" "ws:a: R-1 had 2 case entries, now 0"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)' pass "[${gone/reviewer/ }]")" "an end nobody allowed" "entry 1 doesn't say by"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)' pass "[${gone/\"left\":1/\"left\":true}]")" "an end that doesn't say how many are left" "entry 1 doesn't say left"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)' pass "[${gone/FIRST/an earlier one}]")" "an end that doesn't say against which record" "entry 1 doesn't say record"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)' pass "[${gone/FIRST/$x}]")" "an end written against an older record doesn't hold for a later one" "ws:a: R-1 had 2 case entries, now 1"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)' pass "" 'git rm -q "releases/ios/$first.json"; git commit -qm "the earlier record is gone"')" "the earlier record was deleted" "ws:a: R-1 had 2 case entries, now 1"
expect_why 1 "$(later 'g["ws:a"]["cases"].pop(0)' pass "" 'sed -i.bak "s/\"result\": \"passed\", \"harness\"/\"result\": \"failed\", \"harness\"/" "releases/ios/$first.json"; rm releases/ios/*.bak; ! git diff --quiet; git add -A; git commit -qm "the earlier record is changed"')" \
  "the earlier record was changed to a failed one" "ws:a: R-1 had 2 case entries, now 1"
expect_why 1 "$(later 'g["ws:a"]["surface"] = "probe"')" "a group turned into a probe, which no full run makes" "ws:a: R-1 had 2 case entries, now 0"
whole="$(later pass)"; git clone -q --depth 1 "file://$t" "$o/shallow" --branch "$(git rev-parse --abbrev-ref HEAD)" 2>/dev/null || true
if python3 -I - "$gate" "$o/shallow" "$t" "$whole" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import check_record as c, subprocess
head = subprocess.run(["git", "-C", sys.argv[2], "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
sys.exit(not (c.record_history(sys.argv[2], head) is None and c.record_history(sys.argv[3], sys.argv[4])))
PY
then echo "ok   a history that isn't all here is refused, a whole one is read"; else echo "FAIL a shallow history was taken for a whole one"; exit 1; fi
python3 -I - "$gate" <<'PY'
import sys; sys.path.insert(0, sys.argv[1]); import vanished as v
doc = {"groups": [{"id": "g", "cases": [{"row": "R-1"}]}]}
say = {"why": "w", "by": "b", "date": "d", "record": "a" * 40}
assert v.vanished(doc, doc, ["R-1", "R-9"], ["R-1"], []) == ["row R-9 left the table"]
assert v.vanished(doc, doc, ["R-1", "R-9"], ["R-1"], [dict(say, row="R-9")]) == []
assert v.vanished({"groups": []}, doc, [], [], []) != [] and v.ended_faults({}) and v.ended_faults(["x"]) and not v.ended_faults([dict(say, row="R-9")])
never = lambda a, b: False
files = {(None, "docs/tap-matrix/cases.json"): '{"groups": []}', (None, "docs/tap-matrix/intent-table.json"): '{"rows": []}'}
faults, _ = v.refusals(lambda c, p: files.get((c, p)), {"a" * 40: {"result": "passed"}}, [], never); assert faults and "can't be read" in faults[0], faults
assert v.refusals(lambda c, p: None, {"a" * 40: {"result": "passed"}}, ["a" * 40], never) == ([], "Nothing may vanish: no earlier full record to compare with; this record's case list is the first.")
assert v.refusals(lambda c, p: None, {"a" * 40: {"result": "passed", "scope": "x"}}, [], never)[0] == [], "a scoped record is no full list"
# How far an entry reaches: less of it is as good as gone, more of it is fine.
def loses(old, new, group={}, was={}, how="near"):
    wrap = lambda r, g: {"groups": [dict({"id": "g", "cases": []}, **({"discover": {"rules": r}} if how == "discover" else {how: r}), **g)]}
    return bool(v.vanished(wrap([dict(e, row="R") for e in old], was), wrap([dict(e, row="R") for e in new], group), [], [], []))
sweep = {"mode": "sweep", "keys": "^A$", "sides": ["above", "below"], "distances": [2, 7]}
assert not loses([sweep], [sweep]) and not loses([sweep], [dict(sweep, distances=[2, 4, 7], sides=["above", "below", "left"])])
assert loses([sweep], [dict(sweep, distances=[7])]) and loses([sweep], [dict(sweep, sides=["above"])]) and loses([sweep], [dict(sweep, keys="^B$")])
assert loses([{k: x for k, x in sweep.items() if k != "sides"}], [sweep]), "no sides named is all four"
edges = {"mode": "edges", "keys": "^A$", "centre": True}
assert loses([edges], [dict(edges, centre=False)]) and not loses([dict(edges, centre=False)], [edges])
read = {"mode": "reading", "keys": ".", "reading": ".", "places": ["above", "beside"], "links": False, "within": 20, "least": 1}
assert loses([read], [dict(read, places=["beside"])]) and loses([read], [dict(read, within=10)]) and loses([read], [dict(read, reading="^x$")]) and loses([read], [dict(read, least=0)])
assert not loses([read], [dict(read, links=True, within=25, least=2)])
assert loses([sweep, dict(sweep, distances=[7])], [sweep]) and not loses([dict(sweep, distances=[7]), sweep], [sweep, dict(sweep, distances=[7, 9])]), "each needs one of its own"
found = {"match": "^A$", "type": "button"}
assert loses([found], [dict(found, match="^A1$")], how="discover") and loses([found], [found], {"onlyKeys": ["A"]}, how="discover") and not loses([found], [found], {}, {"onlyKeys": ["A"]}, how="discover")
assert loses([found], [found], {"gated": [{"target": "^b$"}]}, how="discover") and not loses([found], [found], {}, {"gated": [{"target": "^b$"}]}, how="discover")
flow = lambda *steps: {"target": {"kind": "flow", "steps": list(steps)}}
assert loses([flow({"tapTwice": "A"})], [flow({"tap": "A"})], how="cases") and loses([flow({"tap": "A"}, {"wait": 1}, {"tap": "B"})], [flow({"tap": "A"})], how="cases")
assert not loses([flow({"tap": "A"})], [flow({"tap": "A"}, {"tap": "B"})], how="cases") and loses([{"target": {"kind": "key"}}], [{"target": {"kind": "none"}}], how="cases")
print("ok   fewer sides, distances, places, keys or taps are as good as gone; more are fine")
print("ok   a row that left the table, an earlier list that can't be read, and the first record")
PY
# What a release waits for besides its record: named in the commit, proven on the record's own build. The gate counts and times the commands
# itself, in the raw log of the stand-in home; nothing typed counts.
# waiting <change to the proof, or none> [change to the conditions `c`] [command on the tree of the conditions' commit]: the record's commit
# (its parent has the cases and is what the proof's tests come from), then the record with the proof.
waiting() {
  reset
  echo '{"groups":[{"id":"s","cases":[{"row":"S-ARM","expect":{"outcome":"noop"},"target":{}},{"row":"S-DISARM","expect":{"outcome":"noop"},"target":{}}]}]}' > docs/tap-matrix/cases.json
  mkdir -p Hearth; echo app > Hearth/App.swift; runner="$(commit_rec runner)"
  python3 -I - "${2:-pass}" <<'PY'
import json, sys
json.dump({"groups": [{"id": "g", "cases": [{"row": "R-1", "expect": {"outcome": "noop"}, "target": {}}]}],
           "notAutomated": {"R-3": {"why": "w", "substitute": True, "approval": {"by": "glimpse-82", "date": "2026-12-20", "ruling": "approved"}}}}, open("docs/tap-matrix/cases.json", "w"))
c = [{"row": "S-ARM", "what": "an Arm twice", "service": "alarm_control_panel/alarm_arm_home", "times": 2, "secondAfter": [20, 100], "watch": 95, "by": "b", "date": "2026-12-23", "ruling": "r"},
     {"row": "S-DISARM", "what": "a Disarm once", "service": "alarm_control_panel/alarm_disarm", "times": 1, "secondAfter": None, "watch": 95, "by": "b", "date": "2026-12-23", "ruling": "r"}]
exec(sys.argv[1]); json.dump({"conditions": c}, open("docs/tap-matrix/release-conditions.json", "w"))
PY
  eval "${3:-true}"
  c="$(commit_rec conditions)"; mkdir -p releases/ios
  rec "releases/ios/$c.json" "r['sha']=r['build']['builtFrom']='$c'; r['build']['tree']='$(git rev-parse "$c^{tree}")'"
  [ "$1" = none ] || python3 -I - "$c" "$h64" "$runner" "$1" <<'PY'
import json, sys
x, h, runner = sys.argv[1:4]
arm, off = "alarm_control_panel/alarm_arm_home", "alarm_control_panel/alarm_disarm"
def ask(t, method, path, body="", by="HearthWidgets/1"):
    return {"kind": "request", "method": method, "path": path, "query": "", "body": body, "headers": {"User-Agent": by, "Authorization": "<redacted>"}, "t": t}
post = lambda t, s: ask(t, "POST", "/api/services/" + s, {"entity_id": "alarm_control_panel.home_alarm"})
control = lambda t: {"kind": "control", "stage": "B-idle", "commandMode": "ok", "t": t}
probe = lambda t: {"kind": "probe", "id": f"look-{t}", "t": t}
# As the harness and the home write them: the house set, Hearth opened (it reads, and asks for the plugs), the tap's command, the card's reads,
# the looks at the log, then the reset: one more look, the house set again.
def opened(t):
    return [control(t), {"kind": "control", "probe": 200, "t": t + .01}, {"kind": "event", "event": {"kind": "scope", "scope": "s"}, "t": t + 2},
            ask(t + 2.1, "POST", "/api/template", {"template": "{{ 1 }}"}), ask(t + 3, "GET", "/api/states/alarm_control_panel.home_alarm", by="Hearth/1"),
            ask(t + 4, "POST", "/api/hearth_brain/sandbox/phone/command", {"command": "checkPlugs", "source": "iphone"}, "Hearth/1"), probe(t + 60)]
def case(row, n, at, facts):
    return {"at": at, "detail": "front=springboard screen=- opens=[]", "facts": facts, "group": "s", "method": "testS", "n": n, "outcome": "sends", "result": "passed", "row": row, "target": "flow"}
def cleared(n, at, *sent):
    return {"at": at, "detail": f"cleared the operation of {', '.join(sent)}; the card's keys then: Try again", "facts": {"expected": list(sent), "sent": list(sent)},
            "group": "s", "method": "testS", "n": n, "outcome": "", "result": "reset", "row": "RESET", "target": "alarm state"}
arm1, arm2, disarm, last = post(1001.0, arm), post(1023.5, arm), post(2000.5, off), probe(2100.5)
log = opened(900.0) + [arm1, ask(1002.0, "GET", "/api/states/alarm_control_panel.home_alarm"), arm2, probe(1060.0), probe(1100.5), probe(1103.0)] \
    + opened(1110.0) + opened(1900.0) + [disarm, ask(2001.0, "GET", "/api/states/alarm_control_panel.home_alarm"), last, probe(2103.0)] + opened(2110.0)
results = [case("S-ARM", 1, 1101.0, {"sent": [arm.replace("/", ".")] * 2}), cleared(2, 1112.0, *[arm.replace("/", ".")] * 2),
           case("S-DISARM", 3, 2101.0, {"sent": [off.replace("/", ".")]}), cleared(4, 2112.0, off.replace("/", "."))]
number = True
p = {"sha": x, "app": h, "widgets": h, "runner": runner, "readBy": "reviewer", "readOn": "2026-12-23"}
exec(sys.argv[4])
if number:
    log.sort(key=lambda e: e["t"])
    for i, e in enumerate(log): e["seq"] = i + 1
if "drop" in p: log.remove(p.pop("drop"))
p.setdefault("log", "".join(json.dumps(e) + "\n" for e in log)); p.setdefault("results", "".join(json.dumps(r) + "\n" for r in results))
json.dump({k: v for k, v in p.items() if v is not None}, open(f"releases/ios/{x}.conditions.json", "w"))
PY
  commit_rec "record and proof"
}
expect 0 "$(waiting pass)" "both conditions proven on the record's build, each with the harness's own reset line: accepted, the proof beside the record"
for said in "proven separately on the same build" "made on our own Mac and is NOT attested by GitHub; reviewer read its raw log" "^- S-ARM: an Arm twice$" "^- S-DISARM: a Disarm once$"; do
  grep -q "$said" "$o/summary.md" || { echo "FAIL the summary doesn't say: $said"; cat "$o/summary.md"; exit 1; }
done; echo "ok   and the summary names both rows, proven separately, on our own Mac, not attested"
expect_why 1 "$(waiting none)" "a condition without any proof" "release condition S-DISARM: there is no proof that it passed"
refused() { expect_why 1 "$(waiting "$1" "${4:-pass}" "${5:-true}")" "$2" "$3"; }
refused 'p["log"] = None' "no raw log" "raw log is missing"
refused 'p["log"] = "{cut"' "a raw log that can't be read" "raw log is missing or can't be read"
refused 'p["results"] = None' "no raw results" "raw results are missing"
refused 'p.update(log=None, results=None, rows={"S-ARM": {"result": "passed", "sent": 2}, "S-DISARM": {"result": "passed", "sent": 1}})' "typed-in counts instead of the log" "raw log is missing"
refused 'log.append(post(1060.5, arm))' "three Arms" "alarm_control_panel/alarm_arm_home was sent 3 times, not exactly 2"
refused 'log.append(post(1060.5, arm)); p["drop"] = log[-1]' "three Arms, one line taken out of the log" "the home's raw log has a gap"
refused 'log.append(post(2500.0, arm))' "a third Arm long after the watch" "alarm_control_panel/alarm_arm_home was sent 3 times"
refused 'log.remove(arm2)' "one Arm" "alarm_control_panel/alarm_arm_home was sent 1 times, not exactly 2"
refused 'arm2["t"] = 1020.0' "the second Arm too early" "the second alarm_control_panel/alarm_arm_home came 19 s after the first"
refused 'arm2["t"] = 1102.0' "the second Arm too late" "the second alarm_control_panel/alarm_arm_home came 101 s after the first"
refused 'log.append(post(2030.0, off))' "two Disarms" "alarm_control_panel/alarm_disarm was sent 2 times, not exactly 1"
refused 'log.append(post(2030.0, "lock/unlock"))' "another command in the run" "sent lock/unlock too"
refused 'next(e for e in log if "command" in e.get("body", ""))["body"]["command"] = "startCharging"' "a ChargePoint command in the run" "sent phone/command startCharging too"
refused 'log = [e for e in log if e["t"] <= 2050]; log.append(probe(2090.0))' "not watched long enough" "S-DISARM: the home wasn't watched for 95 s"
refused 'log.append(control(2050.0))' "the home changed under the watch" "the home was changed while it was watched"
refused 'number = False; [e.update(seq=i + 1) for i, e in enumerate(log)]; log[9]["t"] = 1.0' "a log out of order" "isn't in order"
refused 'results[2]["result"] = "failed"' "a failed case" "isn't a pass (S-DISARM: failed)"
refused 'del results[2]' "a case without its result" "S-DISARM: there is no proof that it passed"
refused 'results.append(dict(results[0]))' "a case with two results" "not one pass"
refused 'results[1]["result"] = "failed"' "a reset the harness itself failed" "an alarm reset that isn't in order (its result is failed)"
refused 'del results[1]["facts"]' "a reset that doesn't say what was sent" "isn't in order (a tap sent None"
refused 'results[1]["facts"]["sent"].append("alarm_control_panel.alarm_arm_home")' "a reset of more commands than its case expects" "isn't in order (a tap sent \['alarm_control_panel.alarm_arm_home', 'alarm_control_panel.alarm_arm_home', 'alarm_control_panel.alarm_arm_home'\]; its case expects"
refused 'results[3]["facts"]["sent"] = ["lock.unlock"]' "a reset of a command its case doesn't expect" "isn't in order (a tap sent \['lock.unlock'\]; its case expects"
refused 'results.append(dict(results[1], row="S-ARM"))' "a case that says reset instead of passed" "isn't a pass (S-ARM: reset)"
refused 'results[0]["at"] = 5000.0' "a result from another time" "wasn't written right after the watch"
refused 'p["sha"] = "c" * 40' "a proof for another commit" "proof is for cccccccccccc"
refused 'p["app"] = "b" * 64' "a proof on another app" "proven on another build (its app"
refused 'del p["widgets"]' "a proof that doesn't say which widgets" "proven on another build (its widgets"
refused 'p["readBy"] = " "' "nobody read it" "who read the raw log and when"
own="aren't from an earlier commit of the record's own history"
refused 'p["runner"] = "main"' "no commit for the tests" "$own"
refused 'p["runner"] = "b" * 40' "tests from a commit that isn't there" "$own"
refused 'p["runner"] = x' "tests from the record's own commit, which has none" "$own"
refused pass "tests whose app is another" "whose app isn't the record's" pass 'echo other > Hearth/App.swift'
refused "p['runner'] = '$x'" "tests from a commit without the cases" "has no case for it"
refused pass "a condition that doesn't say who ruled it" "a condition doesn't say its row" 'c[0]["by"] = ""'
refused pass "two commands without the second one's times" "a second command needs its earliest" 'c[0]["secondAfter"] = None'
refused pass "the same row twice" "names a row or a command twice" 'c[1] = c[0]'
refused pass "an empty list" "release-conditions.json can't be read" 'c.clear()'
git checkout -q "$x"
echo "check_record: all gate tests passed"
