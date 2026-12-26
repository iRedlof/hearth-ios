#!/bin/bash
# The hosted, sharded run's own tests (tap-matrix-sim.yml): the plan, the shards' merge and the gate's
# check of a hosted record against GitHub. Linux and macOS; standard tools and python3 only.
# - ci_plan.py picks exactly run.sh's methods (its own selection, extracted from run.sh, run on the
#   real cases.json and scopes.json), puts each in exactly one shard, and refuses an unclean gating run;
# - ci_shard.sh, on stand-ins for the Simulator: each method once over its chunks, part.json after each, a red tap never
#   fails the job, a stop does;
# - ci_assemble.py + record.py: a complete run passes; every broken rule of ci_assemble.py's list fails the record, each
#   for its own reason;
# - publish_part.sh: every attempt goes out, and nothing with a path of this Mac;
# - check_record.py with a stand-in `gh`: a hosted record passes only with its attestation (commit,
#   run, attempt, hosted runner) and a successful run whose shard jobs match; a joined one only if both its runs do;
#   --require-attested refuses a Mac record, whole or part. Each refusal is checked for its own reason.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; real="$(cd "$here/../.." && pwd)"
t="${TEST_CI_DIR:-$(mktemp -d)}"; trap '[ -n "${TEST_CI_DIR:-}" ] || rm -rf "$t"' EXIT
ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; exit 1; }

# 0. Every script here parses on the system's own python3 (3.9 on a Mac): the release gate runs check_record.py, and all it
# imports, with whichever python3 the machine has.
if [ -x /usr/bin/python3 ]; then
  for f in "$here"/*.py; do
    /usr/bin/python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$f" 2> "$t/parse" \
      || fail "$(basename "$f") doesn't parse on /usr/bin/python3 ($(/usr/bin/python3 -V 2>&1)): $(tail -1 "$t/parse")"
  done
  ok "every script parses on /usr/bin/python3 ($(/usr/bin/python3 -V 2>&1))"
fi

# 1. The plan: run.sh's own selection (the python it runs, cut from run.sh) against ci_plan.py's.
python3 -I - "$here/run.sh" "$t/runsh_select.py" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r"methods=\"\$\(python3 -I -c '\n(.*?)' docs/tap-matrix/cases.json", s, re.S)
assert m, "run.sh's method selection wasn't found"
open(sys.argv[2], "w").write(m.group(1))
PY
sha="$(printf 'f%.0s' $(seq 1 40))"
self_tests="$(sed -n 's/^methods="\(testSelf.*\) \$methods"$/\1/p' "$here/run.sh")"; [ -n "$self_tests" ] || fail "run.sh's self-tests weren't found"
for args in "|" "|testCpWidget00A,testApp" "|testProbeAcceptOnce,testApp"; do
  scope="${args%%|*}"; only="${args#*|}"
  # run.sh runs the self-tests first, then its selection.
  want="$(printf '%s\n' $self_tests
          cd "$real" && python3 -I "$t/runsh_select.py" docs/tap-matrix/cases.json "$only" "$scope" docs/tap-matrix/scopes.json)"
  python3 -I "$here/ci_plan.py" --sha "$sha" --shards 4 --scope "$scope" --only "$only" --out "$t/plan.json" >/dev/null 2>&1
  got="$(python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print("\n".join(p["methods"]))' "$t/plan.json")"
  [ "$want" = "$got" ] || fail "ci_plan.py picks other methods than run.sh (scope '$scope', only '$only')"
  python3 -I - "$t/plan.json" <<'PY' || fail "a method isn't in exactly one shard (scope '$scope', only '$only')"
import collections, json, sys
p = json.load(open(sys.argv[1])); c = collections.Counter(m for s in p["shards"] for m in s["methods"])
sys.exit(0 if sorted(c) == sorted(p["methods"]) and set(c.values()) == {1} and p["shardCount"] == len(p["shards"]) else 1)
PY
done
ok "the plan runs exactly run.sh's methods (full, --only, a probe by name), each once, in exactly one shard"
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 8 --mac-surfaces cp-lock,cp-island,cp-compact --out "$t/plan.json" >/dev/null 2>&1
python3 -I - "$t/plan.json" "$real/docs/tap-matrix/cases.json" $self_tests <<'PY' && ok "with a Mac part: every method in exactly one part, the Mac's are its surfaces' and the self-tests" || fail "the Mac's part"
import collections, json, sys
p, g, self_tests = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))["groups"], sys.argv[3:]
on = collections.defaultdict(set)
for x in g: on[x["method"]].add(x["surface"])
there = {"cp-lock", "cp-island", "cp-compact"}
want = self_tests + [m for m in p["methods"] if on.get(m) and on[m] <= there]
c = collections.Counter(p["mac"]["methods"] + [m for s in p["shards"] for m in s["methods"]])
parts = p["mac"]["parts"]; each = collections.Counter(m for q in parts for m in q["methods"])
sys.exit(0 if p["mac"]["methods"] == want and len(want) > len(self_tests) and sorted(c) == sorted(p["methods"]) and set(c.values()) == {1}
         and len(parts) > 1 and [q["index"] for q in parts] == list(range(1, len(parts) + 1)) and sorted(each) == sorted(want) and set(each.values()) == {1}
         and parts[0]["methods"][:len(self_tests)] == self_tests and all(q["expectedSeconds"] <= 45 * 60 for q in parts) else 1)
PY
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 8 --mac-surfaces cp-lock,cp-island,cp-compact --out "$t/plan2.json" >/dev/null 2>&1
cmp -s "$t/plan.json" "$t/plan2.json" && ok "the same commit is always split the same way" || fail "two plans of one commit differ"
n="$(python3 -I "$here/ci_plan.py" --sha "$sha" --shards 40 --only testApp,testDeepLinks --out "$t/plan.json" 2>/dev/null)"
[ "$n" = "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10]" ] && ok "no more shards than methods" || fail "shards beyond the methods: $n"
python3 -I - "$here" <<'PY' && ok "shards are balanced by weight, longest first" || fail "the split isn't balanced"
import sys; sys.path.insert(0, sys.argv[1]); import ci_plan
parts, loads = ci_plan.split(["a", "b", "c", "d", "e"], 2, {"a": 50, "b": 40, "c": 30, "d": 20, "e": 10})
sys.exit(0 if sorted(loads) == [70, 80] and parts[0] == ["a", "d", "e"] else 1)
PY
refuses() {   # refuses <label> <words> -- args…
  local label="$1" words="$2"; shift 3
  if out="$(python3 -I "$here/ci_plan.py" --sha "$sha" --out "$t/x.json" "$@" 2>&1)"; then fail "$label (it planned)"; fi
  echo "$out" | grep -q -- "$words" && ok "$label" || fail "$label: refused, but not for '$words' ($out)"
}
refuses "two Gates on one Simulator are refused" "testNearAlarmGate needs a Simulator to itself" -- --shards 1 --only testNearAlarmGate,testNearLightsLargeGate
refuses "... and a Gate beside another method" "needs a Simulator to itself" -- --shards 1 --only testNearAlarmGate,testApp
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 1 --only testNearAlarmGate --out "$t/alone.json" >/dev/null 2>&1 && ok "one Gate by itself is planned, with the self-tests" || fail "a Gate alone was refused"
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 3 --only testDeepLinks,testApp,testNearAlarmGate --out "$t/alone.json" >/dev/null 2>&1
python3 -I - "$t/alone.json" <<'PY' && ok "on GitHub it gets a shard of its own, after the others" || fail "on GitHub a Gate shares its shard"
import json, sys
shards = [[m for m in s["methods"] if not m.startswith("testSelf")] for s in json.load(open(sys.argv[1]))["shards"]]
sys.exit(0 if len(shards) == 3 and shards[-1] == ["testNearAlarmGate"] and sorted(m for s in shards[:-1] for m in s) == ["testApp", "testDeepLinks"] else 1)
PY
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 1 --only testDeepLinks,testApp,testNearAlarmGate,testNearLightsLargeGate,testNearAlarm --mac-surfaces testApp,widget --out "$t/alone.json" >/dev/null 2>&1
python3 -I - "$t/alone.json" <<'PY' && ok "on the Mac each Gate is a part of its own, after the others" || fail "a Gate shares its part"
import json, sys
parts = [q["methods"] for q in json.load(open(sys.argv[1]))["mac"]["parts"]]
sys.exit(0 if parts[-2:] == [["testNearAlarmGate"], ["testNearLightsLargeGate"]] and not any("Gate" in m for q in parts[:-2] for m in q) and sum(map(len, parts)) == 8 + 4 else 1)
PY
# The practice switch: only ChargePoint's sweeps, only cases that are there, none forgotten; never on GitHub.
python3 -I - "$here" <<'PY' && ok "the practice switch takes named cases of ChargePoint's sweeps, and nothing else" || fail "practice_cases.py"
import json, sys
sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
from practice_cases import fault
g = json.load(open(sys.argv[1] + "/../../docs/tap-matrix/cases.json"))["groups"]; a, b = "cpw:04-offer#0", "cpw:19-snoozed#1"; of = {c["id"]: x["method"] for x in g for c in x.get("cases", [])}
assert fault(g, [of[a], of[b]], [a, b]) is None and fault(g, [of[a]], [a]) is None
other = next(x["id"] for y in g if y["surface"] == "widget" for x in y.get("cases", []))
for ms, ids, why in (([], [a], "--only"), ([of[a]], [], "no case"), ([of[a]], [a, a], "twice"), ([of[a], "testDeepLinks"], [a], "runs whole"), ([of[a]], [a, "cpw:04-offer#99"], "is no case"),
                     ([of[a]], [a, other], "is no case"), ([of[a]], [a, b], "doesn't name"), ([of[a], of[b]], [a], "no case of")):
    assert why in (fault(g, ms, ids) or ""), (ms, ids, fault(g, ms, ids))
PY
code=0; out="$(TAPMATRIX_ONLY_CASES="cpw:04-offer#0" bash "$here/ci_shard.sh" 2>&1)" || code=$?; [ "$code" = 2 ] && grep -q "practice on the Mac only" <<<"$out" && ok "a shard on GitHub refuses the practice switch" || fail "a shard took the practice switch: $out"
code=0; out="$(TAPMATRIX_TRIAL=press bash "$here/ci_shard.sh" 2>&1)" || code=$?; [ "$code" = 2 ] && grep -q "practice on the Mac only" <<<"$out" && ok "a shard on GitHub refuses the trial switch" || fail "a shard took the trial switch: $out"
# run-first.json: the order of the Mac's parts, and nothing else.
echo '{"methods": ["testWidgetState22", "testNearAlarmGate", "testDeepLinks", "testCpWidgetStale00"]}' > "$t/first.json"; echo '{"methods": ["testNoSuchMethod"]}' > "$t/first-gone.json"
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 1 --mac-surfaces widget,cp-widget,app,app-ask --first "$t/first.json" --out "$t/first-plan.json" >/dev/null 2>&1
[ "$(python3 -I -c 'import json,sys; q=json.load(open(sys.argv[1]))["mac"]["parts"][0]["methods"]; print([m for m in q if not m.startswith("testSelf")])' "$t/first-plan.json")" = "['testCpWidgetStale00', 'testWidgetState22']" ] \
  && ok "the plan reads run-first.json: its methods of this run are the first part, after the self-tests" || fail "run-first.json isn't read"
python3 -I - "$here" <<'PY' && ok "what is named to run first is in the first parts, each Gate still alone, every method once and the self-tests once at the start" || fail "the order of the Mac's parts"
import collections, sys
sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
import ci_plan as c
ms = [f"t{i}" for i in range(30)] + ["gA", "gB"]; w = {m: 900 + 10 * i for i, m in enumerate(ms)}; gates = {"gA", "gB"}
def parts(early): return c.mac_parts(ms, w, frozenset(gates), frozenset(early))
early = {"t3", "t9", "t10", "t11", "t12", "gB"}; p = parts(early); flat = [m for q in p for m in q["methods"]]
assert sorted(flat) == sorted(c.SELF_TESTS + ms) and p[0]["methods"][:len(c.SELF_TESTS)] == c.SELF_TESTS and [q["index"] for q in p] == list(range(1, len(p) + 1))
own = [m for m in flat if m not in c.SELF_TESTS]; assert set(own[:len(early)]) == early, own
assert all(len(q["methods"]) == 1 for q in p if set(q["methods"]) & gates) and all(q["expectedSeconds"] <= c.MAC_PART_SECONDS for q in p)
assert parts(()) == parts({"elsewhere"}) == parts(ms) == c.mac_parts(ms, w, frozenset(gates)) and len(p) <= len(parts(())) + 1, "without the list the plan isn't what it was"
PY
python3 -I - "$here" <<'PY' && ok "a method longer than a part has a part of its own, and the others are split no further for it" || fail "a long method splits the plan"
import sys
sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
import ci_plan as c
ms = [f"t{i}" for i in range(40)]; w = {m: 900 for m in ms}; w.update({m: 360 for m in c.SELF_TESTS}); before = len(c.mac_parts(ms, w))
w.update(t7=3600 + c.MAC_START_LESS, t8=c.MAC_PART_SECONDS + c.MAC_START_LESS + 1); p = c.mac_parts(ms, w); flat = [m for q in p for m in q["methods"]]
assert sorted(flat) == sorted(c.SELF_TESTS + ms) and before <= len(p) <= before + 2, (before, len(p))
long = [q for q in p if q["expectedSeconds"] > c.MAC_PART_SECONDS]
assert sorted(m for q in long for m in q["methods"]) == ["t7", "t8"] and p[0] not in long, long
PY
# The two long runs (ci_part.py) are never in the Mac's first part: not by the real weights, named to run first or not, and a plan that has one there is refused.
echo '{"methods": ["testNearLightsLarge", "testNearThermoMedium"]}' > "$t/first-long.json"
for first in "$real/docs/tap-matrix/run-first.json" "$t/first-long.json"; do
  python3 -I "$here/ci_plan.py" --sha "$sha" --shards 1 --mac-surfaces widget,cp-widget,app,app-ask --first "$first" --out "$t/long-plan.json" > "$t/long.txt" 2>&1 || fail "the plan with the long runs: $(cat "$t/long.txt")"
  python3 -I -c 'import json, sys
sys.path.insert(0, sys.argv[2]); sys.dont_write_bytecode = True
import ci_part
parts = json.load(open(sys.argv[1]))["mac"]["parts"]; at = {m: p["index"] for p in parts for m in p["methods"]}
sys.exit(not (len(parts) > 1 and all(at[m] > 1 for m in ci_part.LONG_RUNS)))' "$t/long-plan.json" "$here" || fail "a long run is in the Mac's first part ($first)"
done; ok "the long runs are never in the Mac's first part, by the real cases and weights, named to run first or not"
echo '{"seconds": {"testNearLightsLarge": 360, "testNearThermoMedium": 360}}' > "$t/w-long.json"
refuses "a plan with a long run in the Mac's first part is refused" "testNearLightsLarge, testNearThermoMedium needs more room" -- --shards 1 --mac-surfaces widget --first "$t/first-long.json" --weights "$t/w-long.json"
refuses "a list that names a method that is gone is refused" "names no method of cases.json: testNoSuchMethod" -- --shards 1 --mac-surfaces widget --first "$t/first-gone.json"
refuses "a recorded run with --only is refused (clean runs only)" "a recorded run is a clean run" -- --shards 4 --record --only testApp
refuses "a scope with no owner approval is refused" "has no owner approval" -- --shards 4 --scope no-such-scope
refuses "--only naming no method is refused" "names no method" -- --shards 4 --only testNoSuchMethod
refuses "a Mac part on a surface that doesn't exist is refused" "names no surface" -- --shards 4 --mac-surfaces cp-lokc
refuses "... or on a method that doesn't exist" "no method of this run: testLiveActivity99" -- --shards 4 --mac-surfaces cp-widget,testLiveActivity99
refuses "... or a self-test, which the Mac runs anyway" "no method of this run: testSelfWorking" -- --shards 4 --mac-surfaces cp-widget,testSelfWorking
# One method of a surface stays on the Mac while the rest of it is on GitHub: still each method in exactly one place.
python3 -I "$here/ci_plan.py" --sha "$sha" --shards 4 --mac-surfaces cp-widget,cp-island,cp-compact,widget,app,testLiveActivity01 --out "$t/plan3.json" >/dev/null 2>&1
python3 -I - "$t/plan3.json" "$real/docs/tap-matrix/cases.json" <<'PY' || fail "a method named for the Mac isn't there, or a method isn't in exactly one place"
import collections, json, sys
p, cases = (json.load(open(f)) for f in sys.argv[1:])
hosted = [m for s in p["shards"] for m in s["methods"]]; mac = [m for x in p["mac"]["parts"] for m in x["methods"]]
lock = {g["method"] for g in cases["groups"] if g["surface"] == "cp-lock" and not g.get("proofOnly")}; seen = collections.Counter(hosted + mac)
assert p["mac"]["named"] == ["testLiveActivity01"] and "cp-lock" not in p["mac"]["surfaces"]
assert "testLiveActivity01" in mac and lock - {"testLiveActivity01"} <= set(hosted), "the wrong place"
assert set(seen) == set(p["methods"]) and set(seen.values()) == {1} and sorted(mac) == sorted(p["mac"]["methods"])
PY
ok "one method can stay on the Mac while the rest of its surface is on GitHub, each in exactly one place"
refuses "a short sha is refused" "full 40-hex" -- --shards 4 --sha abc
refuses "zero shards are refused" "must be 1.." -- --shards 0

# 2. A shard, in chunks, on stand-ins for the Simulator and the products (the real script, in a throwaway repo).
r="$t/repo"; mkdir -p "$r/docs/tap-matrix" "$r/scripts/tap-matrix"
cp "$here/record.py" "$here/symptoms.py" "$here/tile_times.py" "$here/ci_assemble.py" "$here/ci_plan.py" "$here/ci_part.py" "$here/ci_provenance.py" "$here/ci_runs.py" "$here/release_xcode.py" "$here/ci_shard.sh" \
   "$here/publish_part.sh" "$here/build_identity.py" "$here/repeats.py" "$here/fullrun.py" "$here/stop_rule.py" "$r/scripts/tap-matrix/"
cat > "$r/scripts/tap-matrix/sim_session.sh" <<'SH'
#!/bin/bash
# What the shard asked for, in $SEEN; mB finds something, $DROP is stopped half way.
[ "$1" != stub-state ] || { echo "$TAPMATRIX_EVIDENCE" >> "$SEEN.state"; exit 0; }   # asked however a chunk ends; it taps nothing
echo "$*" >> "$SEEN"; w="$TAPMATRIX_WORK"
case "$1" in
setup) echo "iOS 27.0 (24A434)" > "$w/runtime-build"; [ "$(grep -c '^setup' "$SEEN")" -gt "${NO_SETUP:-0}" ] || exit 1 ;;
method) [ -n "${3:-}" ] || { echo "no settle record asked for" >&2; exit 9; }
  echo "$2" >> "$w/../evidence-1/stub-log.jsonl"   # the one log the stub writes all along
  [ "$2" != "${NOTHING:-}" ] || exit 1   # it leaves no exit status
  if [ "$2" = "${RESTLESS:-}" ]; then echo "{\"method\": \"$2\", \"settled\": false, \"looks\": 25, \"seconds\": 1500}" >> "$3"; exit 75; fi
  echo "{\"method\": \"$2\", \"settled\": true, \"looks\": 12, \"seconds\": 0}" >> "$3"
  [ "$2" != "${DROP:-}" ] || kill -TERM "$PPID"; [ "$2" != "${DROP:-}" ] || exit 1
  if [ "$2" = "${WRONG:-}" ]; then echo "{\"method\": \"$2\", \"rc\": 86, \"watchdog\": false, \"stored\": 1, \"faults\": 0}" >> "$w/methods.jsonl"; echo "$2: x" > "$TAPMATRIX_EVIDENCE/STOPPED"; exit 86; fi
  rc=0; [ "$2" != mB ] || rc=65; [ "$2" != "${ODD:-}" ] || rc=75
  echo "{\"method\": \"$2\", \"rc\": $rc, \"watchdog\": false, \"stored\": 1, \"faults\": 0}" >> "$w/methods.jsonl"; [ "$rc" != 75 ] || exit 75; exit $((rc > 0)) ;;
stub) echo stub > "$w/../evidence-1/stub-log.jsonl" ;;
late) [ "$(grep -c '^late' "$SEEN")" = "${LATE:-0}" ] || exit 0
  perl -pi -e 's/"rc": -?\d+/"rc": 86/ if eof' "$w/methods.jsonl"; echo "late: x" > "$TAPMATRIX_EVIDENCE/STOPPED"; exit 86 ;;
esac
SH
echo 'print("Xcode 27.3 Build version 27C47, CoreSimulator 1")' > "$r/scripts/tap-matrix/toolchain.py"
cd "$r"; git init -q; git config user.email t@e; git config user.name t
echo '{"rows":[{"id":"R-A","flag":"OK"},{"id":"R-B","flag":"OK"},{"id":"R-C","flag":"OK"},{"id":"R-L","flag":"OK"}]}' > docs/tap-matrix/intent-table.json
mkdir -p .github/workflows; cp "$real/docs/tap-matrix/release-xcode.json" docs/tap-matrix/; cp "$real/.github/workflows/ios-release.yml" .github/workflows/; unset GITHUB_WORKFLOW_REF
echo '{"seconds": {"mL": 3300}}' > docs/tap-matrix/shard-weights.json   # so the Mac has two parts: the self-tests, and mL
echo table > docs/tap-matrix/intent-table.md; echo '{"rows":{}}' > docs/tap-matrix/known-failing.json; echo '{}' > docs/tap-matrix/scopes.json
cat > docs/tap-matrix/cases.json <<'J'
{"groups":[{"id":"ga","surface":"s","method":"mA","discover":{"rules":[{"row":"R-A"}]},"cases":[{"id":"ga#0","row":"R-A"}]},
 {"id":"gb","surface":"s","method":"mB","cases":[{"id":"gb#0","row":"R-B"}]},
 {"id":"gc","surface":"s","method":"mC","cases":[{"id":"gc#0","row":"R-C"}]},
 {"id":"gl","surface":"lock","method":"mL","cases":[{"id":"gl#0","row":"R-L","target":{"steps":[{"tap":"a"},{"mark":true,"sent":["light.turn_on"]},{"tap":"b","within":1}]},"expect":{"service":"lock.lock"}}]}],"notAutomated":{}}
J
git add -A; git commit -qm base; S="$(git rev-parse HEAD)"; T="$(git rev-parse "$S^{tree}")"
part_of_mac=""; by_run=""; shards=2
plan_() { python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards "$shards" --record ${part_of_mac:+--mac-surfaces lock} --out "$t/plan.json" >/dev/null 2>&1; }
plan_
SELF="$(python3 -I -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["selfTests"]))' "$t/plan.json")"
p="$t/dd/Build/Products"; d="$p/Debug-iphonesimulator"
mkdir -p "$d/Hearth.app/PlugIns/HearthWidgets.appex" "$d/HearthTapMatrixTests.xctest" "$t/identity"
echo app > "$d/Hearth.app/Hearth"; echo widgets > "$d/Hearth.app/PlugIns/HearthWidgets.appex/HearthWidgets"; echo tests > "$d/HearthTapMatrixTests.xctest/HearthTapMatrixTests"
touch "$p/HearthTapMatrix_x.xctestrun"; printf '{"sha":"%s","tree":"%s"}\n' "$S" "$T" > "$t/dd/tapmatrix-built-from.json"
python3 -I scripts/tap-matrix/build_identity.py --dd "$t/dd" --out "$t/identity/build.json" >/dev/null; cp "$t/identity/build.json" "$t/build.json"
# One rule for what a full run makes: the planner's, run.sh's own picker and vanished.py's, on the real list and with one group made a probe or a repeat.
python3 -I - "$here" <<'PY' && ok "the planner, run.sh and the check that nothing vanished agree on what a full run makes" || fail "they don't agree on what a full run makes"
import json, os, re, subprocess, sys, tempfile
sys.path.insert(0, sys.argv[1]); import ci_plan, vanished
docs = sys.argv[1] + "/../../docs/tap-matrix/"; d = json.load(open(docs + "cases.json")); runsh = open(sys.argv[1] + "/run.sh").read()
pick = re.search(r"-c '((?:(?!').)*proofOnly(?:(?!').)*)' docs/tap-matrix/cases.json", runsh, re.S)[1]
def three(d):
    with tempfile.TemporaryDirectory() as t:
        json.dump(d, open(t + "/c.json", "w"))
        a = subprocess.run([sys.executable, "-I", "-c", pick, t + "/c.json", "", "", docs + "scopes.json"], capture_output=True, text=True, check=True).stdout.split()
    ids = {k[0] for k in vanished.tapped(d)}
    return set(a), set(ci_plan.select_methods(d, "", {}, "")), {g["method"] for g in d["groups"] if g["id"] in ids}
a, b, c = three(d); assert a == b == c and a, (a ^ b, b ^ c)
solo = [m for m in sorted(a) if sum(g["method"] == m for g in d["groups"]) == 1][0]
for change in ({"surface": "probe"}, {"proofOnly": True}):
    e = {"groups": [dict(g, **change) if g["method"] == solo else g for g in d["groups"]]}
    x, y, z = three(e); assert x == y == z == a - {solo}, (solo, change)
PY
# A Debug build's code is in <name>.debug.dylib; the executable is only its starter (review, 2026-12-23).
hash_() { python3 -I scripts/tap-matrix/build_identity.py --dd "$t/dbg" --out "$t/dbg.json" >/dev/null && python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$t/dbg.json" "$1"; }
b="$t/dbg/Build/Products/Debug-iphonesimulator/Hearth.app"; w="$b/PlugIns/HearthWidgets.appex"; mkdir -p "$w"
plain="$(echo app | shasum -a 256 | cut -d' ' -f1)"; echo app > "$b/Hearth"; echo widgets > "$w/HearthWidgets"
[ "$(hash_ app)" = "$plain" ] && ok "the build's identity: a program without a debug dylib is its executable" || fail "a plain executable's hash"
for one in "app $b/Hearth" "widgets $w/HearthWidgets"; do n="${one%% *}"; q="${one#* }"
  echo "@rpath/${q##*/}.debug.dylib" > "$q"; [ "$(hash_ "$n")" = None ] && ok "the build's identity: $n is only a starter without its dylib, so it has no hash" || fail "a starter alone was hashed ($n)"
  echo code1 > "$q.debug.dylib"; one="$(hash_ "$n")"; echo code2 > "$q.debug.dylib"; two="$(hash_ "$n")"
  [ ${#one} = 64 ] && [ ${#two} = 64 ] && [ "$one" != "$two" ] && ok "the build's identity: other code in $n's dylib alone is another hash" || fail "the dylib isn't in the hash of $n ($one, $two)"
  echo "@rpath/${q##*/}.debug.dylib more" > "$q"; [ "$(hash_ "$n")" != "$two" ] && ok "the build's identity: another starter of $n is another hash too" || fail "the starter isn't in the hash of $n"
done
export SEEN="$t/seen"
chunks_() { local c; for c in 1 2 3; do bash scripts/tap-matrix/ci_shard.sh chunk $c 3 "$t/plan.json" 1 "$t/dd" "$t/identity" "$t/s1" > "$t/chunk.txt" 2>&1 || return 1; done; }
finished() { python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["finished"], p["done"], p["part"], p["runtime"])' "$t/s1/part.json"; }
shards=1; plan_; : > "$SEEN"; rm -rf "$t/s1"
chunks_ || { cat "$t/chunk.txt"; fail "a shard with a red tap failed its job: it would be run again"; }
[ "$(grep -c "/evidence-[123]$" "$SEEN.state")" = 3 ] && ok "each chunk's upload says whether the stub still ran" || fail "the stub's state: $(cat "$SEEN.state")"
[ "$(finished)" = "True $(($(wc -w <<<"$SELF") + 4)) 1 iOS 27.0 (24A434)" ] && ok "a shard that ran is finished and passes its job, a red tap in it or not" || fail "the finished shard: $(finished)"
[ "$(grep '^method' "$SEEN" | sort | uniq -c | awk '$1 != 1' | wc -l | tr -d ' ') $(grep -c '^method' "$SEEN") $(grep -c '^setup' "$SEEN")" = "0 $(($(wc -w <<<"$SELF") + 4)) 1" ] \
  && ok "each method runs once over the chunks, on one Simulator" || fail "the chunks: $(cat "$SEEN")"
# The setup: a step of its own, one more try before the first tap, both tries kept (coordinator, 2026-12-23).
setups() { python3 -I -c 'import json,sys; print([s["failed"] for s in json.load(open(sys.argv[1]))["setups"]])' "$t/s1/part.json"; }
only_setup() { bash scripts/tap-matrix/ci_shard.sh setup 1 3 "$t/plan.json" 1 "$t/dd" "$t/identity" "$t/s1" > "$t/chunk.txt" 2>&1; }
[ "$(setups)" = "['']" ] && ok "a setup that worked at once is in the part, with its time" || fail "setups: $(setups)"
rm -rf "$t/s1"; : > "$SEEN"
only_setup && [ "$(tr '\n' ' ' < "$SEEN")" = "setup stub " ] && chunks_ && [ "$(grep -c '^setup' "$SEEN")" = 1 ] && [ "$(finished | cut -d' ' -f1)" = True ] && ok "the setup can be a step of its own, and chunk 1 doesn't make it again" || fail "the setup's own step: $(cat "$SEEN")"
rm -rf "$t/s1"; : > "$SEEN"
NO_SETUP=1 chunks_ && [ "$(head -4 "$SEEN" | tr '\n' ' ')" = "setup teardown setup stub " ] && [ "$(setups) $(finished | cut -d' ' -f1)" = "['setup', ''] True" ] && ok "a setup that fails once is made again from nothing, and the failed try stays in the part" || fail "one failed setup: $(setups), $(head -5 "$SEEN")"
rm -rf "$t/s1"; : > "$SEEN"
if NO_SETUP=2 only_setup; then fail "a shard whose setup failed twice went on"; fi
[ "$(tr '\n' ' ' < "$SEEN")" = "setup teardown setup " ] && [ "$(setups) $(finished | cut -d' ' -f1)" = "['setup', 'setup'] False" ] && [ ! -e "$t/s1/setup.ok" ] && ok "a setup that fails twice ends the shard, with no method begun" || fail "two failed setups: $(cat "$SEEN")"
# limited.py: the limit of every Simulator step.
lim="$here/limited.py"; rm -f "$t/steps"
[ "$(python3 -I "$lim" 20 "$t/steps" quick -- bash -c 'echo out; exit 7'; echo "rc $?")" = "out
rc 7" ] && ok "a step within its limit keeps its output and its exit" || fail "limited: a quick step"
t0=$(date +%s); rc=0; python3 -I "$lim" 1 "$t/steps" hung -- bash -c "trap '' TERM; sleep 97 & echo \$! > '$t/child'; wait; sleep 98" 2> "$t/lim.err" || rc=$?
[ "$rc" = 124 ] && [ $(( $(date +%s) - t0 )) -lt 30 ] && ! kill -0 "$(cat "$t/child")" 2>/dev/null && grep -q "hung didn't end within 1 s" "$t/lim.err" && ok "a step over its limit is ended, with what it started" || fail "limited: a hung step (exit $rc)"
[ "$(python3 -I -c 'import json,sys; print([(d["step"], d["event"], d.get("rc")) for d in map(json.loads, open(sys.argv[1]))])' "$t/steps")" = "[('quick', 'start', None), ('quick', 'end', 7), ('hung', 'start', None), ('hung', 'end', 124)]" ] && ok "each step's start and end are kept" || fail "limited: $(cat "$t/steps")"
rm -rf "$t/ss"; mkdir -p "$t/ss/bin" "$t/ss/w"
cat > "$t/ss/bin/xcrun" <<'SH'
#!/bin/bash
case "$2" in
list) echo '{"runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","buildversion":"B","identifier":"R","supportedDeviceTypes":[{"name":"P"}]}],"devices":{"R":[{"udid":"11111111-1111-4111-8111-111111111111","name":"tapmatrix-x","state":"Booted"}]}}' ;;
create) echo 11111111-1111-4111-8111-111111111111 ;;
bootstatus) exec sleep 96 ;;
esac
SH
chmod +x "$t/ss/bin/xcrun"; mkdir -p "$t/ss/s"; cp "$here/limited.py" "$here/sim_only.py" "$t/ss/s/"; sed 's/limit=1200/limit=1/' "$here/sim_session.sh" > "$t/ss/s/sim_session.sh"
rc=0; env PATH="$t/ss/bin:$PATH" TAPMATRIX_WORK="$t/ss/w" TAPMATRIX_EVIDENCE="$t/ss/w" TAPMATRIX_RUN=x TAPMATRIX_DEVICE=P TAPMATRIX_APP=none bash "$t/ss/s/sim_session.sh" setup > "$t/ss/log" 2>&1 || rc=$?
[ "$rc" = 1 ] && grep -q "didn't boot (exit 124)" "$t/ss/log" && grep -q '"simctl bootstatus", "event": "end", "rc": 124' "$t/ss/w/steps.jsonl" && ! grep -q keychain "$t/ss/w/steps.jsonl" && ok "a Simulator that never finishes booting ends the setup, and steps.jsonl says where" || fail "the hung boot: exit $rc, $(cat "$t/ss/log")"
grep -vE '^ *#|command xcrun|perl -e|^xcrun\(\)|-- xcrun' "$here/sim_session.sh" | grep -c 'xcrun simctl' > /dev/null && [ "$(grep -c 'command xcrun simctl' "$here/sim_session.sh")" = 2 ] && ok "only the probes' stream and screenshots run without a limit" || fail "a simctl call without a limit"
rm -rf "$t/s1"
if DROP=mC chunks_; then fail "a shard stopped half way passed its job"; fi
[ "$(finished | cut -d' ' -f1)" = False ] && [ -s "$t/s1/methods.jsonl" ] && ok "a stopped shard fails its job, says it isn't finished, and keeps what it had done" || fail "the stopped shard: $(finished)"
# A machine that isn't calm after a restart (settle.sh): that method is not run, and the shard ends as a stop.
rm -rf "$t/s1"; : > "$SEEN"
if RESTLESS=mC chunks_; then fail "a shard went on, or passed, on a machine that isn't calm"; fi
[ "$(finished | cut -d' ' -f1)" = False ] && grep -q "mC: NOT RUN" "$t/chunk.txt" && ! grep -q mC "$t/s1/methods.jsonl" "$t/s1/results.jsonl" "$t/s1/timings.jsonl" && grep -q '"mC", "settled": false' "$t/s1/settle.jsonl" \
  && ok "a method whose machine isn't calm has no result, and its shard fails as not finished" || fail "the restless machine: $(cat "$t/chunk.txt")"
