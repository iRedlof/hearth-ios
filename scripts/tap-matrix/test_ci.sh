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
for args in "|" "|testCpWidget00,testApp" "|testProbeAcceptOnce,testApp"; do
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
sys.exit(0 if p["mac"]["methods"] == want and len(want) > len(self_tests) and sorted(c) == sorted(p["methods"]) and set(c.values()) == {1} else 1)
PY
n="$(python3 -I "$here/ci_plan.py" --sha "$sha" --shards 40 --only testApp,testDeepLinks --out "$t/plan.json" 2>/dev/null)"
[ "$n" = "[1, 2, 3, 4, 5, 6, 7, 8, 9]" ] && ok "no more shards than methods" || fail "shards beyond the methods: $n"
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
refuses "a recorded run with --only is refused (clean runs only)" "a recorded run is a clean run" -- --shards 4 --record --only testApp
refuses "a scope with no owner approval is refused" "has no owner approval" -- --shards 4 --scope no-such-scope
refuses "--only naming no method is refused" "names no method" -- --shards 4 --only testNoSuchMethod
refuses "a Mac part on a surface that doesn't exist is refused" "names no surface" -- --shards 4 --mac-surfaces cp-lokc
refuses "a short sha is refused" "full 40-hex" -- --shards 4 --sha abc
refuses "zero shards are refused" "must be 1.." -- --shards 0

# 2. A shard, in chunks, on stand-ins for the Simulator and the products (the real script, in a throwaway repo).
r="$t/repo"; mkdir -p "$r/docs/tap-matrix" "$r/scripts/tap-matrix"
cp "$here/record.py" "$here/symptoms.py" "$here/tile_times.py" "$here/ci_assemble.py" "$here/ci_plan.py" "$here/ci_part.py" "$here/release_xcode.py" "$here/ci_shard.sh" \
   "$here/publish_part.sh" "$here/build_identity.py" "$r/scripts/tap-matrix/"
cat > "$r/scripts/tap-matrix/sim_session.sh" <<'SH'
#!/bin/bash
# What the shard asked for, in $SEEN; mB finds something, $DROP is stopped half way.
echo "$*" >> "$SEEN"; w="$TAPMATRIX_WORK"
case "$1" in
setup) echo "iOS 27.0 (24A434)" > "$w/runtime-build" ;;
method) [ "$2" != "${DROP:-}" ] || kill -TERM "$PPID"; [ "$2" != "${DROP:-}" ] || exit 1
  rc=0; [ "$2" != mB ] || rc=65
  echo "{\"method\": \"$2\", \"rc\": $rc, \"watchdog\": false, \"stored\": 1, \"faults\": 0}" >> "$w/methods.jsonl"; exit $((rc > 0)) ;;
esac
SH
echo 'print("Xcode 27.3 Build version 27C47, CoreSimulator 1")' > "$r/scripts/tap-matrix/toolchain.py"
cd "$r"; git init -q; git config user.email t@e; git config user.name t
echo '{"rows":[{"id":"R-A","flag":"OK"},{"id":"R-B","flag":"OK"},{"id":"R-C","flag":"OK"},{"id":"R-L","flag":"OK"}]}' > docs/tap-matrix/intent-table.json
mkdir -p .github/workflows; cp "$real/docs/tap-matrix/release-xcode.json" docs/tap-matrix/; cp "$real/.github/workflows/ios-release.yml" .github/workflows/; unset GITHUB_WORKFLOW_REF
echo table > docs/tap-matrix/intent-table.md; echo '{"rows":{}}' > docs/tap-matrix/known-failing.json; echo '{}' > docs/tap-matrix/scopes.json
cat > docs/tap-matrix/cases.json <<'J'
{"groups":[{"id":"ga","surface":"s","method":"mA","discover":{"rules":[{"row":"R-A"}]},"cases":[{"id":"ga#0","row":"R-A"}]},
 {"id":"gb","surface":"s","method":"mB","cases":[{"id":"gb#0","row":"R-B"}]},
 {"id":"gc","surface":"s","method":"mC","cases":[{"id":"gc#0","row":"R-C"}]},
 {"id":"gl","surface":"lock","method":"mL","cases":[{"id":"gl#0","row":"R-L"}]}],"notAutomated":{}}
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
export SEEN="$t/seen"
chunks_() { local c; for c in 1 2 3; do bash scripts/tap-matrix/ci_shard.sh chunk $c 3 "$t/plan.json" 1 "$t/dd" "$t/identity" "$t/s1" > "$t/chunk.txt" 2>&1 || return 1; done; }
finished() { python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["finished"], p["done"], p["part"], p["runtime"])' "$t/s1/part.json"; }
shards=1; plan_; : > "$SEEN"; rm -rf "$t/s1"
chunks_ || { cat "$t/chunk.txt"; fail "a shard with a red tap failed its job: it would be run again"; }
[ "$(finished)" = "True 11 1 iOS 27.0 (24A434)" ] && ok "a shard that ran is finished and passes its job, a red tap in it or not" || fail "the finished shard: $(finished)"
[ "$(grep '^method' "$SEEN" | sort | uniq -c | awk '$1 != 1' | wc -l | tr -d ' ') $(grep -c '^method' "$SEEN") $(grep -c '^setup' "$SEEN")" = "0 11 1" ] \
  && ok "each method runs once over the chunks, on one Simulator" || fail "the chunks: $(cat "$SEEN")"