[ "$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import ci_assemble as a; p = a.read_part(sys.argv[2]); print(len([s for s in a.stopped_faults(sys.argv[2], p, p["methods"]) if "mC" in s]))' "$here" "$t/s1")" = 0 ] \
  && ok "... and the join takes that method for a stop: no failure of its own" || fail "the join takes a machine that isn't calm for a failure"
rm -rf "$t/s1"
ODD=mC chunks_ || fail "an xcodebuild exit of 75, with its result, was taken for a machine that isn't calm"
[ "$(finished | cut -d' ' -f1)" = True ] && grep '"mC"' "$t/s1/methods.jsonl" | grep -q '"rc": 75' && ok "a method that ran and ended with exit 75 keeps its result" || fail "exit 75"
# A command no case declares (stop_rule.py): the shard ends there with 86, and what it uploads says so.
rm -rf "$t/s1"; : > "$SEEN"; rc=0; WRONG=mC chunks_ || rc=$?
[ "$rc" != 0 ] && [ "$(tail -1 "$SEEN")" = "method mC $t/s1/settle.jsonl" ] && grep -q "STOPPED after mC" "$t/chunk.txt" && grep '"mC"' "$t/s1/methods.jsonl" | grep -q '"rc": 86' && ok "a shard taps nothing after an undeclared command" || fail "the wrong command: exit $rc, $(tail -3 "$SEEN")"
for at in 1 3; do   # after a chunk's last method, and after the very last one
  rm -rf "$t/s1"; : > "$SEEN"; rc=0; LATE=$at chunks_ || rc=$?
  [ "$rc" != 0 ] && [ "$(tail -1 "$SEEN")" = late ] && [ "$(grep -c '^late' "$SEEN")" = "$at" ] && [ "$(tail -1 "$t/s1/methods.jsonl" | grep -c '"rc": 86')" = 1 ] && [ -n "$(find "$t/s1" -name STOPPED)" ] \
    && ok "... nor after one that came late, after chunk $at: it's in the results before the upload" || fail "a late command, chunk $at: exit $rc, $(tail -2 "$t/s1/methods.jsonl")"
done
# The stub's log is uploaded with the chunk it belongs to, however that chunk ends, and the chunk's own exit stays (a stop's proof is in that log).
later="$(python3 -I scripts/tap-matrix/ci_part.py methods --plan "$t/plan.json" --part 1 | tr ' ' '\n' | awk 'NF { n++; if ((n - 1) % 3 > 0 && $1 !~ /^testSelf/ && $1 != "mB") { print $1; exit } }')"
[ -n "$later" ] || fail "no method outside the first chunk"
ends_() { local c; code=0; for c in 1 2 3; do last=$c; bash scripts/tap-matrix/ci_shard.sh chunk $c 3 "$t/plan.json" 1 "$t/dd" "$t/identity" "$t/s1" > "$t/chunk.txt" 2>&1 || { code=$?; return 0; }; done; }
for one in "0 NONE=x" "1 NOTHING=$later" "3 RESTLESS=$later" "86 WRONG=$later" "86 LATE=3" "143 DROP=$later"; do
  rm -rf "$t/s1"; : > "$SEEN"; want="${one%% *}"; export "${one#* }"; ends_; unset "$(cut -d= -f1 <<<"${one#* }")"
  [ "$code" = "$want" ] && [ "$last" -gt 1 ] && [ "$(wc -l < "$t/s1/evidence-1/stub-log.jsonl")" -gt 1 ] && cmp -s "$t/s1/evidence-1/stub-log.jsonl" "$t/s1/evidence-$last/stub-log.jsonl" \
    && ok "the stub's log goes up with chunk $last, which ended with $want (${one#* })" || fail "the stub's log after ${one#* }: exit $code, chunk $last, $(ls "$t/s1/evidence-$last")"
done
# A folder stands where the copy goes: removing the log isn't enough, chunk 3's own methods write it again.
rm -rf "$t/s1"; : > "$SEEN"; ends_; rm -rf "$t/s1/evidence-3"; mkdir -p "$t/s1/evidence-3/stub-log.jsonl"; code=0
bash scripts/tap-matrix/ci_shard.sh chunk 3 3 "$t/plan.json" 1 "$t/dd" "$t/identity" "$t/s1" > "$t/chunk.txt" 2>&1 || code=$?
grep -q "the stub's log wasn't copied for chunk 3" "$t/chunk.txt" && [ "$code" = 0 ] && ok "a log that can't be copied is said, and changes no exit" || fail "a stub log that can't be copied: exit $code, $(cat "$t/chunk.txt")"
rm -rf "$t/s1"; echo other > "$d/Hearth.app/Hearth"; : > "$SEEN"
if chunks_; then fail "a shard tested products that aren't the build's"; fi
[ ! -s "$SEEN" ] && grep -q "aren't the build job's" "$t/chunk.txt" && ok "other products than the build's are refused before any Simulator step" || fail "other products"
echo app > "$d/Hearth.app/Hearth"; touch stray
if chunks_; then fail "a shard ran in a changed checkout"; fi
rm stray; [ ! -s "$SEEN" ] && ok "a checkout that isn't exactly the commit is refused before any Simulator step" || fail "a changed checkout"
shards=2; plan_

# 3a. The join. Each of ci_assemble.py's rules, broken one at a time.
echo '{"anchors":1,"unmapped":0,"stagesCovered":1,"problems":[]}' > "$t/cov.json"
# fixture <variant>: the parts as the workflow downloads them; the variant (python on `up`, {upload name:
# {"part", "results", "methods"}}, and `jobs`) breaks one thing. again(name) copies an upload as the next attempt.
fixture() {
  rm -rf "$t/parts"; mkdir -p "$t/parts"
  python3 -I - "$t" "$S" "${1:-}" <<'PY'
import copy, json, os, sys
t, S, variant = sys.argv[1:4]
plan, build = json.load(open(f"{t}/plan.json")), json.load(open(f"{t}/build.json"))
case = {"mA": [{"group": "ga", "case": "ga#0", "row": "R-A", "target": "a"}, {"group": "ga", "row": "DISCOVERY", "target": "labels"}],
        "mB": [{"group": "gb", "case": "gb#0", "row": "R-B", "target": "b"}], "mC": [{"group": "gc", "case": "gc#0", "row": "R-C", "target": "c"}],
        "mL": [{"group": "gl", "case": "gl#0", "row": "R-L", "target": "l"}]}
def upload(name, ms, host):
    return {"part": {"part": name, "attempt": 1, "runId": "77", "sha": S, "methods": ms, "finished": True, "done": len(ms), "build": build,
                     "toolchain": f"Xcode 27.3 Build version 27C47, CoreSimulator {host}", "runtime": "iOS 27.0 (24A434)", "device": "iPhone 17 Pro",
                     "host": host, "overrides": "", "treeClean": True, "startedAt": "2026-12-22T00:00:00Z", "endedAt": "2026-12-22T00:20:00Z"},
            "results": [dict(r, method=m, n=i + 1, result="passed", outcome="noop", facts={"sent": [], "opens": [], "rechecks": []}) for m in ms for i, r in enumerate(case.get(m, []))],
            "methods": [{"method": m, "rc": 0, "watchdog": False, "stored": len(case.get(m, [])), "faults": 0} for m in ms]}
up = {f"shard-{s['index']}-a1-c6": upload(str(s["index"]), s["methods"], "github-actions") for s in plan["shards"]}
if plan["mac"]:
    for q in plan["mac"]["parts"]:
        name = f"mac-{q['index']}"; up[f"{name}-a1"] = upload(name, q["methods"], "mac")
        up[f"{name}-a1"]["part"].update(startedAt=f"2026-12-22T0{q['index']}:00:00Z", endedAt=f"2026-12-22T0{q['index']}:40:00Z")
ran = {s["index"]: [1] for s in plan["shards"]}   # GitHub's own word, whatever was uploaded: the attempts each shard had a machine in
ends = {}   # {(shard, attempt): its chunks' conclusions}, where they aren't what the upload says
history = []   # what else the Mac ran at the commit (None: not said)
def again(name):
    base, rest = name.split("-a1"); new = f"{base}-a2{rest}"
    if not base.startswith("mac-"):
        ran[int(base.split("-")[1])].append(2)
    up[new] = copy.deepcopy(up[name]); up[new]["part"]["attempt"] = 2
    return up[new]
def missed(name="mac-2-a1", sent=("light.turn_on",), opens=(), detail="TIMING: 'b' was ready 1.4 s after the tap before it, its limit is 1 s: not tapped"):
    """The part's one case missed its window: its result, its method's exit status, and when."""
    u = up[name]; r = next(r for r in u["results"] if r.get("case")); m = next(m for m in u["methods"] if m["method"] == r["method"])
    r.update(result="failed", detail=detail, facts={"sent": list(sent), "opens": list(opens), "tapped": False}); m["rc"] = 65
    return u
def repeat(n=1, base="mac-2", written=None, **note):
    """Attempt n+1 after the finished attempt n: whole, clean, with the reasons the code writes."""
    before = up[f"{base}-a{n}"]; u = up[f"{base}-a{n + 1}"] = copy.deepcopy(clean[base])
    u["part"].update(attempt=n + 1, startedAt=f"2026-12-22T0{n + 2}:41:00Z", endedAt=f"2026-12-22T0{n + 2}:55:00Z")
    for r in u["results"]: r["at"] = 1797900000 + n * 3600 + 3600 * 3
    why = sorted(f"{r.get('case')} {r['row']}: missed window ({r['detail'][:100]})" for r in before["results"] if r["result"] == "failed")
    u["repeat"] = dict({"repeats": n, "reasons": why, "writtenAt": written or f"2026-12-22T0{n + 2}:41:00Z"}, **note)
    return u
clean = {n[:-3]: copy.deepcopy(u) for n, u in up.items() if n.startswith("mac-")}
def stop(name, keep=0):
    u = up[name]; u["part"]["finished"] = False; u["methods"] = u["methods"][:keep]; u["part"]["done"] = keep
    u["results"] = [r for r in u["results"] if r["method"] in {m["method"] for m in u["methods"]}]
    return u
one, two = "shard-1-a1-c6", "shard-2-a1-c6"
hosted = {"runner_name": "GitHub Actions 7", "runner_group_name": "GitHub Actions"}
jobs = [{"name": "plan", "id": 1, "conclusion": "success"}, {"name": "build", "id": 2, "conclusion": "success"}] + \
       [{"name": f"shard {s['index']}/{plan['shardCount']}", "id": 10 + s["index"], "conclusion": "success"} for s in plan["shards"]] + \
       [{"name": "assemble", "id": 99, "conclusion": None}]
exec(variant)
# The jobs of every attempt, as GitHub lists them: a kept job has a new id and attempt, and its old start.
last = max(a for of in ran.values() for a in of)
def listed(job, attempt):
    job = dict(hosted, **job); k = int(job["name"].split()[1].split("/")[0]) if job["name"].startswith("shard ") else None
    of = max([a for a in ran.get(k, [1]) if a <= attempt], default=None)
    if of is None:   # it only waited: no machine, no steps
        return dict(job, run_attempt=attempt, runner_name="", runner_group_name="", started_at=f"2026-12-22T0{attempt}:00:00Z", steps=[], conclusion="cancelled")
    job.update(run_attempt=attempt, started_at=f"2026-12-22T0{of}:00:0{k or 0}Z", created_at=f"2026-12-22T0{attempt}:00:00Z")
    if k in ran:
        whole = (up.get(f"shard-{k}-a{of}-c6", {}).get("part") or {}).get("finished", f"shard-{k}-a{of}-c6" not in up)
        chunks = ends.get((k, of), {c: "success" if whole or c < 6 else "cancelled" for c in range(1, 7)})
        job["steps"] = [{"name": "Set up job", "conclusion": "success"}] + [{"name": f"Chunk {c}", "conclusion": e} for c, e in chunks.items()]
    return job
earlier = lambda job, a: dict(job, id=job["id"] + 1000 * a)
runs = {a: [listed(j if a == last else earlier(j, a), a) for j in jobs] for a in range(1, last + 1)}
open(f"{t}/at", "w").write(str(last))
# Each chunk's upload holds all of the attempt so far; what's in the earlier ones doesn't matter here.
for name in [n for n in up if n.endswith(("-c6", "-c5"))]:
    for c in range(1, int(name[-1])):
        up.setdefault(f"{name[:-1]}{c}", dict(part=None, results=[], methods=[]))
os.makedirs(f"{t}/parts", exist_ok=True)
if plan["mac"] and history is not None:
    json.dump(history, open(f"{t}/parts/mac-history.json", "w"))
for name, v in up.items():
    d = f"{t}/parts/{name}"; os.makedirs(d)
    if v.get("part") is not None:
        json.dump(v["part"], open(f"{d}/part.json", "w"))
    if v.get("repeat") is not None:
        json.dump(v["repeat"], open(f"{d}/repeat.json", "w"))
    for f in ("results", "methods"):   # None: the file isn't there; text: as it is
        if v[f] is not None:
            open(f"{d}/{f}.jsonl", "w").write(v[f] if isinstance(v[f], str) else "".join(json.dumps(x) + "\n" for x in v[f]))
    for m, text in v.get("runner", {}).items():
        os.makedirs(f"{d}/work", exist_ok=True); open(f"{d}/work/runner-{m}.jsonl", "w").write(text)
json.dump(runs, open(f"{t}/jobs.json", "w"))
PY
}
echo '[]' > "$t/other-runs.json"
toolchain="Xcode 27.0 Build version 27A266a, CoreSimulator 1"; mac_commit="$(printf 'c%.0s' $(seq 1 40))"
assemble() {   # prints the record's result (and writes $t/rec.json)
  rm -rf "$t/out" "$t/rec.json"
  python3 -I scripts/tap-matrix/ci_assemble.py --plan "$t/plan.json" --build "$t/build.json" --build-toolchain "$toolchain" --parts "$t/parts" \
    --jobs "$t/jobs.json" --run-id 77 --run-attempt "$(cat "$t/at")" --other-runs "$t/other-runs.json" --by-run "$by_run" ${by_run:+--by-attempt 1} --mac-commit "$mac_commit" --repository o/r --tree "$T" --out "$t/out" > "$t/assemble.txt"
  python3 -I scripts/tap-matrix/record.py --sha "$S" --results "$t/out/results.jsonl" --coverage "$t/cov.json" --out "$t/rec.json" \
    --build "$t/build.json" --mode "$t/out/mode.json" --methods "$t/out/methods.jsonl" --expected-methods "$t/out/expected-methods.txt" \
    --build-xcode "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["buildXcode"])' "$t/out/meta.json")" --ci "$t/out/ci.json" --runner "github-actions:.github/workflows/tap-matrix-sim.yml" > /dev/null
  python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' "$t/rec.json"
}
case_() {   # case_ <want> <label> <reason|-> <variant>
  fixture "$4"; got="$(assemble)"
  [ "$got" = "$1" ] || { cat "$t/assemble.txt"; fail "$2 (record $got, wanted $1)"; }
  [ "$3" = - ] || grep -q -- "$3" "$t/rec.json" || { cat "$t/assemble.txt"; fail "$2: $1, but not for '$3'"; }
  ok "$2"
}
rules() {   # the rules, for a run with or without a Mac part; $1: words for the labels
  case_ passed "$1: complete, it passes" - ""
  case_ failed "$1: a failed tap fails it" '"result": "failed"' 'up[one]["results"][0]["result"]="failed"' 
  # Rule 1 and 2.
  case_ failed "$1: a part of another commit" "sha is" 'up[two]["part"]["sha"]="0"*40'
  case_ failed "$1: a part on another build" "tested other products" 'up[one]["part"]["build"]=dict(build, app="b"*64)'
  case_ failed "$1: a part from another run" "runId is" 'up[two]["part"]["runId"]="78"'
  # Rule 3.
  case_ failed "$1: a failed shard job" "its job concluded 'failure'" 'jobs[2]["conclusion"]="failure"'
  case_ failed "$1: a cancelled shard job" "its job concluded 'cancelled'" 'jobs[3]["conclusion"]="cancelled"'
  case_ failed "$1: a shard job missing from the run" "0 jobs in this run attempt" 'del jobs[3]'
  case_ failed "$1: a shard job the plan didn't make" "shard jobs the plan didn't make" 'jobs.append({"name":"shard 3/2","id":13,"conclusion":"success"})'
  case_ failed "$1: a failed build job" "the build job didn't pass" 'jobs[1]["conclusion"]="failure"'
  # Rule 4.
  case_ failed "$1: a part that ran other methods" "methods is" 'up[one]["part"]["methods"]=up[one]["part"]["methods"][:-1]'
  case_ failed "$1: a part whose tree changed" "treeClean is" 'up[one]["part"]["treeClean"]=False'
  grep -q '"clean": false' "$t/out/mode.json" || fail "a changed tree left the mode clean"
  case_ failed "$1: a part with an override" "overrides is" 'up[one]["part"]["overrides"]="STUB_DELAY"'
  grep -q '"clean": false' "$t/out/mode.json" || fail "an override left the mode clean"
  # Rule 5.
  case_ failed "$1: parts on different iOS builds" "different Xcodes, iOS builds or devices" 'up[two]["part"]["runtime"]="iOS 27.2 (24B8117)"'
  case_ failed "$1: parts on different Xcodes" "different Xcodes, iOS builds or devices" 'up[two]["part"]["toolchain"]="Xcode 27.0 Build version 27A266a, CoreSimulator 1"'
  # Rule 6.
  case_ failed "$1: a part with nothing uploaded" "no finished attempt (nothing was uploaded)" 'del up[two]'
  case_ failed "$1: a part that was stopped" "no finished attempt (it was dropped" 'stop(two, 1)'
  case_ passed "$1: a shard dropped half way and then finished counts" - 'again(two); stop(two, 1)'
  case_ passed "$1: a shard dropped before it said anything and then finished counts" - 'again(two); up[two]=dict(part=None, results=None, methods=None)'
  case_ failed "$1: a finished shard run again" "a finished part is never run again" 'again(two)'
  case_ failed "$1: a finished shard run again, then stopped" "it was run again after that" 'again(two); stop("shard-2-a2-c6")'
  case_ failed "$1: an upload that is no part's" "no part's" 'up["shard-2"]=up[two]'
  case_ failed "$1: a part the plan didn't make" "a part the plan didn't make" 'up["shard-3-a1-c6"]=dict(part=None, results=[], methods=[])'
  # Rule 7.
  case_ failed "$1: a failed tap in a dropped attempt stays, though the next attempt found nothing" "stays: R-" \
    'k=next(n for n in (one, two) if any(r["row"].startswith("R-") for r in up[n]["results"])); again(k); r=next(r for r in up[k]["results"] if r["row"].startswith("R-")); r["result"]="failed"; up[k]["part"]["finished"]=False'
  # The other signs of a failure, in methods.jsonl alone or in what a cut method had written; and what is only a stop.
  local cut='k=max(up, key=lambda n: len(up[n]["methods"])); after=again(k); u=stop(k, 2); last=u["methods"][-1]; '
  case_ failed "$1: a self-test that failed in a dropped attempt stays" "ended with exit 65" "$cut"'last["rc"]=65'
  case_ failed "$1: ... also when it isn't the last" "ended with exit 143" "$cut"'u["methods"][0]["rc"]=143'
  case_ failed "$1: a watchdog stop in a dropped attempt stays" "stopped by the watchdog" "$cut"'last.update(rc=143, watchdog=True)'
  case_ failed "$1: a method with faults in a dropped attempt stays" "faults in its results" "$cut"'last["faults"]=1'
  case_ failed "$1: a dropped attempt whose methods.jsonl doesn't parse" "methods.jsonl can't be read" "$cut"'u["methods"]=json.dumps(u["methods"][0])+"\n{\"method\": \"te"'
  case_ failed "$1: a dropped attempt without its methods.jsonl" "methods.jsonl is missing" "$cut"'u["methods"]=None'
  case_ failed "$1: a dropped attempt whose methods.jsonl lost a line" "holds 1 of the 2 methods" "$cut"'u["methods"].pop()'
  case_ failed "$1: a dropped attempt without its results.jsonl" "results.jsonl is missing" "$cut"'u["results"]=None'
  case_ failed "$1: a dropped attempt without its part.json" "part.json is missing" "$cut"'u["part"]=None'
  case_ failed "$1: a failed tap in the method that was cut short stays" "after a failure, which stays: R-X" \
    "$cut"'u["runner"]={after["methods"][2]["method"]: json.dumps({"row": "R-X", "group": "g", "result": "failed"})+"\n{\"ro"}'
  case_ passed "$1: the method that was running ended by the stop's own signal: only a stop" - \
    "$cut"'last.update(rc=143, faults=1); u["runner"]={last["method"]: json.dumps({"row": "R-X", "group": "g", "result": "passed"})+"\n{\"ro"}'
  # What GitHub says ran, against what was uploaded (review of 7f09cd46).
  case_ failed "$1: an attempt that ended and uploaded nothing isn't lost" "attempt 1's chunk 1 ended (success) and its upload is missing" 'again(two); del up[two]'
  grep -q '"uploaded": false' "$t/rec.json" && [ "$(python3 -I -c 'import json,sys; print([len(s["attempts"]) for s in json.load(open(sys.argv[1]))["ci"]["shards"]])' "$t/rec.json")" = "[1, 2]" ] \
    && ok "$1: ... and both attempts are in the record" || fail "the record hides an attempt: $(grep -n attempt "$t/rec.json")"
  case_ failed "$1: an attempt whose last upload failed isn't lost" "chunk 6 ended (failure) and its upload is missing" \
    'k=max((one, two), key=lambda n: len(up[n]["methods"])); again(k); stop(k, 1); i=int(k.split("-")[1]); ends[(i, 1)]={c: "success" if c < 6 else "failure" for c in range(1, 7)}; up[k.replace("c6","c5")]=up.pop(k)'
  case_ passed "$1: cancelled inside chunk 1 with nothing uploaded, then finished: only a stop" - 'again(two); del up[two]; ends[(2, 1)]={1: "cancelled"}'
  [ "$(python3 -I -c 'import json,sys; print([(a["attempt"], a["uploaded"], a["finished"]) for a in json.load(open(sys.argv[1]))["ci"]["shards"][1]["attempts"]])' "$t/rec.json")" = "[(1, False, False), (2, True, True)]" ] \
    && ok "$1: ... and it is in the record" || fail "the stopped attempt isn't listed"
  case_ passed "$1: ... also when its chunk never ended (the machine was gone)" - 'again(two); del up[two]; ends[(2, 1)]={1: None}'
  case_ failed "$1: a finished shard run again that uploaded nothing" "it was run again after that" 'ran[2].append(2); ends[(2, 2)]={1: "cancelled"}'
  case_ failed "$1: an upload of an attempt GitHub says didn't run" "which GitHub says didn't run" 'again(two); ran[2]=[2]'
  case_ failed "$1: a shard that passed with no chunk" "GitHub lists no chunk of it" 'ends[(2, 1)]={}'
  case_ failed "$1: a shard on a machine that isn't GitHub's" "of group 'Default', not on a machine of GitHub's" 'jobs[3].update(runner_name="mac", runner_group_name="Default", labels=["self-hosted"])'
  case_ failed "$1: a build on a machine that isn't GitHub's" "the build job ran on 'mac'" 'jobs[1].update(runner_name="mac", runner_group_name="Default")'
  # Rule 8.
  case_ failed "$1: a method reported by a part it wasn't given" "which the plan didn't give it" \
    'm=up[two]["methods"][-1]; up[one]["methods"].append(m); up[two]["methods"].remove(m)'
  case_ failed "$1: a method with two exit statuses" "more than one exit status" 'up[one]["methods"].append(up[one]["methods"][-1])'
  case_ failed "$1: a method with no exit status" "no exit status: it crashed" 'up[two]["methods"]=up[two]["methods"][1:]'
  case_ failed "$1: a self-test that failed" "xcodebuild exit 65" \
    'for v in up.values(): v["methods"]=[dict(x, rc=65) if x["method"]=="testSelfLockJudge" else x for x in v["methods"]]'
  # record.py's own, over the union.
  case_ failed "$1: a case answered in two parts" "2 results for this case" 'a,b=sorted((one,two), key=lambda n: -len(up[n]["results"])); up[b]["results"].append(up[a]["results"][0])'
  case_ failed "$1: a card that was never read" "discovery never read this card" \
    'for v in up.values(): v["results"]=[x for x in v["results"] if x["row"]!="DISCOVERY"]'
}
rules "GitHub alone"
fixture ""; assemble >/dev/null
python3 -I - "$t/rec.json" <<'PY' && ok "the record names the run, attempt, shard count and each shard's job and attempts" || fail "the record's ci block"
import json, sys
c = json.load(open(sys.argv[1]))["ci"]
sys.exit(0 if (c["runId"], c["runAttempt"], c["shardsRunId"], c["shardsRunAttempt"], c["shardCount"], c["mac"]) == ("77", "1", "77", "1", 2, None) and
         [(s["index"], s["jobId"], s["conclusion"], len(s["attempts"])) for s in c["shards"]] == [(1, 11, "success", 1), (2, 12, "success", 1)] else 1)
PY
part_of_mac=1; plan_; by_run=78
rules "GitHub and the Mac"
[ "$(python3 -I -c 'import json,sys; print([p["methods"] for p in json.load(open(sys.argv[1]))["mac"]["parts"]] == [sys.argv[2].split(), ["mL"]])' "$t/plan.json" "$SELF")" = True ] || fail "the fixture's Mac doesn't have two parts"
case_ failed "one of the Mac's parts missing" "the Mac's part 2/2: no finished attempt" 'del up["mac-2-a1"]'
case_ failed "one of the Mac's parts finished twice" "attempt 2 repeats attempt 1, which had finished: nothing in it failed" 'again("mac-2-a1")'
case_ passed "one of the Mac's parts stopped and then finished counts" - 'again("mac-1-a1"); stop("mac-1-a1", 2)'
# A finished part of the Mac's, repeated by the closed list (repeats.py), and each way to break that.
case_ passed "a missed window in a finished part, repeated clean with its reason" "gl#0 R-L: missed window" 'missed(); repeat()'
case_ passed "... and repeated twice" '"repeats": 2' 'missed(); repeat(); missed("mac-2-a2"); repeat(2)'
case_ passed "... with a stopped attempt between" - 'missed(); repeat(); up["mac-2-a3"]=copy.deepcopy(up["mac-2-a2"]); up["mac-2-a3"]["part"]["attempt"]=3; stop("mac-2-a2")'
case_ passed "a stage the stub refused, repeated clean" - 'missed(detail="stage not seeded"); r=up["mac-2-a1"]["results"][0]; del r["facts"]; repeat(); up["mac-2-a2"]["repeat"]["reasons"]=["gl#0 R-L: stage not set (stage not seeded)"]'
case_ failed "one repeat too many" "at most 2 repeats" 'missed(); repeat(); missed("mac-2-a2"); repeat(2); missed("mac-2-a3"); repeat(3)'
case_ failed "a repeat that missed its window too, and no further one" '"result": "failed"' 'missed(); repeat(); missed("mac-2-a2")'
case_ failed "a repeat without a reason" "without a written reason" 'missed(); del repeat()["repeat"]'
case_ failed "a repeat whose reason isn't what the part found" "isn't what attempt 1 found" 'missed(); repeat(reasons=["the Mac was busy"])'
case_ failed "a repeat of a part in which nothing failed" "nothing in it failed" 'repeat()'
case_ failed "a reason written after the repeat's first result" "wasn't written between" 'missed(); repeat(written="2026-12-23T00:00:00Z")'
case_ failed "a reason written before the part had ended" "wasn't written between" 'missed(); repeat(written="2026-12-22T02:00:00Z")'
case_ failed "a reason with no finished attempt before it" "no finished attempt is before it" 'missed(); repeat(); stop("mac-2-a1")'
for why in "target not found on the card; it draws []" "HARNESS FAULT: the stage's base isn't on screen after a re-seed" "OVERLAY: an alert; no tap judged under it" \
  "AMBIGUOUS: 2 buttons" "LATE: sent or opened after the verdict's read" "CRASH: Hearth came forward, then left" "SETUP: before the judged tap: sent [lock.unlock]" "something new" \
  "front=springboard TIMING: said later" "the widget isn't on the Home Screen (texts drawn: [\"Hearth\", \"Home\"])" \
  "the widget isn't on the Home Screen (texts drawn: [\"Home\"])" "the card isn't on the Home Screen" "TIMING: late" \
  "TIMING: no tile /x/ waited for its taps within 12 s: not tapped" "TIMING: 'b' is at 2 places on the card: not tapped" \
  "TIMING: 'q' was ready 1.4 s after the tap before it, its limit is 1 s: not tapped"; do
  case_ failed "not on the list, so never repeated: ${why:0:46}" "which had finished: R-L in gl is a failure" "missed(detail=$(python3 -I -c 'import sys; print(repr(sys.argv[1]))' "$why")); repeat()"
done
case_ failed "a missed window beside a wrong command" "is a failure (TIMING" 'missed(sent=["light.turn_on", "lock.unlock"]); repeat()'
case_ failed "... or the right command once too often" "is a failure (TIMING" 'missed(sent=["light.turn_on", "light.turn_on"]); repeat()'
case_ failed "... or nothing sent: the tap before it never acted, or the log wasn't read" "is a failure (TIMING" 'missed(sent=[]); repeat()'
case_ failed "... or only the app's look at the plug" "is a failure (TIMING" 'missed(sent=["checkPlugs"]); repeat()'
case_ passed "... the look at the plug beside the right command is allowed once" - 'missed(sent=["light.turn_on", "checkPlugs"]); repeat()'
case_ failed "... but not twice" "is a failure (TIMING" 'missed(sent=["light.turn_on", "checkPlugs", "checkPlugs"]); repeat()'
# A run that stopped itself (stop_rule.py) never ends in a passed record, though every row passed and xcodebuild exited 0: the real lines of
# sim_session.sh store the stop in the upload, and the join reads it there.
python3 -I - "$here/sim_session.sh" "$t/stop_check.sh" <<'PY'
import sys
s = open(sys.argv[1]).read(); s = s[s.index("\nstop_check() {"):]; s = s[:s.index("\n}\n") + 3]
open(sys.argv[2], "w").write('log() { :; }\n' + s + 'stop_check "$@"\n')
PY
stops_() {   # stops_ <upload> <method> [--late]: the stop rule on that upload, whose home got a lock.unlock nobody declares
  local up="$t/parts/$1" w="$t/stopw"; shift; rm -rf "$w"; mkdir -p "$w"; mv "$up/methods.jsonl" "$w/"; rc=0
  printf '{"kind": "request", "method": "POST", "path": "/api/services/lock/unlock", "body": {}}\n' > "$w/log"; echo "$w/log" > "$w/stub.log-path"; echo 0 > "$w/stop.mark"
  env here="$here" cases_path="$r/docs/tap-matrix/cases.json" work="$w" evidence="$w" TAPMATRIX_RESULTS_FILE="$up/results.jsonl" bash "${HOOK:-$t/stop_check.sh}" "$@" || rc=$?
  cp "$w/methods.jsonl" "$up/"; [ "$rc" = 86 ] || fail "the stop rule didn't stop ($rc)"
}
judged_() { got="$(assemble)"; [ "$got" = "$1" ] && { [ "$3" = - ] || grep -q -- "$3" "$t/rec.json"; } && ok "$2" || { cat "$t/assemble.txt"; fail "$2 (record $got, wanted $1 for '$3')"; }; }
last_() { python3 -I -c 'import json,sys; print(json.loads(open(sys.argv[1]).read().splitlines()[-1])["method"])' "$t/parts/$1/methods.jsonl"; }
cut='again(one); u=stop(one, len(up[one]["methods"]) - 1)'; whole='pass'
fixture "$cut"; stops_ shard-1-a1-c6 "$(last_ shard-1-a1-c6)"; judged_ failed "GitHub: attempt 1 stopped itself and attempt 2 is clean: failed, for attempt 1" "attempt 1 was stopped after a failure"
fixture "$whole"; stops_ mac-2-a1 mL; judged_ failed "the Mac: stopped after the part's last method, every row passed: failed" "xcodebuild exit 86"
grep -q '"rc": 86' "$t/parts/mac-2-a1/methods.jsonl" && [ "$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import ci_assemble as a, repeats as r; d = sys.argv[2]; print(r.reasons(d, a.read_part(d))[0])' "$here" "$t/parts/mac-2-a1")" = "[]" ] && ok "... and it can't be repeated" || fail "a stopped part could be repeated"
fixture 'missed()'; stops_ mac-2-a1 mL; [ "$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import ci_assemble as a, repeats as r; d = sys.argv[2]; print(r.reasons(d, a.read_part(d))[0])' "$here" "$t/parts/mac-2-a1")" = "[]" ] && ok "... not even beside a missed window, which alone could" || fail "a missed window let a stopped part be repeated"
fixture "$whole"; stops_ shard-2-a1-c6 "$(last_ shard-2-a1-c6)" --late; judged_ failed "a command that came after the very last method: failed" "xcodebuild exit 86"
# The mutant: the stored exit stays 0 and no row says why. Then both records pass, so only what is stored keeps them red.
sed -e "s/'s.\"rc\": -?.*eof'/'1'/" -e 's/>> "$line"/> \/dev\/null/' -e 's/^  tail -1 .*$//' "$t/stop_check.sh" > "$t/stop_mutant.sh"; ! cmp -s "$t/stop_check.sh" "$t/stop_mutant.sh" || fail "the mutant is the real one"
fixture "$cut"; HOOK="$t/stop_mutant.sh" stops_ shard-1-a1-c6 "$(last_ shard-1-a1-c6)"; [ "$(assemble)" = passed ] && ok "caught: the stop isn't stored (GitHub's record would pass)" || fail "the mutant on GitHub isn't what keeps the record red"
fixture "$whole"; HOOK="$t/stop_mutant.sh" stops_ mac-2-a1 mL; [ "$(assemble)" = passed ] && ok "caught: the stop isn't stored (the Mac's record would pass)" || fail "the mutant on the Mac isn't what keeps the record red"
# The four kinds of case, straight from the rule: what each has to have sent by the time its window was missed.
python3 -I - "$here" "$r/docs/tap-matrix/cases.json" <<'PY' && ok "a missed window: exactly the commands of the taps before it, neither more nor less" || fail "what is due by a missed window"
import json, sys
sys.path.insert(0, sys.argv[1]); import repeats
cases = {c["id"]: c for g in json.load(open(sys.argv[2]))["groups"] for c in g["cases"]}
twice = lambda key: {"tapTwice": key, "apart": 0.4}
cases.update({"gl#1": {"target": {"steps": [twice("c")]}, "expect": {"service": "lock.lock", "count": 1}},
              "gl#2": {"target": {"steps": [twice("d"), {"mark": True, "sent": []}, {"tap": "e"}]}, "expect": {"service": "lock.lock"}},
              "gl#3": {"target": {"steps": [{"tap": "a"}, {"tap": "b", "within": 1}]}, "expect": {"service": "lock.lock", "count": 2}}})
late, apart = "TIMING: 'b' was ready 1.4 s after the tap before it, its limit is 1 s: not tapped", "TIMING: the two taps were 1.92 s apart, not 0.2 to 0.9 s"
def may(case, detail, *sent): return repeats.listed({"case": case, "detail": detail, "facts": {"sent": list(sent), "opens": []}}, cases) == "missed window"
assert may("gl#0", late, "light.turn_on") and not may("gl#0", late, "light.turn_on", "lock.lock"), "a mark names the first tap's"
assert may("gl#1", apart, "lock.lock") and not may("gl#1", apart) and not may("gl#1", apart, "lock.lock", "lock.lock"), "a double tap"
assert not may("gl#2", apart) and not may("gl#2", apart, "lock.lock"), "a double tap that sends nothing leaves no proof that the log was read"
assert may("gl#3", late, "lock.lock", "lock.lock") and not may("gl#3", late, "lock.lock"), "one of two missing"
assert not may("gl#0", apart, "light.turn_on") and not may("gl#1", late, "lock.lock"), "a text the case can't give"
PY
case_ failed "... or something opened" "is a failure (TIMING" 'missed(opens=["hearth://home"]); repeat()'
case_ failed "... or a silent connection beside a wrong command" "is a failure (TIMING" 'missed(sent=["lock.unlock"])["results"][0]["facts"]["fault"]="LOG FAULT: a connection brought no request"; repeat()'
case_ failed "... or a case nobody knows" "is a failure (TIMING" 'missed()["results"][0]["case"]="gl#9"; repeat()'
case_ failed "one missed window and one real failure in the same part" "which had finished: R-L in gl is a failure (front=" \
  'u=missed(); u["results"].append(dict(u["results"][0], case=None, n=2, detail="front=hearth screen=home sent=[]")); repeat()'
case_ failed "a missed window and a watchdog stop" "stopped by the watchdog" 'missed()["methods"][0]["watchdog"]=True; repeat()'
case_ failed "a missed window and a method that ended by a signal" "ended with exit 143" 'u=missed(); u["methods"][0]["rc"]=143; u["methods"].append(dict(u["methods"][0], rc=0)); repeat()'
case_ failed "a missed window and results that were lost" "faults in its results" 'u=missed(); u["methods"][0].update(rc=0, faults=1); repeat()'
case_ failed "a failed self-test is never repeated away" "attempt 1, which had finished: testSelf" 'up["mac-1-a1"]["methods"][0]["rc"]=65; repeat(base="mac-1", reasons=[])'
case_ failed "a hosted shard is never repeated, whatever it missed" "a finished part is never run again" \
  'missed(one); again(one); up[one.replace("-a1","-a2")]["repeat"]={"repeats": 1, "reasons": ["x"], "writtenAt": "2026-12-22T03:00:00Z"}'
case_ passed "one of the Mac's parts stopped and then finished counts, after all that" - 'again("mac-1-a1"); stop("mac-1-a1", 2)'
grep -q '"methodsDone": 2' "$t/rec.json" && ok "GitHub and the Mac: ... and its stopped attempt is listed" || fail "the stopped attempt isn't listed"
case_ failed "a stopped part of the Mac's and nothing after it" "the Mac's part 1/2: no finished attempt" 'stop("mac-1-a1", 2)'
case_ failed "a failed tap in a stopped part of the Mac's, repeated clean" "the Mac's part 2/2: attempt 1 was stopped after a failure" \
  'again("mac-2-a1"); up["mac-2-a1"]["part"]["finished"]=False; up["mac-2-a1"]["results"][0].update(result="failed", detail="sent [b]")'
case_ failed "one of the Mac's parts with an attempt left out" "attempts \[2\] were handed over: one is missing" 'again("mac-2-a1"); del up["mac-2-a1"]'
case_ failed "a part of the Mac's that the plan doesn't have" "mac-3: a part the plan didn't make" 'up["mac-3-a1"]=copy.deepcopy(up["mac-2-a1"])'
case_ failed "one of the Mac's parts in place of another" "part is 'mac-1', not the plan's 'mac-2'" 'up["mac-2-a1"]["part"]["part"]="mac-1"'
case_ failed "one of the Mac's parts for another run" "runId is '78'" 'up["mac-2-a1"]["part"]["runId"]="78"'
case_ failed "a later part of the Mac's begun before the self-tests had ended" "part 2/2: attempt 1 began before the first part" 'up["mac-2-a1"]["part"]["startedAt"]="2026-12-22T01:39:59Z"'
case_ failed "... also when only a stopped attempt of it did" "part 2/2: attempt 1 began before the first part" 'again("mac-2-a1"); stop("mac-2-a1", 0); up["mac-2-a1"]["part"]["startedAt"]="2026-12-22T01:00:00Z"'
cp "$t/plan.json" "$t/plan.good"
edit_plan() { python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); q=p["mac"]["parts"]; exec(sys.argv[2]); json.dump(p,open(sys.argv[1],"w"))' "$t/plan.json" "$1"; }
edit_plan 'q[0]["methods"].append("mL")'; case_ failed "a method in two of the Mac's parts" "don't hold every method exactly once" ""; cp "$t/plan.good" "$t/plan.json"
edit_plan 'q[1]["methods"]=[]'; case_ failed "a method in none of the Mac's parts" "don't hold every method exactly once" ""; cp "$t/plan.good" "$t/plan.json"
edit_plan 'p["mac"]["repeats"]=3'; case_ failed "a plan that allows more repeats" "the plan allows 3 repeats of a part, not 2" ""; cp "$t/plan.good" "$t/plan.json"
edit_plan 'q[1]["index"]=3'; case_ failed "the Mac's parts numbered with a gap" "aren't numbered from 1 without a gap" ""; cp "$t/plan.good" "$t/plan.json"
case_ failed "the Mac's part that doesn't say what else the Mac ran" "doesn't say what else the Mac ran" 'history=None'
case_ passed "the Mac's other runs are named in the record" '"runId": "mac-local-1"' 'history=[{"runId": "mac-local-1", "attempt": 1, "result": "failed", "failures": ["R-A in ga"], "methods": 3}]'
case_ failed "the Mac's part on another iOS build" "different Xcodes, iOS builds or devices" 'up["mac-2-a1"]["part"]["runtime"]="iOS 27.1 (24A94425)"'
case_ failed "the Mac's part on a build of its own" "tested other products" 'up["mac-2-a1"]["part"]["build"]=dict(build, widgets="d"*64)'
case_ failed "the Mac's part at another commit" "sha is" 'up["mac-2-a1"]["part"]["sha"]="0"*40'
release="$toolchain"
toolchain="Xcode 27.3 Build version 27C47, CoreSimulator 1"; case_ failed "products built by another Xcode than the release's" "the release is built with 27A266a" ""
toolchain="none"; case_ failed "products built by an unknown Xcode" "the release is built with 27A266a" ""
toolchain="$release"; mac_commit=""; case_ failed "a Mac part from no commit" "names no commit" ""
mac_commit="$(printf 'c%.0s' $(seq 1 40))"; part_of_mac=""; plan_; by_run=""
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 2 --only mA --out "$t/plan.json" >/dev/null 2>&1
fixture ""; [ "$(assemble)" = failed ] && grep -q '"clean": false' "$t/out/mode.json" && ok "a debug run (--only) is never clean" || fail "a --only run's mode is clean"
plan_

# The Mac's part, handed over: every attempt, those three files, and nothing that names a path of the Mac.
root="$t/evidence/${S:0:10}/part-77/mac-1"; mkdir -p "$root/../mac-2/attempt-1"; echo '{"n": 1}' > "$root/../mac-2/attempt-1/part.json"; mkdir -p "$root/attempt-1/logs" "$root/attempt-2"; echo log > "$root/attempt-1/logs/x.log"
for n in 1 2; do for f in part.json results.jsonl methods.jsonl; do echo "{\"n\": $n}" > "$root/attempt-$n/$f"; done; done; rm "$root/attempt-1/methods.jsonl"
echo '{"repeats": 1}' > "$root/attempt-2/repeat.json"
before="$(git status --porcelain)"
c="$(TAPMATRIX_PARTS_ROOT="$t/evidence" bash scripts/tap-matrix/publish_part.sh 77 --dry-run | tail -1)"
[ "$(git ls-tree -r --name-only "$c" | tr '\n' ' ')" = "mac-1-a1/part.json mac-1-a1/results.jsonl mac-1-a2/methods.jsonl mac-1-a2/part.json mac-1-a2/repeat.json mac-1-a2/results.jsonl mac-2-a1/part.json mac-history.json " ] \
  && [ -z "$(git log -1 --format=%P "$c")" ] && [ "$(git status --porcelain)" = "$before" ] && ok "the Mac's part goes out with every attempt of every part, its files, a repeat's reasons, what else the Mac ran, and no history" || fail "the published part: $(git ls-tree -r --name-only "$c")"
# What else the Mac ran at the commit, by result (ci_runs.py history).
runs="$t/evidence/${S:0:10}"
local_() {   # local_ <id> <finished> <void> <methods.jsonl> <results.jsonl>
  mkdir -p "$runs/local-$1"; printf '%s' "$4" > "$runs/local-$1/methods.jsonl"; printf '%s' "$5" > "$runs/local-$1/results.jsonl"
  printf '{"methods": ["mA"], "finished": %s, "void": %s, "done": %s, "startedAt": "t"}' "$2" "$3" "$(printf '%s' "$4" | grep -c method)" > "$runs/local-$1/part.json"
}
good='{"method": "mA", "rc": 0, "watchdog": false, "faults": 0}'; bad='{"method": "mA", "rc": 65, "watchdog": false, "faults": 0}'
tap() { printf '{"method": "mA", "group": "ga", "row": "R-A", "result": "%s", "detail": "%s"}' "$1" "$2"; }
local_ 1 true false "$good" "$(tap passed x)"; local_ 2 true false "$bad" "$(tap failed "sent [] at /Users/x")"; local_ 3 false false "" ""
local_ 4 true false "$bad" "$(tap failed "LOG FAULT: not judged: 1 connection(s) to the stub brought no request")"; local_ 5 false true "$good" ""
local_ 6 true false "$bad" "$(tap failed "sent [b]; not judged: x")"; local_ 7 true false "$bad" ""
# Void: Xcode was swapped under it, so its results were set aside. What it had found before that still counts.
void_() { local_ "$1" false true "$2" ""; printf '%s' "$3" > "$runs/local-$1/results.void.jsonl"; }
void_ 8 "$bad" "$(tap failed "it unlocked the door")"; void_ 9 "$good" "$(tap passed x)"; void_ 91 "$bad" ""
void_ 92 "$bad" "$(tap failed "LOG FAULT: not judged: 1 connection")"
# A void run's results left beside a run that isn't void: they explain nothing it found, and they don't go unseen.
left_() { void_ "$1" "$2" "$3"; sed -i.bak 's/"void": true/"void": false/' "$runs/local-$1/part.json"; }
left_ 93 "$bad" "$(tap failed "LOG FAULT: not judged: 1 connection")"; left_ 94 "$good" "$(tap failed "it unlocked the door")"
mkdir -p "$runs/part-70/mac-3/attempt-1"; cp "$runs"/local-2/* "$runs/part-70/mac-3/attempt-1/"
python3 -I "$here/ci_runs.py" history --root "$runs" --run 77 --out "$t/history.json" > "$t/history.txt"
[ "$(cat "$t/history.txt")" = "mac-local-1 attempt 1: no failure
mac-local-2 attempt 1: failed (R-A in ga; mA ended with exit 65)
mac-local-3 attempt 1: nothing was tapped
mac-local-4 attempt 1: not judged; not judged: R-A in ga
mac-local-5 attempt 1: not judged
mac-local-6 attempt 1: failed (R-A in ga; mA ended with exit 65)
mac-local-7 attempt 1: failed (mA ended with exit 65)
mac-local-8 attempt 1: failed (R-A in ga; mA ended with exit 65)
mac-local-9 attempt 1: not judged
mac-local-91 attempt 1: failed (mA ended with exit 65)
mac-local-92 attempt 1: not judged; not judged: R-A in ga
mac-local-93 attempt 1: failed (a void run's results are beside this one's, which isn't void; mA ended with exit 65)
mac-local-94 attempt 1: failed (a void run's results are beside this one's, which isn't void)
mac-part-70-mac-3-attempt-1 attempt 1: failed (R-A in ga; mA ended with exit 65)" ] && ! grep -q /Users/ "$t/history.json" \
  && ok "the Mac's other runs of the commit are listed by result and by name, its other parts too, this part not" || fail "the Mac's history: $(cat "$t/history.txt")"
rm -rf "$runs"/local-* "$runs/part-70"

# The joining run takes that part only from the branch made for its run, in this repository.
git init -q --bare "$t/origin.git"; git remote add origin "$t/origin.git"
git push -q origin "$c:refs/heads/tap-matrix-part/77" "$c:refs/heads/tap-matrix-part/770"
other="$(git commit-tree "$c^{tree}" -m other)"; git push -q origin "$other:refs/heads/somebody"
mac_() { rm -rf "$t/mac"; mkdir "$t/mac"; bash "$here/fetch_mac_part.sh" "$@" "$t/mac" > "$t/mac.txt" 2>&1; }
mac_ 77 "$c" && [ -f "$t/mac/mac-1-a2/part.json" ] && [ -f "$t/mac/mac-history.json" ] && cmp -s "$t/mac/mac-1-a2/repeat.json" "$root/attempt-2/repeat.json" && ok "the Mac's part is taken from the branch made for its run, a repeat's reasons too" || fail "the Mac's part: $(cat "$t/mac.txt")"
for bad_ in "77 $other" "78 $c" "77 "; do
  if mac_ ${bad_% *} "${bad_#* }"; then fail "a Mac part that isn't its branch's was taken ($bad_)"; fi
  grep -q "isn't the head of refs/heads/tap-matrix-part/" "$t/mac.txt" && [ -z "$(ls "$t/mac")" ] || fail "the part's branch: $(cat "$t/mac.txt")"
done; ok "any other commit is refused, one that is in the repository or on another run's branch too"
more="$(GIT_INDEX_FILE="$t/ix" bash -c 'git read-tree "$1"; git update-index --add --cacheinfo "100644,$(echo x | git hash-object -w --stdin),run.sh"; git commit-tree "$(git write-tree)" -m more' _ "$c")"
git push -qf origin "$more:refs/heads/tap-matrix-part/77"
if mac_ 77 "$more"; then fail "a part with another file was taken"; fi
grep -q "holds more than a part" "$t/mac.txt" && ok "a part that holds anything else is refused" || fail "$(cat "$t/mac.txt")"
git remote remove origin

echo '{"detail": "/Users/someone/x"}' > "$root/attempt-2/results.jsonl"
if TAPMATRIX_PARTS_ROOT="$t/evidence" bash scripts/tap-matrix/publish_part.sh 77 --dry-run > "$t/pub.txt" 2>&1; then fail "a part with a path of this Mac was published"; fi
grep -q "names a path of this Mac" "$t/pub.txt" && ok "a part that names a path of this Mac isn't published" || fail "the path: $(cat "$t/pub.txt")"

# When the Mac may run a part (run.sh asks before its Simulator).
part_of_mac=1; plan_; rm -rf "$t/ready"; self_ok="$(for m in $SELF; do printf '{"method": "%s", "rc": 0, "watchdog": false, "faults": 0}\n' "$m"; done)"
ran_() { mkdir -p "$t/ready/$1"; echo "{\"finished\": $2}" > "$t/ready/$1/part.json"; printf '%s\n' "$3" > "$t/ready/$1/methods.jsonl"; }
ready() {   # ready <part> <words of the refusal, or - for: it may start> <label>
  if out="$(python3 -I scripts/tap-matrix/ci_part.py ready --plan "$t/plan.json" --part "$1" --dir "$t/ready" 2>&1)"; then [ "$2" = - ] || fail "$3 (it may start)"
  else [ "$2" != - ] && grep -q -- "$2" <<< "$out" || fail "$3: $out"; fi; ok "the Mac's parts: $3"
}
ready mac-1 - "the first one may start"; ready mac-2 "mac-1 hasn't run to its end" "no other before it"; ready mac-3 "not in the plan" "none the plan doesn't have"
ran_ mac-1/attempt-1 false "$self_ok"; ready mac-1 - "a stopped one may be repeated"; ready mac-2 "mac-1 hasn't run to its end" "a stopped first one isn't enough"
ran_ mac-1/attempt-2 true "${self_ok/\"rc\": 0/\"rc\": 65}"; ready mac-2 "self-tests didn't all pass (${SELF%% *})" "a failed self-test stops the rest"; ready mac-1 "already run to its end" "a finished one is never repeated, whatever it found"
ran_ mac-1/attempt-2 true "$(sed 1d <<< "$self_ok")"; ready mac-2 "self-tests didn't all pass (${SELF%% *})" "a self-test that left no exit status stops the rest"
ran_ mac-1/attempt-2 true "$self_ok"; ready mac-2 - "the others start once the self-tests passed"
# A finished part with only a missed window in it (repeats.py) is run again, before any other, with its reasons written first.
ran_ mac-2/attempt-1 true '{"method": "mL", "rc": 65, "watchdog": false, "faults": 0}'
miss='{"method": "mL", "group": "gl", "case": "gl#0", "row": "R-L", "result": "failed", "detail": "TIMING: \u0027b\u0027 was ready 1.4 s after the tap before it, its limit is 1 s: not tapped", "facts": {"sent": ["light.turn_on"], "opens": []}}'
printf '%s\n' "$miss" > "$t/ready/mac-2/attempt-1/results.jsonl"; ready mac-2 - "a finished one that only missed a window may be repeated"
state_() { python3 -I scripts/tap-matrix/ci_part.py state --part "$1" --dir "$t/ready"; }
[ "$(state_ mac-2)" = "repeat 1: gl#0 R-L: missed window (TIMING: 'b' was ready 1.4 s after the tap before it, its limit is 1 s: not tapped)" ] && ok "the Mac's parts: ... and its state says why" || fail "the state: $(state_ mac-2)"
mkdir -p "$t/ready/mac-2/attempt-2"; python3 -I scripts/tap-matrix/ci_part.py repeat --part mac-2 --dir "$t/ready" --attempt 2
python3 -I -c 'import json,sys; n=json.load(open(sys.argv[1])); sys.exit(0 if (n["repeats"], n["reasons"]) == (1, ["gl#0 R-L: missed window (TIMING: \u0027b\u0027 was ready 1.4 s after the tap before it, its limit is 1 s: not tapped)"]) and n["writtenAt"].endswith("Z") else 1)' "$t/ready/mac-2/attempt-2/repeat.json" \
  && ok "the Mac's parts: ... and the reasons are written into the new attempt" || fail "repeat.json"
for n in 2 3; do ran_ mac-2/attempt-$n true '{"method": "mL", "rc": 65, "watchdog": false, "faults": 0}'; printf '%s\n' "$miss" > "$t/ready/mac-2/attempt-$n/results.jsonl"; done
ready mac-2 "it was repeated 2 times already" "two repeats are the most"; [ "$(state_ mac-2)" = finished ] || fail "after two repeats: $(state_ mac-2)"
rm -rf "$t/ready/mac-2/attempt-2" "$t/ready/mac-2/attempt-3"; printf '%s\n' "${miss/TIMING: *not tapped/target not found}" >> "$t/ready/mac-2/attempt-1/results.jsonl"
ready mac-2 "R-L in gl is a failure (target not found)" "a real failure beside the missed window: never repeated"
if python3 -I scripts/tap-matrix/ci_part.py repeat --part mac-2 --dir "$t/ready" --attempt 2 2>/dev/null; then fail "a reason was written for a part that can't be repeated"; fi
printf '%s\n' "$miss" > "$t/ready/mac-1/attempt-2/results.jsonl"; sed -i.bak '1s/^/{"method": "mL", "rc": 65, "watchdog": false, "faults": 0}\n/' "$t/ready/mac-1/attempt-2/methods.jsonl"
ready mac-2 "is a failure" "still refused"; rm -rf "$t/ready/mac-2"; ready mac-2 "mac-1 is to be repeated first" "a first part that is to be repeated comes before the others"
# After a stop (stop_rule.py) nothing of the run starts, and its part is neither finished nor to be repeated, whatever its files say.
rm -rf "$t/ready"; ran_ mac-1/attempt-1 true "$self_ok"; ran_ mac-2/attempt-1 true '{"method": "mL", "rc": 0, "watchdog": false, "faults": 0}'; : > "$t/ready/mac-2/attempt-1/results.jsonl"
[ "$(state_ mac-2)" = finished ] || fail "the stop's fixture: $(state_ mac-2)"
echo "mL: lock.unlock reached the home" > "$t/ready/mac-2/attempt-1/STOPPED"
for done_ in true false; do sed -i.bak "s/\"finished\": [a-z]*/\"finished\": $done_/" "$t/ready/mac-2/attempt-1/part.json"
  [ "$(state_ mac-2)" = "undeclared: mac-2/attempt-1/STOPPED: mL: lock.unlock reached the home" ] && ok "the Mac's parts: a stopped one says why (finished: $done_)" || fail "the state after a stop: $(state_ mac-2)"
done
ready mac-2 "sent a command no case declares" "none is run again after an undeclared command"; ready mac-1 "sent a command no case declares" "... nor any other"
# With main's word for the other parts (GO-ON-PARTS) they start, and the stopped one never again. The word names the stop by its file and bytes.
word_() { ( cd "$1" && for f in mac-*/attempt-*/STOPPED; do echo "go on with the other parts after $f $(shasum -a 256 < "$f" | cut -c1-64)"; done ) > "$1/GO-ON-PARTS.new"; mv "$1/GO-ON-PARTS.new" "$1/GO-ON-PARTS"; }
word_ "$t/ready"; [ "$(state_ mac-2)" = "left: it was stopped and doesn't go on, what it didn't reach stays not run" ] && ok "the Mac's parts: with the word, a part that was cut by its stop is left" || fail "the state with the word: $(state_ mac-2)"
ready mac-2 "it isn't run again" "... and never run again"; rm -rf "$t/ready"
ran_ mac-1/attempt-1 true "{\"method\": \"mL\", \"rc\": 65, \"watchdog\": false, \"faults\": 0}
$self_ok"; printf '%s\n' "$miss" > "$t/ready/mac-1/attempt-1/results.jsonl"; echo "mL: lock.unlock reached the home" > "$t/ready/mac-1/attempt-1/STOPPED"
ready mac-2 "sent a command no case declares" "a stop in the first part holds the second"; word_ "$t/ready"; ready mac-2 - "... which starts with the word"
[ "$(state_ mac-1)" = finished ] && ok "the Mac's parts: ... the stopped one isn't repeated, though its row alone would be" || fail "the stopped part's state: $(state_ mac-1)"
good="$(cat "$t/ready/GO-ON-PARTS")"
for bad in "" "go on" "${good% *}" "$good " "$good
$good" "${good/attempt-1/attempt-2}"; do printf '%s\n' "$bad" > "$t/ready/GO-ON-PARTS"; ready mac-2 "sent a command no case declares" "another word is none: '$(head -1 <<< "$bad" | cut -c1-60)'"; done
printf '%s\n' "$good" > "$t/ready/GO-ON-PARTS"; ready mac-2 - "the exact one is"; echo "mM: one more" >> "$t/ready/mac-1/attempt-1/STOPPED"
ready mac-2 "sent a command no case declares" "one more line in STOPPED asks for a new word"; rm -rf "$t/ready"
# The first part cut by its stop: the others wait for the word, and for its self-tests, all there and passed; not for its end.
cut_() { rm -rf "$t/ready"; ran_ mac-1/attempt-1 false "$1"; echo "mL: lock.unlock reached the home" > "$t/ready/mac-1/attempt-1/STOPPED"; word_ "$t/ready"; }
cut_ "$self_ok"; ready mac-2 - "a first part cut by its stop, its self-tests passed: with the word the others start"; ready mac-1 "it isn't run again" "... and it isn't run again"
rm "$t/ready/GO-ON-PARTS"; ready mac-2 "sent a command no case declares" "... without the word they don't"
cut_ "$(sed '$d' <<< "$self_ok")"; ready mac-2 "self-tests didn't all pass (${SELF##* })" "... nor with a self-test it didn't reach"
cut_ "${self_ok/\"faults\": 0/\"faults\": 1}"; ready mac-2 "self-tests didn't all pass (${SELF%% *})" "... nor with one that failed"; rm -rf "$t/ready"
python3 -I - "$here/run.sh" <<'PY' && ok "the Mac's parts: a repeat's reasons are written before its Simulator" || fail "run.sh writes the reasons too late"
import sys
s = open(sys.argv[1]).read(); at = [s.index(w) for w in ("ci_part.py ready --plan", 'ci_part.py repeat --part "$mine" --dir "$parts_so_far" --attempt "$attempt" || {', "\npart_note\n", "\nsession=1 ")]
sys.exit(at != sorted(at))
PY
python3 -I - "$here/run.sh" <<'PY' && ok "the Mac's parts: run.sh asks after it has the plan, before its attempt counts and before its Simulator" || fail "run.sh doesn't ask"
import sys
s = open(sys.argv[1]).read(); at = [s.index(w) for w in ("fetch_ci_build.sh \"$part\"", 'ci_part.py ready --plan "$work/run/plan.json" --part "$mine" --dir "$parts_so_far" || {', "\npart_note\n", "\nsession=1 ")]
sys.exit(at != sorted(at))
PY
# The build is downloaded once and kept; every check on its files is made for every part (fetch_ci_build.sh, on a stand-in gh and judges).
f="$t/fetch"; mkdir -p "$f/tool" "$f/bin" "$f/art/plan" "$f/art/identity" "$f/art/products" "$f/in"; cp "$here/fetch_ci_build.sh" "$f/tool/"; fsha="$(printf 'b%.0s' $(seq 1 40))"
echo '{"sha":"'"$fsha"'"}' > "$f/art/plan/plan.json"; echo '{}' > "$f/art/identity/build.json"; echo "Xcode X" | tee "$f/art/identity/toolchain.txt" > "$f/art/identity/run-toolchain.txt"
echo app > "$f/in/app"; tar -C "$f/in" -cf "$f/art/products/products.tar" app; shasum -a 256 "$f/art/products/products.tar" | cut -d' ' -f1 > "$f/art/identity/products.sha256"
echo 'print("Xcode X")' > "$f/tool/toolchain.py"; : > "$f/tool/release_xcode.py"
printf 'import os, sys\nif sys.argv[1] == "products": print("judged"); sys.exit(os.path.exists(os.environ["BAD"]))\n' > "$f/tool/ci_part.py"
cat > "$f/bin/gh" <<'SH'
#!/bin/bash
[ -z "${OFFLINE:-}" ] || { echo "no network" >&2; exit 1; }
echo "$*" >> "$GH_LOG"
case "$*" in
  "repo view"*) echo o/r ;;
  *artifacts*) printf 'tapmatrix-%s-a1\n' plan identity products ;;
  api*) echo ".github/workflows/tap-matrix-sim.yml $FSHA" ;;
  "run download"*) while [ $# -gt 0 ]; do case "$1" in --name) n="$2" ;; --dir) d="$2" ;; esac; shift; done; n="${n#tapmatrix-}"; mkdir -p "$d"; cp "$ART/${n%-a1}/"* "$d/" ;;
esac
SH
chmod +x "$f/bin/gh"; k=0
fetched() { k=$((k + 1)); BAD="$f/bad" GH_LOG="$f/gh.log" ART="$f/art" FSHA="$fsha" PATH="$f/bin:$PATH" bash "$f/tool/fetch_ci_build.sh" 77 "$fsha" "$f/out$k" "$f/dd$k" "$f/kept" > "$f/log" 2>&1; }
: > "$f/bad"; ! fetched && [ ! -e "$f/kept" ] && ok "the Mac's build: one that fails its check isn't kept" || fail "a refused build was kept: $(cat "$f/log")"; rm "$f/bad"
fetched && [ -f "$f/dd$k/app" ] && [ -f "$f/kept/tar/products.tar" ] && ok "the Mac's build: downloaded, checked and kept" || fail "no build kept: $(cat "$f/log")"
n="$(wc -l < "$f/gh.log")"; OFFLINE=1 fetched && [ -f "$f/dd$k/app" ] && [ -f "$f/out$k/plan.json" ] && grep -q "^judged" "$f/log" && grep -q "kept here" "$f/log" && [ "$n" = "$(wc -l < "$f/gh.log")" ] \
  && ok "the Mac's build: the next part takes the kept one without a network, and checks it again" || fail "the kept build: $(cat "$f/log")"
: > "$f/bad"; ! OFFLINE=1 fetched && ok "the Mac's build: a kept one that fails its check is refused" || fail "a bad kept build was used"; rm "$f/bad"
echo x >> "$f/kept/tar/products.tar"; ! OFFLINE=1 fetched && grep -q "aren't the build job's tar" "$f/log" && ok "the Mac's build: a kept tar that changed is refused" || fail "a changed tar was used: $(cat "$f/log")"
grep -q 'fetch_ci_build.sh "$part" "$sha" "$work/run" "$dd" "$runs_root/$short/build-$part" ||' "$here/run.sh" && ok "the Mac's build: kept by run and commit, outside the parts' folders" || fail "run.sh keeps the build elsewhere"
# All of them, one after another (mac_parts.sh), on a stand-in run.sh: what each start of part k leaves, in $PLAY.
cp "$here/mac_parts.sh" scripts/tap-matrix/; cat > scripts/tap-matrix/run.sh <<'SH'
#!/bin/bash
k="${2#*:}"; echo "$k" >> "$PLAYED"; [ "$k" -le "${PARTS:-2}" ] || { echo "ci_part: mac-$k is not in the plan"; exit 1; }
n=$(grep -cx "$k" "$PLAYED"); how="$(sed -n "s/^$k\.$n //p" <<< "$PLAY")"; [ "$how" != none ] || exit 1
d="$TAPMATRIX_PARTS_ROOT/$(git rev-parse HEAD | cut -c1-10)/part-${2%:*}/mac-$k/attempt-$n"; mkdir -p "$d"; : > "$d/results.jsonl"; : > "$d/methods.jsonl"
kept="$TAPMATRIX_PARTS_ROOT/$(git rev-parse HEAD | cut -c1-10)/build-${2%:*}/said"; mkdir -p "$kept"   # as fetch_ci_build.sh keeps it: LONG are the parts with a long run
[ -n "${NO_PLAN:-}" ] || python3 -I -c 'import json, sys
long = sys.argv[2].split(); print(json.dumps({"mac": {"parts": [{"index": k, "methods": ["testNearLightsLarge", "mX"] if str(k) in long else ["m"]} for k in range(1, int(sys.argv[1]) + 1)]}}))' "${PARTS:-2}" "${LONG:-}" > "$kept/plan.json"
case "$how" in
stop) echo '{"finished": false, "done": 0, "methods": ["m"]}' > "$d/part.json"; exit 143 ;;
wrong) echo '{"finished": true, "done": 1, "methods": ["m"]}' > "$d/part.json"; echo "m: x" > "$d/STOPPED"; exit 86 ;;
wrongcut) echo '{"finished": false, "done": 0, "methods": ["m"]}' > "$d/part.json"; echo "m: x" > "$d/STOPPED"; exit 86 ;;
wrongquiet) echo '{"finished": true, "done": 1, "methods": ["m"]}' > "$d/part.json"; exit 86 ;;
stuck) echo '{"finished": false, "done": 0, "methods": ["m"]}' > "$d/part.json"; echo "STOP FAILED: still there"; exit 1 ;;
broken) echo '{"finished": false, "done": 0, "methods": ["m"]}' > "$d/part.json"; echo '{"method": "m", "row": "R", "group": "g", "result": "failed", "detail": "sent [b]"}' > "$d/results.jsonl"; exit 143 ;;
missed) echo '{"finished": true, "done": 1, "methods": ["mL"]}' > "$d/part.json"; echo '{"method": "mL", "rc": 65, "watchdog": false, "faults": 0}' > "$d/methods.jsonl"
  echo '{"method": "mL", "row": "R-L", "group": "gl", "case": "gl#0", "result": "failed", "detail": "TIMING: \u0027b\u0027 was ready 1.4 s after the tap before it, its limit is 1 s: not tapped", "facts": {"sent": ["light.turn_on"], "opens": []}}' > "$d/results.jsonl"; exit 1 ;;