rm -rf "$t/s1"
if DROP=mC chunks_; then fail "a shard stopped half way passed its job"; fi
[ "$(finished | cut -d' ' -f1)" = False ] && [ -s "$t/s1/methods.jsonl" ] && ok "a stopped shard fails its job, says it isn't finished, and keeps what it had done" || fail "the stopped shard: $(finished)"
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
    up["mac-a1"] = upload("mac", plan["mac"]["methods"], "mac")
def again(name):
    base, rest = name.split("-a1"); new = f"{base}-a2{rest}"
    up[new] = copy.deepcopy(up[name]); up[new]["part"]["attempt"] = 2
    return up[new]
def stop(name, keep=0):
    u = up[name]; u["part"]["finished"] = False; u["methods"] = u["methods"][:keep]; u["part"]["done"] = keep
    u["results"] = [r for r in u["results"] if r["method"] in {m["method"] for m in u["methods"]}]
    return u
one, two = "shard-1-a1-c6", "shard-2-a1-c6"
jobs = [{"name": "plan", "id": 1, "conclusion": "success"}, {"name": "build", "id": 2, "conclusion": "success"}] + \
       [{"name": f"shard {s['index']}/{plan['shardCount']}", "id": 10 + s["index"], "conclusion": "success"} for s in plan["shards"]] + \
       [{"name": "assemble", "id": 99, "conclusion": None}]
exec(variant)
for name, v in up.items():
    d = f"{t}/parts/{name}"; os.makedirs(d)
    if v.get("part") is not None:
        json.dump(v["part"], open(f"{d}/part.json", "w"))
    for f in ("results", "methods"):   # None: the file isn't there; text: as it is
        if v[f] is not None:
            open(f"{d}/{f}.jsonl", "w").write(v[f] if isinstance(v[f], str) else "".join(json.dumps(x) + "\n" for x in v[f]))
    for m, text in v.get("runner", {}).items():
        os.makedirs(f"{d}/work", exist_ok=True); open(f"{d}/work/runner-{m}.jsonl", "w").write(text)