red) echo '{"finished": true, "done": 1, "methods": ["m"]}' > "$d/part.json"; exit 1 ;;
*) echo '{"finished": true, "done": 1, "methods": ["m"]}' > "$d/part.json" ;;
esac
SH
mkdir -p "$t/dfbin"; printf '#!/bin/bash\nn=$(($(cat "$DFN" 2>/dev/null || echo 0) + 1)); echo $n > "$DFN"; set -- ${GB:-50}; [ $n -le $# ] || n=$#\necho h; echo "d 1 1 $((${!n} * 1048576)) 1%% /"\n' > "$t/dfbin/df"; printf '#!/bin/bash\necho "$1" >> "$DFN.slept"\n' > "$t/dfbin/sleep"; export DFN="$t/dfn"; printf '#!/bin/bash\n[ -z "${NO_READ:-}" ] || exit 1\necho "${MORE:-130}"\n' > "$t/dfbin/osascript"; # macOS's own `seq`: it counts down from the first to a smaller last one, where Linux prints nothing (review, 2026-12-23).
printf '#!/bin/bash\na=$1; b=$2; while :; do echo $a; [ $a != $b ] || break; [ $a -lt $b ] && a=$((a + 1)) || a=$((a - 1)); done\n' > "$t/dfbin/seq"
chmod +x "$t/dfbin/"*
all_() {   # all_ <exit> <the parts started> <words> <label> <PLAY>
  rm -rf "$t/plays" "$t/played"; : > "$t/played"
  if PLAY="$5" PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays" PATH="$t/dfbin:$PATH" bash scripts/tap-matrix/mac_parts.sh 77 > "$t/all.txt" 2>&1; then got=0; else got=$?; fi
  [ "$got" = "$1" ] && [ "$(tr '\n' ' ' < "$t/played")" = "$2 " ] && grep -q -- "$3" "$t/all.txt" && ok "mac_parts: $4" || { cat "$t/all.txt"; fail "mac_parts: $4 (exit $got, started $(tr '\n' ' ' < "$t/played"))"; }
}
all_ 0 "1 2 3" "all 2 parts are done" "each part once, until the plan has no more" ""
all_ 0 "1 1 2 3" "all 2 parts are done" "a stopped part is repeated whole, then the next" "1.1 stop"
all_ 0 "1 2 3" "found failures" "a finished part with a failure isn't repeated, and the others still run" "1.1 red"
all_ 1 "1" "no repeat clears: R in g" "a part stopped after a failure is not repeated, and nothing more runs" "1.1 broken"
all_ 1 "1 1 1" "was stopped 3 times" "three stops of a part are enough" "1.1 stop
1.2 stop
1.3 stop"
all_ 1 "1" "couldn't be stopped cleanly" "nothing runs beside a step that couldn't be ended" "1.1 stuck"
all_ 0 "1 2 2 3" "part 2 (repeat 1: gl#0 R-L: missed window" "a finished part that only missed a window is repeated whole, at once" "2.1 missed"
all_ 0 "1 1 1 2 3" "found failures" "... at most twice, then it stays failed and the others still run" "1.1 missed
1.2 missed
1.3 missed"
all_ 0 "1 1 1 2 3" "part 1 (repeat 1, stopped 1: " "... also after a repeat that was stopped" "1.1 missed
1.2 stop"
all_ 1 "1 1" "no repeat clears: R in g" "... but not once a stopped repeat had found a failure" "1.1 missed
1.2 broken"
all_ 1 "1" "didn't start" "a part that made no attempt isn't tried for ever" "1.1 none"
again_() {   # the same run started once more: nothing may start
  if PLAY="" PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays" PATH="$t/dfbin:$PATH" bash scripts/tap-matrix/mac_parts.sh 77 > "$t/all.txt" 2>&1; then got=0; else got=$?; fi
  [ "$got" = 86 ] && [ "$(tr '\n' ' ' < "$t/played")" = "$1 " ] && grep -q "STOPPED" "$t/all.txt" && ok "mac_parts: ... and a later start taps nothing either" || fail "mac_parts: it started again after a stop (exit $got, $(tr '\n' ' ' < "$t/played"))"
}
stop_suite() {   # every way a stop can look; `all_` ends the test at the first that's wrong
  all_ 86 "1" "STOPPED: a tap sent a command" "a stop on a part's last method: the next part doesn't start" "1.1 wrong"; again_ 1
  all_ 86 "1" "STOPPED: a tap sent a command" "a stop with every row passed: the part isn't tapped again" "1.1 wrongcut"; again_ 1
  all_ 86 "1 2" "STOPPED: a tap sent a command" "... in a later part as well" "2.1 wrong"; again_ "1 2"
  # The word for the other parts: they run, once each, and it still ends with 86.
  export PARTS=4
  all_ 86 "1 2" "STOPPED: a tap sent a command" "a stop in part 2 of 4" "2.1 wrongcut"; go_="$(echo "$t/plays"/*/part-77)"
  echo "go on with the other parts" > "$go_/GO-ON-PARTS"; again_ "1 2"
  word_ "$go_"; more_ "1 2 3 4 5" "part 2: it was stopped" "with the word the other parts run, not the stopped one" ""
  more_ "1 2 3 4 5 5" "this run stays stopped" "... and a later start finds nothing more to do, still 86" ""
  all_ 86 "1 2" "STOPPED: a tap sent a command" "a stop in part 2, once more" "2.1 wrong"; go_="$(echo "$t/plays"/*/part-77)"; word_ "$go_"
  more_ "1 2 3" "STOPPED: a tap sent a command.*mac-3" "a new stop asks for a new word" "3.1 wrong"
  all_ 86 "1" "STOPPED: a tap sent a command" "a stop in part 1" "1.1 wrong"; word_ "$(echo "$t/plays"/*/part-77)"
  more_ "1 2" "no repeat clears" "a failure after it ends the run as before, but with 86" "2.1 broken"
  all_ 86 "1" "STOPPED: a tap sent a command" "a stop that cuts part 1" "1.1 wrongcut"; word_ "$(echo "$t/plays"/*/part-77)"
  more_ "1 2 3 4 5" "part 1: it was stopped" "with the word the parts after it run" ""
  export PARTS=2
}
more_() {   # more_ <the parts started so far> <words> <label> <PLAY>: the same run started once more, which ends with 86
  if PLAY="$4" PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays" PATH="$t/dfbin:$PATH" bash scripts/tap-matrix/mac_parts.sh 77 > "$t/all.txt" 2>&1; then got=0; else got=$?; fi
  [ "$got" = 86 ] && [ "$(tr '\n' ' ' < "$t/played")" = "$1 " ] && grep -q -- "$2" "$t/all.txt" && ok "mac_parts: $3" || { cat "$t/all.txt"; fail "mac_parts: $3 (exit $got, started $(tr '\n' ' ' < "$t/played"))"; }
}
stop_suite
all_ 86 "1" "left no STOPPED" "an exit of 86 alone ends it too" "1.1 wrongquiet"
cp scripts/tap-matrix/mac_parts.sh "$t/parts.good"
parts_mutant() {   # parts_mutant <label> <python on s>
  python3 -I -c 'import sys; s = open(sys.argv[1]).read(); b = s; exec(sys.argv[3]); assert s != b; open(sys.argv[2], "w").write(s)' "$t/parts.good" scripts/tap-matrix/mac_parts.sh "$2" || fail "the mutant changes nothing: $1"
  if (stop_suite) > "$t/mutant.txt" 2>&1; then fail "NOT caught: $1"; fi; ok "caught: $1 ($(grep -m1 '^FAIL' "$t/mutant.txt" | cut -c1-110))"; cp "$t/parts.good" scripts/tap-matrix/mac_parts.sh
}
parts_mutant "the exit and the mark aren't looked at after a part, nor its state" 's = s.replace("  undeclared; [ \"$rc\" != 86 ]", "  true; [ \"$rc\" != 860 ]").replace("  undeclared\n", "").replace("    undeclared:*)", "    nothing:*)")'
parts_mutant "a stop ends it like any failure" 's = s.replace("$f\"; exit 86; }", "$f\"; exit 1; }")'
parts_mutant "any word will do" 's = s.replace("grep -Fxq -- \"$(word \"$f\")\" \"$root/GO-ON-PARTS\" 2>/dev/null", "[ -e \"$root/GO-ON-PARTS\" ]").replace("    undeclared:*)", "    nothing:*)")'
parts_mutant "with the word the stop is forgotten" 's = s.replace("trap \x27stays_red $?\x27 EXIT", ":")'
parts_mutant "the stopped part is taken up again" 's = s.replace("left:*) say \"part $k: ${now#left: }\"; k=$((k + 1)); continue ;;", "")'
parts_mutant "a later start doesn't look" 's = s.replace("  undeclared\n", "").replace("    undeclared:*)", "    nothing:*)")'
for room in "GB=13 13 130" "MORE=59 50 59" "NO_READ=1 50 0"; do read -r how gb more <<< "$room"; rm -f "$t/played" "$DFN" "$DFN.slept"; if env "$how" PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays2" PATH="$t/dfbin:$PATH" bash scripts/tap-matrix/mac_parts.sh 77 > "$t/all.txt" 2>&1; then fail "it started without room ($how)"; fi
  grep -q "stopped: disk, $gb GB free on this Mac's own disk and $more GB" "$t/all.txt" && [ ! -f "$t/played" ] && [ "$(sort "$DFN.slept" | uniq -c | tr -s " ")" = " 20 60" ] && ok "mac_parts: too little room stops it after 20 minutes ($how)" || fail "disk: $(cat "$t/all.txt")"; done
rm -f "$t/played" "$DFN" "$DFN.slept"; env GB="13 13 14" PLAY= PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays4" PATH="$t/dfbin:$PATH" bash scripts/tap-matrix/mac_parts.sh 77 > "$t/all.txt" 2>&1 \
  && grep -q "part 1 waits for 14 and 60" "$t/all.txt" && [ "$(grep -c . "$DFN.slept")" = 2 ] && [ "$(tr '\n' ' ' < "$t/played")" = "1 2 3 " ] && ok "mac_parts: it waits for room, then goes on" || fail "disk: $(cat "$t/all.txt")"
rm -f "$t/played"; env GB=14 MORE=60 PLAY= PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays3" PATH="$t/dfbin:$PATH" bash scripts/tap-matrix/mac_parts.sh 77 > "$t/all.txt" 2>&1 && [ -f "$t/played" ] && ok "mac_parts: 14 and 60 are enough" || fail "disk: $(cat "$t/all.txt")"
# A part with a long run (ci_part.py, LONG_RUNS) needs 20: it steps back while there is less, and is never left out.
roomy_() {   # roomy_ <exit> <the parts started> <words> <label> [VAR=value…]
  local want="$1" order="$2" words="$3" label="$4"; shift 4; rm -rf "$t/plays5" "$t/played" "$DFN" "$DFN.slept"
  if env PLAY="${PLAY5:-}" PLAYED="$t/played" TAPMATRIX_PARTS_ROOT="$t/plays5" PATH="$t/dfbin:$PATH" "$@" bash -c 'exec bash scripts/tap-matrix/mac_parts.sh 77 ${COUNT-5}' > "$t/all.txt" 2>&1; then got=0; else got=$?; fi
  [ "$got" = "$want" ] && [ "$(tr '\n' ' ' < "$t/played")" = "$order " ] && grep -q -- "$words" "$t/all.txt" && ok "mac_parts: $label" || fail "mac_parts: $label (exit $got, started $(tr '\n' ' ' < "$t/played"): $(cat "$t/all.txt"))"
}
roomy_ 0 "1 2 3 4 5" "part 2 (new): starts" "with 20 free the plan's own order" PARTS=5 LONG="2 3" GB=20
roomy_ 0 "1 4 5 2 3" "part 2 waits for 20 and 60, the others go first" "under 20 the others go first, then the long ones, each once" PARTS=5 LONG="2 3" GB="17 17 17 17 17 17 25"
roomy_ 0 "1 4 2 3 5" "part 2 (new): starts" "... which come as soon as there is room" PARTS=5 LONG="2 3" GB="17 17 17 25"
roomy_ 1 "1 4 5" "stopped: disk, 17 GB free on this Mac's own disk and 130 GB that macOS would free: part 2 needs 20 and 60" "... and with nothing else left they are waited for, then named, never left out" PARTS=5 LONG="2 3" GB=17
[ "$(sort "$DFN.slept" | uniq -c | tr -s " ")" = " 20 60" ] && ok "mac_parts: ... after 20 minutes" || fail "mac_parts: the wait for 20: $(cat "$DFN.slept")"
for n in 5 ""; do   # with the count and without it
  roomy_ 1 "1 2 3 4" "stopped: disk, 17 GB free on this Mac's own disk and 130 GB that macOS would free: part 5 needs 20 and 60" "a long part that is the last one is waited for and named (count: ${n:-none})" PARTS=5 LONG=5 GB=17 COUNT="$n"
  [ "$(grep -c . "$DFN.slept")" = 20 ] || fail "mac_parts: the last one's wait: $(cat "$DFN.slept")"