json.dump(jobs, open(f"{t}/jobs.json", "w"))
PY
}
toolchain="Xcode 27.0 Build version 27A266a, CoreSimulator 1"; mac_commit="$(printf 'c%.0s' $(seq 1 40))"
assemble() {   # prints the record's result (and writes $t/rec.json)
  rm -rf "$t/out" "$t/rec.json"
  python3 -I scripts/tap-matrix/ci_assemble.py --plan "$t/plan.json" --build "$t/build.json" --build-toolchain "$toolchain" --parts "$t/parts" \
    --jobs "$t/jobs.json" --run-id 77 --run-attempt 1 --by-run "$by_run" ${by_run:+--by-attempt 1} --mac-commit "$mac_commit" --repository o/r --tree "$T" --out "$t/out" > "$t/assemble.txt"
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
case_ failed "the Mac's part missing" "the Mac's part: no finished attempt" 'del up["mac-a1"]'
case_ failed "the Mac's part finished twice" "a finished part is never run again" 'again("mac-a1")'
case_ passed "the Mac's part stopped and then finished counts" - 'again("mac-a1"); stop("mac-a1", 2)'
case_ failed "the Mac's part on another iOS build" "different Xcodes, iOS builds or devices" 'up["mac-a1"]["part"]["runtime"]="iOS 27.1 (24A94425)"'
case_ failed "the Mac's part on a build of its own" "tested other products" 'up["mac-a1"]["part"]["build"]=dict(build, widgets="d"*64)'
case_ failed "the Mac's part at another commit" "sha is" 'up["mac-a1"]["part"]["sha"]="0"*40'
release="$toolchain"
toolchain="Xcode 27.3 Build version 27C47, CoreSimulator 1"; case_ failed "products built by another Xcode than the release's" "the release is built with 27A266a" ""
toolchain="none"; case_ failed "products built by an unknown Xcode" "the release is built with 27A266a" ""
toolchain="$release"; mac_commit=""; case_ failed "a Mac part from no commit" "names no commit" ""
mac_commit="$(printf 'c%.0s' $(seq 1 40))"; part_of_mac=""; plan_; by_run=""
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 2 --only mA --out "$t/plan.json" >/dev/null 2>&1
fixture ""; [ "$(assemble)" = failed ] && grep -q '"clean": false' "$t/out/mode.json" && ok "a debug run (--only) is never clean" || fail "a --only run's mode is clean"
plan_

# The Mac's part, handed over: every attempt, those three files, and nothing that names a path of the Mac.
root="$t/evidence/${S:0:10}/part-77"; mkdir -p "$root/attempt-1/logs" "$root/attempt-2"; echo log > "$root/attempt-1/logs/x.log"
for n in 1 2; do for f in part.json results.jsonl methods.jsonl; do echo "{\"n\": $n}" > "$root/attempt-$n/$f"; done; done; rm "$root/attempt-1/methods.jsonl"
before="$(git status --porcelain)"
c="$(TAPMATRIX_PARTS_ROOT="$t/evidence" bash scripts/tap-matrix/publish_part.sh 77 --dry-run | tail -1)"
[ "$(git ls-tree -r --name-only "$c" | tr '\n' ' ')" = "mac-a1/part.json mac-a1/results.jsonl mac-a2/methods.jsonl mac-a2/part.json mac-a2/results.jsonl " ] \
  && [ -z "$(git log -1 --format=%P "$c")" ] && [ "$(git status --porcelain)" = "$before" ] && ok "the Mac's part goes out with every attempt, its three files, and no history" || fail "the published part: $(git ls-tree -r --name-only "$c")"
echo '{"detail": "/Users/someone/x"}' > "$root/attempt-2/results.jsonl"
if TAPMATRIX_PARTS_ROOT="$t/evidence" bash scripts/tap-matrix/publish_part.sh 77 --dry-run > "$t/pub.txt" 2>&1; then fail "a part with a path of this Mac was published"; fi
grep -q "names a path of this Mac" "$t/pub.txt" && ok "a part that names a path of this Mac isn't published" || fail "the path: $(cat "$t/pub.txt")"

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
import json, sys
d, X, variant = sys.argv[1:4]
cert = {"sourceRepositoryDigest": X, "buildSignerDigest": X, "runnerEnvironment": "github-hosted",
        "runInvocationURI": "https://github.com/o/r/actions/runs/77/attempts/1",
        "buildSignerURI": "https://github.com/o/r/.github/workflows/tap-matrix-sim.yml@refs/heads/main"}
run = {"head_sha": X, "path": ".github/workflows/tap-matrix-sim.yml", "conclusion": "success"}
jobs = [{"name": n, "id": i, "conclusion": "success"} for n, i in
        (("plan", 1), ("build", 2), ("shard 1/2", 11), ("shard 2/2", 12), ("assemble", 99))]
joins, joinjobs = None, [{"name": n, "id": i, "conclusion": c} for n, i, c in (("plan", 201, "skipped"), ("assemble", 299, "success"))]
exec(variant)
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
edit 'r["ci"]["runId"]="78"'; gate 1 "a record naming another run is refused" "can't be read from GitHub" ""
edit 'r["ci"]["shardsRunId"]="79"'; gate 1 "a record whose shards are of a run that isn't there is refused" "its shards' run 79 attempt 1 can't be read" ""
edit 'r["ci"]["shardCount"]=1; r["ci"]["shards"]=r["ci"]["shards"][:1]'; gate 1 "a record hiding a shard is refused" "shard 2/2" ""
edit 'r["ci"]["shards"][1]["conclusion"]="failure"'; gate 1 "a record saying a shard failed is refused" "the record says its job concluded 'failure'" ""
edit 'r["ci"]["repository"]="x/y"'; gate 1 "a record from another repository is refused" "its run is in" ""
edit 'r["mode"]["runner"]="mac"'; gate 1 "a hosted record whose mode doesn't name the hosted runner is refused" "doesn't name the hosted runner" ""
edit 'r.pop("ci"); r["runner"]="scripts/tap-matrix/run.sh"; r["mode"].pop("runner")'
gate 0 "(control) a Mac record is still accepted without --require-attested (the fallback)" - ""
gate 1 "a Mac record is refused with --require-attested" "attested records are required" "" --require-attested
edit 'r.pop("ci")'; gate 1 "a hosted runner's record with its ci block removed is refused" "names no hosted run" ""
# A record with a Mac part, signed by the run that joined it (78), over the shards of another (77).
joined='joins=dict(run); cert["runInvocationURI"]=cert["runInvocationURI"].replace("/77/","/78/"); jobs[4]["conclusion"]="skipped"'
python3 -I - "$t/rec-joined.json" "$X" "$XT" "$t/joined.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); r["sha"] = r["build"]["builtFrom"] = sys.argv[2]; r["build"]["tree"] = r["build"]["treeAtSha"] = sys.argv[3]
json.dump(r, open(sys.argv[4], "w"), sort_keys=True)
PY
whole='r=json.load(open("'"$t"'/joined.json"))'
edit "$whole"
gate 0 "a joined record is accepted: both runs passed, signed by the one that joined" - "$joined"
grep -q "methods on the Mac (its own word, not attested)" "$t/gate.txt" && ok "(and the gate says what ran on the Mac)" || fail "the gate doesn't say what ran on the Mac"
gate 1 "a joined record is refused with --require-attested: part of it is the Mac's word" "part of it ran on the Mac" "$joined" --require-attested
gate 1 "a joined record signed by the shards' run is refused" "no attestation of it was signed" "$joined"'; cert["runInvocationURI"]=cert["runInvocationURI"].replace("/78/","/77/")'
gate 1 "a joined record whose joining run is on another commit is refused" "its run is on" "$joined"'; joins["head_sha"]="0"*40'
gate 1 "a joined record whose joining job failed is refused" "its assemble job didn't pass" "$joined"'; joinjobs[1]["conclusion"]="failure"'
gate 1 "a joined record whose shards' run is on another commit is refused" "its shards' run is on" "$joined"'; run["head_sha"]="0"*40'
gate 1 "a joined record whose shards' run failed is refused" "its shards' run concluded 'failure'" "$joined"'; run["conclusion"]="failure"'
gate 1 "a joined record whose build failed is refused" "its build job didn't pass" "$joined"'; jobs[1]["conclusion"]="failure"'
gate 1 "a joined record with a cancelled shard is refused" "shard 2/2: its job concluded 'cancelled'" "$joined"'; jobs[3]["conclusion"]="cancelled"'
Y="$Y0"
unset GITHUB_REPOSITORY
if PATH="$t/bin:$PATH" python3 -I "$here/check_record.py" "$Y" --repo "$g" > "$t/gate.txt" 2>&1; then fail "a hosted record with no repository to check it against passed"; fi
grep -q "GITHUB_REPOSITORY" "$t/gate.txt" && ok "a hosted record is refused when there's no repository to check it against" || fail "no-repository reason"
echo "ci: all tests passed"