done
roomy_ 0 "1 2 3 4 5" "part 5 waits for 20 and 60" "... and runs once when there is room later" PARTS=5 LONG=5 GB="17 17 17 17 17 17 17 25"
roomy_ 0 "1 2 3 4 5 6" "all 5 parts are done" "... also without the count" PARTS=5 LONG=5 GB="17 17 17 17 17 17 17 25" COUNT=
PLAY5="2.1 broken"; roomy_ 1 "1 2" "part 2 was stopped after a failure" "a long part stopped after a failure ends it at once, whatever is left" PARTS=5 LONG=2 GB="17 25 25 17"
PLAY5="2.1 stop
2.2 stop
2.3 stop"; roomy_ 1 "1 2 2 2" "part 2 was stopped 3 times" "... and so do its three stops" PARTS=5 LONG=2 GB="17 25 25 25 25 25 25 17"; PLAY5=
roomy_ 1 "1" "part 2 waits for 20 and 60" "without the plan every later part needs 20" PARTS=5 LONG= GB=17 NO_PLAN=1
roomy_ 0 "1 2 3 4 5" "part 2 (new): starts" "... and none of them does when the plan has no long run" PARTS=5 LONG= GB=17
for m in testNearThermoMedium testNearLightsLarge; do grep -q "\"method\": \"$m\"" "$real/docs/tap-matrix/cases.json" && grep -q "LONG_RUNS = .*\"$m\"" "$here/ci_part.py" || fail "ci_part.py's LONG_RUNS: $m"; done; ok "mac_parts: both long runs are methods of the matrix"
git checkout -q -- . ; rm -f scripts/tap-matrix/mac_parts.sh scripts/tap-matrix/run.sh

# 3. The gate: a hosted record, committed, checked against a stand-in GitHub (`gh` on PATH).
part_of_mac=""; plan_; fixture ""; assemble >/dev/null; cp "$t/rec.json" "$t/rec-hosted.json"
part_of_mac=1; plan_; fixture ""; by_run=78; assemble >/dev/null; by_run=""; cp "$t/rec.json" "$t/rec-joined.json"; cp "$t/rec-hosted.json" "$t/rec.json"
g="$t/gate"; mkdir -p "$g/docs/tap-matrix" "$g/releases/ios" "$t/bin"
cd "$g"; git init -q; git config user.email t@e; git config user.name t
cp -R "$r/docs" "$r/.github" . ; echo code > app.swift; git add -A; git commit -qm base; X="$(git rev-parse HEAD)"; XT="$(git rev-parse "$X^{tree}")"
# The record, rewritten for this repo's commit (as record.py would have written it for X).
python3 -I - "$t/rec.json" "$S" "$X" "$T" "$XT" "$g/releases/ios/$X.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); S, X, T, XT = sys.argv[2:6]
r["sha"] = X; r["build"]["builtFrom"] = X; r["build"]["tree"] = XT; r["build"]["treeAtSha"] = XT
json.dump(r, open(sys.argv[6], "w"), indent=1, sort_keys=True)
PY
git add -A; git commit -qm record; Y="$(git rev-parse HEAD)"
cat > "$t/bin/gh" <<'SH'
#!/bin/bash
# A stand-in for GitHub: answers from $GH_FAKE (attest.json, run.json, jobs.jsonl; verify.rc).
if [ "$1" = attestation ]; then
  [ "$(cat "$GH_FAKE/verify.rc" 2>/dev/null || echo 0)" = 0 ] || { echo "verification failed" >&2; exit 1; }
  cat "$GH_FAKE/attest.json"; exit 0
fi
case "$*" in
  "api --paginate repos/o/r/actions/workflows/tap-matrix-sim.yml/runs?head_sha="*) [ -f "$GH_FAKE/runs.jsonl" ] && cat "$GH_FAKE/runs.jsonl" || { echo "HTTP 502" >&2; exit 1; } ;;
  "api repos/o/r/git/matching-refs/heads/tap-matrix-part/"*) grep "tap-matrix-part/$(sed 's/.*part\/\([0-9]*\).*/\1/' <<< "$2")" "$GH_FAKE/refs" || true ;;
  *"/runs/6"[0-9]"/artifacts"*) ls "$GH_FAKE/$(sed 's/.*runs\/\([0-9]*\).*/\1/' <<< "$3")" ;;
  *"/runs/6"[0-9]"/attempts/1/jobs --jq .jobs[]") cat "$GH_FAKE/jobs-$(sed 's/.*runs\/\([0-9]*\).*/\1/' <<< "$3").jsonl" ;;
  "run download 6"*) mkdir -p "$9"; cp -R "$GH_FAKE/$3/$7/." "$9/" ;;
  *"/runs/78/attempts/1/jobs --jq .jobs[]") cat "$GH_FAKE/joinjobs.jsonl" ;;
  *"/jobs --jq .jobs[]") cat "$GH_FAKE/jobs.jsonl" ;;
  "api repos/o/r/actions/runs/77/attempts/1") cat "$GH_FAKE/run.json" ;;
  "api repos/o/r/actions/runs/78/attempts/1") [ -f "$GH_FAKE/joins.json" ] && cat "$GH_FAKE/joins.json" || { echo "no run 78" >&2; exit 1; } ;;
  *) echo "not found: $*" >&2; exit 1 ;;
esac
SH
chmod +x "$t/bin/gh"; export GH_FAKE="$t/gh"
github() {   # github [variant python on cert, run, jobs]
  rm -rf "$GH_FAKE"; mkdir -p "$GH_FAKE"
  python3 -I - "$GH_FAKE" "$X" "${1:-}" <<'PY'
import json, os, sys
d, X, variant = sys.argv[1:4]
cert = {"sourceRepositoryDigest": X, "buildSignerDigest": X, "runnerEnvironment": "github-hosted",
        "runInvocationURI": "https://github.com/o/r/actions/runs/77/attempts/1",
        "buildSignerURI": "https://github.com/o/r/.github/workflows/tap-matrix-sim.yml@refs/heads/main"}
run = {"head_sha": X, "path": ".github/workflows/tap-matrix-sim.yml", "conclusion": "success"}
jobs = [{"name": n, "id": i, "conclusion": "success"} for n, i in
        (("plan", 1), ("build", 2), ("shard 1/2", 11), ("shard 2/2", 12), ("assemble", 99))]
hosted = {"runner_name": "GitHub Actions 7", "runner_group_name": "GitHub Actions"}
for j in jobs:
    j.update(hosted)
# The workflow's runs at X, by GitHub: 77 made the record, 78 joins. older(id, …): one before it, with one shard.
runs, refs = {77: {}, 78: {}}, {}
runs = {i: {"id": i, "head_sha": X, "run_attempt": 1, "status": "completed", "conclusion": "success", "created_at": "t"} for i in runs}
total = None
def older(i, rows=(), rc=0, chunk="success", uploaded=True, status="completed", ran=True, record=None):
    runs[i] = dict(runs[77], id=i, status=status, conclusion="failure")
    j = {"name": "shard 1/1", "id": i * 10, "conclusion": "success", "started_at": "s", "steps": [{"name": "Chunk 1", "conclusion": chunk}] if ran else []}
    open(f"{d}/jobs-{i}.jsonl", "w").write(json.dumps(dict(j, **hosted) if ran else dict(j, conclusion="cancelled", runner_name="")) + "\n")
    os.makedirs(f"{d}/{i}", exist_ok=True)
    if uploaded and ran:
        u = f"{d}/{i}/tapmatrix-shard-1-a1-c1"; os.makedirs(u)
        json.dump({"methods": ["mA"], "finished": True, "done": 1}, open(f"{u}/part.json", "w"))
        open(f"{u}/methods.jsonl", "w").write(json.dumps({"method": "mA", "rc": rc, "watchdog": False, "faults": 0}) + "\n")
        open(f"{u}/results.jsonl", "w").write("".join(json.dumps(dict(r, method="mA")) + "\n" for r in rows))
    if record is not None:
        os.makedirs(f"{d}/{i}/tapmatrix-record-a1"); json.dump(record, open(f"{d}/{i}/tapmatrix-record-a1/ci.json", "w"))
red = {"row": "R-A", "group": "ga", "result": "failed", "detail": "sent nothing"}
joins, joinjobs = None, [dict(hosted if c == "success" else {}, name=n, id=i, conclusion=c) for n, i, c in (("plan", 201, "skipped"), ("assemble", 299, "success"))]
exec(variant)
if not joins and runs:
    runs.pop(78, None)
if runs is not None:
    open(f"{d}/runs.jsonl", "w").write(f"{len(runs) if total is None else total}\n" + "".join(json.dumps(r) + "\n" for r in runs.values()))
open(f"{d}/refs", "w").write("".join(f"refs/heads/tap-matrix-part/{i} {c}\n" for i, c in refs.items()))
if joins:
    json.dump(joins, open(f"{d}/joins.json", "w"))
open(f"{d}/joinjobs.jsonl", "w").write("".join(json.dumps(j) + "\n" for j in joinjobs))
json.dump([{"verificationResult": {"signature": {"certificate": cert}}}], open(f"{d}/attest.json", "w"))
json.dump(run, open(f"{d}/run.json", "w"))
open(f"{d}/jobs.jsonl", "w").write("".join(json.dumps(j) + "\n" for j in jobs))
PY
}
gate() {   # gate <want exit> <label> <reason|-> [variant] [extra args]
  github "${4:-}"
  if PATH="$t/bin:$PATH" GITHUB_REPOSITORY=o/r python3 -I "$here/check_record.py" "$Y" --repo "$g" ${5:-} > "$t/gate.txt" 2>&1; then got=0; else got=1; fi
  [ "$got" = "$1" ] || { cat "$t/gate.txt"; fail "$2 (exit $got, wanted $1)"; }
  [ "$3" = - ] || grep -q -- "$3" "$t/gate.txt" || { cat "$t/gate.txt"; fail "$2: exit $got, but not for '$3'"; }
  ok "$2"
}
gate 0 "a hosted record with its attestation, run and shard jobs is accepted" - ""
gate 0 "(and with --require-attested)" - "" --require-attested
gate 1 "an attestation that doesn't verify is refused" "doesn't verify" 'open(f"{d}/verify.rc","w").write("1")'
gate 1 "an attestation of another commit is refused" "no attestation of it was signed" 'cert["sourceRepositoryDigest"]="0"*40'
gate 1 "an attestation by the workflow at another commit is refused" "no attestation of it was signed" 'cert["buildSignerDigest"]="0"*40'
gate 1 "an attestation from another run is refused" "no attestation of it was signed" 'cert["runInvocationURI"]=cert["runInvocationURI"].replace("/77/","/78/")'
gate 1 "an attestation from another run attempt is refused" "no attestation of it was signed" 'cert["runInvocationURI"]=cert["runInvocationURI"].replace("attempts/1","attempts/2")'
gate 1 "an attestation from a self-hosted runner is refused" "no attestation of it was signed" 'cert["runnerEnvironment"]="self-hosted"'
gate 1 "an attestation by another workflow is refused" "no attestation of it was signed" 'cert["buildSignerURI"]="https://github.com/o/r/.github/workflows/other.yml@refs/heads/main"'
gate 1 "a run on another commit is refused" "its run is on" 'run["head_sha"]="0"*40'
gate 1 "a run that didn't succeed is refused" "its run concluded 'failure'" 'run["conclusion"]="failure"'
gate 1 "a run of another workflow is refused" "its run is of" 'run["path"]=".github/workflows/other.yml"'
gate 1 "a shard job GitHub says failed is refused" "shard 2/2: its job concluded 'failure'" 'jobs[3]["conclusion"]="failure"'
gate 1 "a shard job GitHub doesn't have is refused" "shard 2/2: 0 jobs" 'del jobs[3]'
gate 1 "a shard job other than the record's is refused" "isn't the run's" 'jobs[2]["id"]=55'
gate 1 "a shard job the record doesn't name is refused" "shard jobs the record doesn't name" 'jobs.append({"name":"shard 3/3","id":13,"conclusion":"success"})'
gate 1 "a shard on a machine that isn't GitHub's is refused" "shard 2/2: its job ran on 'mac' of group 'Default'" 'jobs[3].update(runner_name="mac", runner_group_name="Default")'
gate 1 "a build on a machine that isn't GitHub's is refused" "its build job ran on 'mac'" 'jobs[1].update(runner_name="mac", runner_group_name="Default")'
# The other runs at the commit, from GitHub's list of now.
gate 0 "a record made on GitHub alone says that local runs aren't listed" "Other runs at this commit: 0 (local runs not listed)" ""
gate 1 "a list of runs that can't be read refuses" "can't be read (gh api" 'runs=None'
gate 1 "a list that isn't whole refuses" "isn't whole (1 of \[2\])" 'total=2'
gate 1 "a list without the record's own run refuses" "doesn't hold its own run 77" 'older(60); del runs[77]'
gate 1 "a record whose run was run again after it refuses" "was run again after it (attempt 2, not 1)" 'runs[77]["run_attempt"]=2'
gate 0 "an earlier run that found no failure is listed" "60 attempt 1: no failure" 'older(60)'
gate 0 "... one that never had a machine" "60 attempt 1: nothing was tapped" 'older(60, ran=False)'
gate 0 "... one that was cancelled before anything was uploaded" "60 attempt 1: nothing was tapped" 'older(60, uploaded=False, chunk="cancelled")'
gate 0 "... one whose tap wasn't judged, with the row's name" "60 attempt 1: not judged; not judged: R-A in ga" 'older(60, [dict(red, detail="LOG FAULT: not judged: 1 connection")], rc=65)'
gate 1 "an earlier run with a failed tap refuses: a new run alone never clears it" "run 60 attempt 1 at this commit: failed (R-A in ga; mA ended with exit 65), with no written reason" 'older(60, [red], rc=65)'
gate 1 "... with a failed self-test too" "failed (mA ended with exit 65), with no written reason" 'older(60, rc=65)'
gate 1 "... one whose upload is missing" "unknown (shard 1/1: attempt 1's chunk 1 ended" 'older(60, uploaded=False)'
gate 1 "... one that is still going" "not finished (run 60 is still going (queued))" 'older(60, status="queued")'
gate 1 "... one whose jobs can't be read" "can't be read (gh api" 'older(60); os.remove(f"{d}/jobs-60.jsonl")'
gate 1 "... a joining run whose Mac part had a failure" "failed (R-L in gl), with no written reason" 'older(60, ran=False, record={"shardsRunId": "59", "failures": ["R-L in gl"]})'
gate 1 "... one whose Mac part was handed over and never joined" "unknown (its Mac part was handed over and never joined)" 'older(60); refs[60]="e"*40'
gate 1 "a failed assemble job is refused" "its assemble job didn't pass" 'jobs[4]["conclusion"]="failure"'
# The committed bytes are what was attested: an edit, a forged ci block, a Mac record under --require-attested.
edit() {   # edit <python on r>: a new record commit on top of the base
  git checkout -q "$X"; git checkout -q -B "edit-$RANDOM"; mkdir -p releases/ios
  git show "$Y0:releases/ios/$X.json" > "releases/ios/$X.json"
  python3 -I - "releases/ios/$X.json" "$1" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(r, open(sys.argv[1], "w"), indent=1, sort_keys=True)
PY
  git add -A; git commit -qm edit; Y="$(git rev-parse HEAD)"
}
Y0="$Y"
# The written reason, in the file beside the record: the run, its attempt, exactly what failed, why, and who reviewed it.
because() {   # because <python on `why`>: the record as it was signed, with a reasons file beside it
  git checkout -q "$X"; git checkout -q -B "why-$RANDOM"; mkdir -p releases/ios; git show "$Y0:releases/ios/$X.json" > "releases/ios/$X.json"
  python3 -I - "releases/ios/$X.reasons.json" "$1" <<'PY'
import json, sys
why = {"60": {"attempt": 1, "failed": ["R-A in ga", "mA ended with exit 65"], "reason": "the stub was stopped by hand", "reviewer": "a1d5375"}}
exec(sys.argv[2]); open(sys.argv[1], "w").write(why if isinstance(why, str) else json.dumps(why))
PY
  git add -A; git commit -qm why; Y="$(git rev-parse HEAD)"
}
was='older(60, [red], rc=65)'
because ''; gate 0 "a failed earlier run with its written, reviewed reason is accepted, and named" "60 attempt 1: failed (R-A in ga; mA ended with exit 65), with a written reason" "$was"
gate 1 "a second failed run needs its own" "run 61 attempt 1 at this commit: failed" "$was; older(61, [red], rc=65)"
gate 1 "a reason for a run that doesn't exist is refused" "a reason is given for run 60, which isn't a run at this commit" ""
gate 1 "a reason for a run that had no failure is refused" "a reason is given for run 60, which had no failure" 'older(60)'
gate 1 "a reason doesn't answer for a later attempt" "its reason is for attempt 1" "$was"'; runs[60]["run_attempt"]=2'
because 'why["60"]["failed"].pop()'; gate 1 "a reason that leaves out a failure is refused" "doesn't name exactly what failed" "$was"
because 'why["60"]["failed"].append("R-Z in gz")'; gate 1 "... or names another one" "doesn't name exactly what failed" "$was"
because 'why["60"]["reviewer"]=" "'; gate 1 "a reason nobody reviewed is refused" "has no reviewer" "$was"
because 'del why["60"]["reason"]'; gate 1 "a reviewer without a reason is refused" "has no reason" "$was"
because 'why="{"'; gate 1 "a reasons file that doesn't parse is refused" "the reasons file isn't a list of runs" "$was"
because ''; echo x > releases/ios/other.json; git add -A; git commit -qm other; Y="$(git rev-parse HEAD)"
gate 1 "a record-only commit holds those two files and nothing else" "no record in releases/ios/ covers" "$was"
Y="$Y0"
# What a signed record says about a run holds only while that run is as it was, and also after GitHub forgets it.
edit 'r["ci"]["otherRuns"]=[{"runId": "60", "attempt": 1, "result": "failed", "failures": ["R-A in ga"], "methods": 1}]'
gate 1 "a failed run the record names still needs its reason, though GitHub no longer lists it" "run 60 attempt 1 at this commit: failed (R-A in ga), with no written reason" ""
edit 'del r["ci"]["otherRuns"]'; gate 1 "a record that doesn't list the other runs is refused" "doesn't list the other runs" ""
edit 'r["ci"]["runId"]="78"'; gate 1 "a record naming another run is refused" "can't be read from GitHub" ""
edit 'r["ci"]["shardsRunId"]="79"'; gate 1 "a record whose shards are of a run that isn't there is refused" "its shards' run 79 attempt 1 can't be read" ""
edit 'r["ci"]["shardCount"]=1; r["ci"]["shards"]=r["ci"]["shards"][:1]'; gate 1 "a record hiding a shard is refused" "shard 2/2" ""
edit 'r["ci"]["shards"][1]["conclusion"]="failure"'; gate 1 "a record saying a shard failed is refused" "the record says its job concluded 'failure'" ""
edit 'r["ci"]["repository"]="x/y"'; gate 1 "a record from another repository is refused" "its run is in" ""
edit 'r["mode"]["runner"]="mac"'; gate 1 "a hosted record whose mode doesn't name the hosted runner is refused" "doesn't name the hosted runner" ""
edit 'r.pop("ci"); r["runner"]="scripts/tap-matrix/run.sh"; r["mode"].pop("runner")'
gate 1 "a Mac's own record is refused: no release counts on it" "one PR's proof, never a release's" ""
gate 0 "(control) it stays one PR's own proof, with --pr-proof" "PROOF FOR ONE PR ONLY" "" --pr-proof
export GITHUB_WORKFLOW_REF=o/r/.github/workflows/ios-release.yml@refs/heads/main
gate 1 "the release workflow refuses --pr-proof" "never for a release" "" --pr-proof; unset GITHUB_WORKFLOW_REF
edit 'r.pop("ci")'; gate 1 "a hosted runner's record with its ci block removed is refused" "names no hosted run" ""
# A record with a Mac part, signed by the run that joined it (78), over the shards of another (77).
joined='joins=dict(run); refs[77]="c"*40; cert["runInvocationURI"]=cert["runInvocationURI"].replace("/77/","/78/"); jobs[4]["conclusion"]="skipped"'
python3 -I - "$t/rec-joined.json" "$X" "$XT" "$t/joined.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); r["sha"] = r["build"]["builtFrom"] = sys.argv[2]; r["build"]["tree"] = r["build"]["treeAtSha"] = sys.argv[3]
json.dump(r, open(sys.argv[4], "w"), sort_keys=True)
PY
whole='r=json.load(open("'"$t"'/joined.json"))'
edit "$whole"
gate 0 "a joined record is accepted: both runs passed, signed by the one that joined" - "$joined"
grep -Eq "^A Mac run on GitHub's build: [1-9][0-9]* of [1-9][0-9]* cases ran on GitHub \(s\); [1-9][0-9]* of [1-9][0-9]* cases ran on the Mac \(lock\), on its own word\." "$t/gate.txt" && ok "(and the gate says what ran on the Mac)" || fail "the gate doesn't say what ran on the Mac"
grep -q "local runs not listed" "$t/gate.txt" && fail "a joined record says the Mac's runs aren't listed"
for wrong in 'r["ranOn"]["mac"]["cases"]-=1' 'r["ranOn"]["github"].update(cases=r["cases"]["total"]); r["ranOn"]["mac"]["cases"]=0' 'del r["ranOn"]'; do
  edit "$whole; $wrong"; gate 1 "a joined record that miscounts what ran where is refused ($wrong)" "how many of its cases ran where" "$joined"
done
edit "$whole"
gate 1 "a joined record whose Mac part isn't its branch's head is refused" "its Mac part isn't the head of tap-matrix-part/77" "$joined"'; refs[77]="d"*40'
gate 1 "... or whose branch is gone" "its Mac part isn't the head of tap-matrix-part/77" "$joined"'; refs.clear(); refs[770]="c"*40'
gate 1 "a joined record is refused with --require-attested: part of it is the Mac's word" "part of it ran on the Mac" "$joined" --require-attested
gate 1 "a joined record signed by the shards' run is refused" "no attestation of it was signed" "$joined"'; cert["runInvocationURI"]=cert["runInvocationURI"].replace("/78/","/77/")'
gate 1 "a joined record whose joining run is on another commit is refused" "its run is on" "$joined"'; joins["head_sha"]="0"*40'
gate 1 "a joined record whose joining job failed is refused" "its assemble job didn't pass" "$joined"'; joinjobs[1]["conclusion"]="failure"'
gate 1 "a joined record whose shards' run is on another commit is refused" "its shards' run is on" "$joined"'; run["head_sha"]="0"*40'
gate 1 "a joined record whose shards' run failed is refused" "its shards' run concluded 'failure'" "$joined"'; run["conclusion"]="failure"'
gate 1 "a joined record whose build failed is refused" "its build job didn't pass" "$joined"'; jobs[1]["conclusion"]="failure"'
gate 1 "a joined record with a cancelled shard is refused" "shard 2/2: its job concluded 'cancelled'" "$joined"'; jobs[3]["conclusion"]="cancelled"'
edit "$whole"'; r["ci"]["mac"]["parts"][1]["attempts"]=[{"attempt": 1, "finished": True}, {"attempt": 2, "finished": True, "repeats": 1, "why": ["gl#0 R-L: missed window (TIMING: late)"]}]'
gate 0 "a repeated part is named in the gate's summary, with its reasons" "^- the Mac's part 2: attempt 2 repeated attempt 1: gl#0 R-L: missed window (TIMING: late)" "$joined"
edit "$whole"'; r["ci"]["mac"]["otherRuns"]=[{"runId": "mac-local-1", "attempt": 1, "result": "failed", "failures": ["R-A in ga"], "methods": 1}]'
gate 1 "a failed run of the Mac's own needs a reason too" "run mac-local-1 attempt 1 at this commit: failed (R-A in ga), with no written reason" "$joined"
Y="$Y0"
unset GITHUB_REPOSITORY
if PATH="$t/bin:$PATH" python3 -I "$here/check_record.py" "$Y" --repo "$g" > "$t/gate.txt" 2>&1; then fail "a hosted record with no repository to check it against passed"; fi
grep -q "GITHUB_REPOSITORY" "$t/gate.txt" && ok "a hosted record is refused when there's no repository to check it against" || fail "no-repository reason"

# 6. The machine check, a shard's first step: a stand-in Mac whose load each minute is given.
m="$t/machine"; mkdir -p "$m/bin"
cat > "$m/bin/sleep" <<'SH'
#!/bin/bash
n=$(($(cat "$M/naps" 2>/dev/null || echo 0) + 1)); echo $n > "$M/naps"
[ "$n" != "${SLOW_LOOK:-}" ] || exec /bin/sleep 20
exit 0
SH
cat > "$m/bin/sysctl" <<'SH'
#!/bin/bash
case "$2" in
hw.ncpu) echo 3 ;;
hw.memsize) echo 7516192768 ;;
*) n=$(($(cat "$M/n" 2>/dev/null || echo 0) + 1)); echo $n > "$M/n"; set -- $LOADS; echo "{ ${!n:-300} 1 1 }" ;;
esac
SH
cat > "$m/bin/xcrun" <<'SH'
#!/bin/bash
echo "$*" >> "$M/seen"
case "$2" in
create) [ -z "${NO_SIM:-}" ] || exit 1; echo UDID-1 ;;
bootstatus) [ "${BOOT:-0}" != never ] || exec tail -f /dev/null; exit "${BOOT:-0}" ;;
delete) [ -z "${STAYS:-}" ] || exit 1 ;;
esac
SH
cat > "$m/bin/ps" <<'SH'
#!/bin/bash
[ "$*" = "-Acro pcpu=,comm=" ] || { echo "99.0 asked for more than names: $*"; exit 0; }
[ -z "${NO_PS:-}" ] || exit 7
printf '%s\n' "188.5 launchd_sim" " 40.1 Web Content" "9.0 mds_stores" "3.2 a" "1.1 b" "0.5 sixth"
SH
chmod +x "$m/bin/"*
machine() {   # machine <want exit> <label> <words> <loads, from before the boot> [VAR=value]
  rm -rf "$m/n" "$m/naps" "$m/seen" "$m/out"
  if env PATH="$m/bin:$PATH" M="$m" LOADS="$4" ImageVersion=20261216.0451 GITHUB_STEP_SUMMARY= ${5:-A=1} bash "$here/machine_check.sh" "$m/out" 5 40 ${CLOCK:-120} > "$m/log" 2>&1; then got=0; else got=$?; fi
  [ "$got" = "$1" ] && grep -q -- "$3" "$m/log" || { cat "$m/log"; fail "machine: $2 (exit $got)"; }
  ok "machine: $2"
}
# The stand-in's sleep takes no time, so the loads stay high until the boot has surely been seen.
machine 0 "one whose load settles is usable" "usable: at 40 or under twice" "5 5 200 90 40 31.5"
grep -q "simctl delete UDID-1" "$m/seen" && ! grep -q "may still be there" "$m/log" && ok "machine: ... and its Simulator is deleted" || fail "machine: its Simulator stays"
[ "$(wc -l < "$m/out/load.jsonl" | tr -d ' ')" = 6 ] && grep -q '"minute":4,"load":"31.5","booted":true,"image":"20261216.0451"' "$m/out/load.jsonl" && ok "machine: every sample is kept, with the image" || fail "machine: samples"
machine 3 "one that never settles is NOT RUN" "NOT RUN: the load didn't settle at 40 in 5 looks, [0-9.]* min (by the look: 266 400 596 300 280" "5 5 266 400 596 300 280"
grep -q "simctl delete UDID-1" "$m/seen" && ok "machine: ... and its Simulator is deleted" || fail "machine: its Simulator stays"
[ "$(grep -c "busiest: launchd_sim 188.5%, Web Content 40.1%, mds_stores 9.0%, a 3.2%, b 1.1%$" "$m/log")" = 6 ] && ! grep -q sixth "$m/log" && ok "machine: each look names the five busiest programs, by name and percent only" || { cat "$m/log"; fail "machine: the busiest programs"; }
machine 0 "a ps that fails changes nothing for one that settles" "usable: at 40 or under twice" "5 5 200 90 40 31.5" NO_PS=1
[ "$(grep -c "busiest: not read" "$m/log")" = 5 ] && ok "machine: ... and its log says so" || { cat "$m/log"; fail "machine: a failing ps isn't said"; }
machine 3 "... nor for one that never settles" "NOT RUN: the load didn't settle at 40 in 5 looks" "5 5 266 400 596 300 280" NO_PS=1
machine 0 "a check's Simulator that can't be deleted is said, and the machine stays usable" "the check's Simulator may still be there (failed or cut after 120 s: delete)" "5 5 200 90 40 31.5" STAYS=1
machine 3 "one low sample alone isn't settled" "didn't settle" "5 5 200 200 30 200 30"
machine 3 "a load that can't be read isn't a low one" "didn't settle" "5 5 ? ? ? ? ?"
machine 3 "a Simulator that doesn't boot" "didn't boot (exit 7" "5 5 20 20 20 20 20" BOOT=7
machine 3 "a Simulator that never finishes booting, at any load" "never finished booting" "5 5 20 20 20 20 20" BOOT=never
machine 3 "no Simulator can be made" "no Simulator could be made" "5 5" NO_SIM=1
machine 0 "its Simulator waits until the machine itself is calm" "usable: at 40 or under twice in a row, after 3 looks" "94 58 36 41 21 13 200 30 20"
[ "$(grep -c '"minute":0' "$m/out/load.jsonl")" = 6 ] && [ "$(grep -c "before the boot: load" "$m/log")" = 5 ] && grep -q "calm before the boot (load 13)" "$m/log" && ! grep -q "NOT CALM" "$m/log" && ok "machine: ... twice in a row, every look kept" || fail "machine: the wait before the boot"
machine 0 "one that isn't calm before the boot is tried after 10 more looks" "usable: at 40" "90 90 90 90 90 90 90 90 90 90 90 200 30 20"
[ "$(grep -c '"minute":0' "$m/out/load.jsonl")" = 11 ] && grep -q "NOT CALM before the boot, after 10 more looks (load 90): started anyway" "$m/log" && ok "machine: ... and no later, and its log says so" || fail "machine: the longest wait before the boot"
machine 0 "the last look before the boot counts too" "calm before the boot (load 20)" "90 90 90 90 90 90 90 90 90 30 20 200 30 20"
machine 3 "one that was never calm, before the boot or after it, is NOT RUN" "NOT RUN: the load didn't settle at 40" "90 90 90 90 90 90 90 90 90 90 90 200 200 200 200 200"
python3 -I - "$real/.github/workflows/tap-matrix-sim.yml" "$real/scripts/tap-matrix/machine_check.sh" <<'PY' && ok "machine: the shard runs it before its first chunk, and nothing lets it go on after a failure" || fail "machine: the workflow"
import re, sys
shard = re.search(r"\n  shard:\n(.*?)\n  assemble:\n", open(sys.argv[1]).read(), re.S).group(1)
steps = shard.split("\n      - ")
at = [i for i, s in enumerate(steps) if "machine_check.sh" in s]; first = [i for i, s in enumerate(steps) if s.startswith("name: Chunk 1\n")]
chunks = [s for s in steps if "tap-matrix-chunk" in s]
step = steps[at[0]] + "\n" if at else ""   # up to 120 minutes, the limit left at the script's own 40; Spotlight off here, never in the script (it runs on a Mac in these tests)
if 'machine_check.sh "$RUNNER_TEMP/machine" 120 40 120\n' not in step or "mdutil -a -i off" not in step or "mdutil" in open(sys.argv[2]).read() or 'limit="${3:-40}"' not in open(sys.argv[2]).read(): sys.exit(1)
sys.exit(not (len(at) == len(first) == 1 and at < first and "continue-on-error" not in shard and len(chunks) == 6 and not any("if:" in s for s in chunks)))
PY
# The clock ends a look that is still going on. A second here stands for a minute there: the limit is 5, the first look with the
# Simulator takes 20. It has to be over within a few seconds of the limit, not after the look.
t0=$(date +%s); CLOCK=0.0834; machine 3 "a look of 20 minutes doesn't outlast the clock: never calm" "NOT RUN: the load didn't settle at 40 in 0.0834 minutes by the clock, over in the middle of a look" "5 5 300" SLOW_LOOK=2; took=$(( $(date +%s) - t0 )); CLOCK=""
[ "$took" -ge 5 ] && [ "$took" -le 12 ] && grep -q "simctl delete UDID-1" "$m/seen" && ok "machine: ... well before the look's end, and its Simulator is deleted" || fail "machine: the clock's end took $took s"
machine 0 "a slow look within the clock changes nothing" "usable: at 40 or under twice" "5 5 200 90 40 31.5" SLOW_LOOK=3
grep -q '"minute":4,.*"seconds":[0-9]*}' "$m/out/load.jsonl" && grep -q "look 4, [0-9.]* min: load 31.5" "$m/log" && ok "machine: each look says its minute by the clock" || fail "machine: the clock isn't said"
# settle.sh: the same rule before each method, on the same stand-ins.
settle() {   # settle <want exit> <label> <words> <loads>
  rm -f "$m/n" "$m/naps" "$m/s.jsonl"
  if env PATH="$m/bin:$PATH" M="$m" LOADS="$4" ${5:-A=1} bash "$here/settle.sh" testX "$m/s.jsonl" 5 40 ${CLOCK:-30} > "$m/log" 2>&1; then got=0; else got=$?; fi
  [ "$got" = "$1" ] && grep -q -- "$3" "$m/log" || { cat "$m/log"; fail "settle: $2 (exit $got)"; }
  ok "settle: $2"
}
settle 0 "calm at the limit or under twice in a row" "calm after 4 looks: 500 90 40 31.5" "500 90 40 31.5"
[ "$(wc -l < "$m/s.jsonl" | tr -d ' ')" = 5 ] && grep -q '"look":4,"load":"31.5","limit":"40"' "$m/s.jsonl" && tail -1 "$m/s.jsonl" | grep -q '"method":"testX","settled":true,"looks":4' && ok "settle: every look and how it ended are kept" || fail "settle: record"
settle 3 "never calm" "NOT calm after 5 looks: 500 400 300 200 40.01" "500 400 300 200 40.01"
[ "$(grep -c "look [1-5]: load [0-9.]*; busiest: launchd_sim 188.5%, Web Content 40.1%, mds_stores 9.0%, a 3.2%, b 1.1%$" "$m/log")" = 5 ] && ! grep -q "launchd_sim" "$m/s.jsonl" && ok "settle: each look names the five busiest programs, in the log only" || { cat "$m/log"; fail "settle: the busiest programs"; }
settle 3 "a ps that fails changes nothing" "NOT calm after 5 looks: 500 400 300 200 40.01" "500 400 300 200 40.01" NO_PS=1
settle 0 "... nor for a calm one" "calm after 4 looks: 500 90 40 31.5" "500 90 40 31.5" NO_PS=1
settle 3 "never calm, for its record" "NOT calm" "500 400 300 200 40.01"
tail -1 "$m/s.jsonl" | grep -q '"settled":false,"looks":5' && ok "settle: ... and says so in its record" || fail "settle: record of a restless one"
settle 3 "one calm look alone" "NOT calm" "500 30 500 30 500"
t0=$(date +%s); CLOCK=0.0834; settle 3 "a look of 20 minutes doesn't outlast the clock: busy between tests" "NOT calm after 1 looks: 500 (0.0834 minutes by the clock were over in the middle of a look" "500 500" SLOW_LOOK=2; took=$(( $(date +%s) - t0 )); CLOCK=""
[ "$took" -ge 5 ] && [ "$took" -le 12 ] && ok "settle: ... well before the look's end" || fail "settle: the clock's end took $took s"
python3 -I - "$m/s.jsonl" <<'PY' && ok "settle: ... and its record has start, end, looks, time and each look's load" || fail "settle: the clock's record: $(cat "$m/s.jsonl")"
import json, sys
look, end = map(json.loads, open(sys.argv[1]))
sys.exit(not (look["look"] == 1 and look["load"] == "500" and "seconds" in look and end["settled"] is False and end["looks"] == 1 and end["to"] - end["from"] == end["seconds"] >= 5))
PY
if env PATH="$m/bin:$PATH" M="$m" LOADS="5 5 5 5 5 5" bash "$here/settle.sh" testX "$m/no-folder/s.jsonl" 5 > "$m/log" 2>&1; then got=0; else got=$?; fi
[ "$got" = 3 ] && grep -q "record can't be written" "$m/log" && ok "settle: a calm machine whose wait can't be recorded doesn't start the method" || fail "settle: no record (exit $got)"
settle 3 "a load that can't be read isn't calm" "NOT calm" "? ? ? ? ?"
python3 -I - "$real" <<'PY' && ok "settle: 40 looks or 30 minutes at the machine check's own limit, on GitHub's Macs only, and the plan leaves room for them in the job's time" || fail "settle: its numbers"
import re, sys
at = sys.argv[1] + "/scripts/tap-matrix/"; read = lambda f: open(f, encoding="utf-8").read()
sys.path.insert(0, at); sys.dont_write_bytecode = True
import ci_plan
settle, flow = read(at + "settle.sh"), read(sys.argv[1] + "/.github/workflows/tap-matrix-sim.yml")
shard = re.search(r"\n  shard:\n(.*?)\n  assemble:\n", flow, re.S).group(1)
limit = lambda text: re.search(r'limit="\$\{\d:-(\d+)\}"', text)[1]
assert limit(settle) == limit(read(at + "machine_check.sh")) == "40" and "sudo" not in settle
assert re.search(r'looks="\$\{3:-(\d+)\}"', settle)[1] == "40" and int(re.search(r'clock="\$\{5:-(\d+)\}"', settle)[1]) == ci_plan.SETTLE_MINUTES == 30
assert [int(x) for x in re.search(r'machine_check.sh "\$RUNNER_TEMP/machine" (\d+) (\d+) (\d+)\n', shard).groups()] == [ci_plan.CHECK_LOOKS, 40, ci_plan.CHECK_MINUTES] == [120, 40, 120]
assert int(re.search(r"timeout-minutes: (\d+)", shard)[1]) == ci_plan.JOB_MINUTES
names = ["testApp", "testAppScreens02", "testAppScreens07", "testWidgetState15"]   # GitHub's part beside the Mac's
assert ci_plan.longest_minutes(names, 4 * ci_plan.DEFAULT_SECONDS) == 120 + 10 + 10 + 30 * 4 + 40 < ci_plan.JOB_MINUTES < ci_plan.longest_minutes(names * 3, 12 * 600)
assert ci_plan.longest_minutes(["t"] * 5, 46 * 60) == 336   # the trial's longest of three parts: every wait at its longest, and it fits
assert not any('settle' in line for f in ("run.sh", "mac_parts.sh") for line in read(at + f).splitlines())
PY
echo "ci: all tests passed"
