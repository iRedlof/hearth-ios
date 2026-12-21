#!/bin/bash
# The hosted, sharded run's own tests (tap-matrix-sim.yml): the plan, the shards' merge and the gate's
# check of a hosted record against GitHub. Linux and macOS; standard tools and python3 only.
# - ci_plan.py picks exactly run.sh's methods (its own selection, extracted from run.sh, run on the
#   real cases.json and scopes.json), puts each in exactly one shard, and refuses an unclean gating run;
# - ci_assemble.py + record.py: a complete run passes; a failed, missing, extra or inconsistent shard,
#   a method reported twice or by the wrong shard, a case answered in two shards, or an override fails;
# - check_record.py with a stand-in `gh`: a hosted record passes only with its attestation (commit,
#   run, attempt, hosted runner) and a successful run whose shard jobs match; --require-attested
#   refuses a Mac record. Each refusal is checked for its own reason.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; real="$(cd "$here/../.." && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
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
for args in "|" "cp-surfaces|" "|testCpWidget00,testApp" "cp-surfaces|testCpWidget00,testApp,testDeepLinks"; do
  scope="${args%%|*}"; only="${args#*|}"
  # run.sh runs the self-tests first, then its selection.
  want="$(printf '%s\n' testSelfResolver testSelfLockJudge testSelfCardJudge testSelfStubLog testSelfScreenText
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
ok "the plan runs exactly run.sh's methods (full, scoped, --only, both), each once, in exactly one shard"
n="$(python3 -I "$here/ci_plan.py" --sha "$sha" --shards 40 --only testApp,testDeepLinks --out "$t/plan.json" 2>/dev/null)"
[ "$n" = "[1, 2, 3, 4, 5, 6, 7]" ] && ok "no more shards than methods" || fail "shards beyond the methods: $n"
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
refuses "a short sha is refused" "full 40-hex" -- --shards 4 --sha abc
refuses "zero shards are refused" "must be 1.." -- --shards 0

# 2. The merge: a throwaway repo (record.py reads docs/tap-matrix from its own repo).
r="$t/repo"; mkdir -p "$r/docs/tap-matrix" "$r/scripts/tap-matrix"
cp "$here/record.py" "$here/ci_assemble.py" "$here/ci_plan.py" "$r/scripts/tap-matrix/"
cd "$r"; git init -q; git config user.email t@e; git config user.name t
echo '{"rows":[{"id":"R-A","flag":"OK"},{"id":"R-B","flag":"OK"},{"id":"R-C","flag":"OK"}]}' > docs/tap-matrix/intent-table.json
echo table > docs/tap-matrix/intent-table.md; echo '{"rows":{}}' > docs/tap-matrix/known-failing.json; echo '{}' > docs/tap-matrix/scopes.json
cat > docs/tap-matrix/cases.json <<'J'
{"groups":[{"id":"ga","surface":"s","method":"mA","discover":{"rules":[{"row":"R-A"}]},"cases":[{"id":"ga#0","row":"R-A"}]},
 {"id":"gb","surface":"s","method":"mB","cases":[{"id":"gb#0","row":"R-B"}]},
 {"id":"gc","surface":"s","method":"mC","cases":[{"id":"gc#0","row":"R-C"}]}],"notAutomated":{}}
J
git add -A; git commit -qm base; S="$(git rev-parse HEAD)"; T="$(git rev-parse "$S^{tree}")"
H="$(printf 'a%.0s' $(seq 1 64))"
echo '{"anchors":1,"unmapped":0,"stagesCovered":1,"problems":[]}' > "$t/cov.json"
printf '{"builtFrom":"%s","tree":"%s","app":"%s","widgets":"%s","testBundle":"%s"}' "$S" "$T" "$H" "$H" "$H" > "$t/build.json"
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 2 --record --out "$t/plan.json" >/dev/null 2>&1
SELF="$(python3 -I -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["selfTests"]))' "$t/plan.json")"
# fixture <variant>: two shards' artifacts and the run's jobs, as the workflow downloads them; the
# variant (python on `sh`, a dict of shard k -> {"shard","results","methods"}, and `jobs`) breaks one thing.
fixture() {
  rm -rf "$t/shards"; mkdir -p "$t/shards"
  python3 -I - "$t" "$S" "$T" "$SELF" "${1:-}" <<'PY'
import json, os, sys
t, S, T, self_tests, variant = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4].split(), sys.argv[5]
plan, build = json.load(open(f"{t}/plan.json")), json.load(open(f"{t}/build.json"))
case = {"mA": [{"group": "ga", "case": "ga#0", "row": "R-A", "target": "a", "result": "passed"},
               {"group": "ga", "row": "DISCOVERY", "target": "labels", "result": "passed"}],
        "mB": [{"group": "gb", "case": "gb#0", "row": "R-B", "target": "b", "result": "passed"}],
        "mC": [{"group": "gc", "case": "gc#0", "row": "R-C", "target": "c", "result": "passed"}]}
sh = {}
for s in plan["shards"]:
    k, ms = s["index"], s["methods"]
    sh[k] = {"shard": {"index": k, "shardCount": plan["shardCount"], "sha": S, "tree": T, "runId": "77", "runAttempt": "1",
                       "methods": ms, "build": build, "xcode": "Xcode 27.0", "runtime": "iOS-27-3", "device": "iPhone 17 Pro",
                       "overrides": "", "treeCleanAfter": True, "startedAt": "2026-12-21T00:00:00Z", "endedAt": "2026-12-21T00:20:00Z"},
             "results": [r for m in s["methods"] for r in case.get(m, [])],
             "methods": [{"method": m, "rc": 0, "watchdog": False} for m in ms]}
jobs = [{"name": "plan", "id": 1, "conclusion": "success"}, {"name": "build", "id": 2, "conclusion": "success"}] + \
       [{"name": f"shard {k}/{plan['shardCount']}", "id": 10 + k, "conclusion": "success"} for k in sh] + \
       [{"name": "assemble", "id": 99, "conclusion": None}]
exec(variant)
for k, v in sh.items():
    d = f"{t}/shards/shard-{k}"; os.makedirs(d)
    if v.get("shard") is not None:
        json.dump(v["shard"], open(f"{d}/shard.json", "w"))
    open(f"{d}/results.jsonl", "w").write("".join(json.dumps(x) + "\n" for x in v["results"]))
    open(f"{d}/methods.jsonl", "w").write("".join(json.dumps(x) + "\n" for x in v["methods"]))
json.dump(jobs, open(f"{t}/jobs.json", "w"))
PY
}
assemble() {   # prints the record's result (and writes $t/rec.json)
  rm -rf "$t/out" "$t/rec.json"
  python3 -I scripts/tap-matrix/ci_assemble.py --plan "$t/plan.json" --build "$t/build.json" --shards "$t/shards" --jobs "$t/jobs.json" \
    --run-id 77 --run-attempt 1 --repository o/r --tree "$T" --out "$t/out" > "$t/assemble.txt"
  python3 -I scripts/tap-matrix/record.py --sha "$S" --results "$t/out/results.jsonl" --coverage "$t/cov.json" --out "$t/rec.json" \
    --build "$t/build.json" --mode "$t/out/mode.json" --methods "$t/out/methods.jsonl" --expected-methods "$t/out/expected-methods.txt" \
    --ci "$t/out/ci.json" --runner "github-actions:.github/workflows/tap-matrix-sim.yml" > /dev/null
  python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' "$t/rec.json"
}
case_() {   # case_ <want> <label> <reason|-> <variant>
  fixture "$4"; got="$(assemble)"
  [ "$got" = "$1" ] || fail "$2 (record $got, wanted $1)"
  [ "$3" = - ] || grep -q -- "$3" "$t/rec.json" || fail "$2: $1, but not for '$3'"
  ok "$2"
}
case_ passed "a complete sharded run passes" - ""
python3 -I - "$t/rec.json" <<'PY' && ok "the record names the run, attempt, shard count and each shard's job" || fail "the record's ci block"
import json, sys
c = json.load(open(sys.argv[1]))["ci"]
sys.exit(0 if c["runId"] == "77" and c["runAttempt"] == "1" and c["shardCount"] == 2 and
         [(s["index"], s["jobId"], s["conclusion"]) for s in c["shards"]] == [(1, 11, "success"), (2, 12, "success")] else 1)
PY
case_ failed "a shard whose job failed fails the record" "its job concluded 'failure'" 'jobs[2]["conclusion"]="failure"'
case_ failed "a cancelled shard fails the record" "its job concluded 'cancelled'" 'jobs[3]["conclusion"]="cancelled"'
case_ failed "a shard with no artifact fails the record" "no results uploaded" 'sh[2]["shard"]=None; sh[2]["results"]=[]; sh[2]["methods"]=[]'
case_ failed "a shard job missing from the run fails the record" "0 jobs in this run attempt" 'del jobs[3]'
case_ failed "a shard job the plan didn't make fails the record" "shard jobs the plan didn't make" 'jobs.append({"name":"shard 3/2","id":13,"conclusion":"success"})'
case_ failed "a failed build job fails the record" "the build job didn't pass" 'jobs[1]["conclusion"]="failure"'
case_ failed "a shard on other products fails the record" "build is" 'sh[1]["shard"]["build"]=dict(build, app="b"*64)'
case_ failed "a shard at another commit fails the record" "sha is" 'sh[2]["shard"]["sha"]="0"*40'
case_ failed "a shard from another run attempt fails the record" "runAttempt is" 'sh[2]["shard"]["runAttempt"]="2"'
case_ failed "a shard that ran other methods fails the record" "methods is" 'sh[1]["shard"]["methods"]=sh[1]["shard"]["methods"][:-1]'
case_ failed "a shard whose tree changed during the run fails the record" "treeCleanAfter is" 'sh[1]["shard"]["treeCleanAfter"]=False'
case_ failed "a shard with an override env fails the record" "overrides is" 'sh[1]["shard"]["overrides"]="STUB_DELAY"'
grep -q '"clean": false' "$t/out/mode.json" && ok "(and its run mode isn't clean)" || fail "an override left the mode clean"
case_ failed "shards on different runtimes fail the record" "different Xcodes, runtimes or devices" 'sh[2]["shard"]["runtime"]="iOS-27-0"'
case_ failed "a method reported by a shard it wasn't given fails the record" "which the plan gave to shard" \
  'm=sh[2]["methods"][-1]; sh[1]["methods"].append(m); sh[2]["methods"].remove(m)'
case_ failed "a method with two exit statuses fails the record" "more than one exit status" 'sh[1]["methods"].append(sh[1]["methods"][-1])'
case_ failed "a self-test with no exit status fails the record" "no exit status: it crashed" \
  'for v in sh.values(): v["methods"]=[x for x in v["methods"] if x["method"]!="testSelfResolver"]'
case_ failed "a failing self-test fails the record" "xcodebuild exit 65" \
  'for v in sh.values(): v["methods"]=[dict(x, rc=65) if x["method"]=="testSelfLockJudge" else x for x in v["methods"]]'
case_ failed "a case answered in two shards fails the record (exactly once over the union)" "2 results for this case" \
  'sh[2]["results"].append(sh[1]["results"][0])'
case_ failed "a discovering group with no DISCOVERY result fails the record" "discovery never read this card" \
  'sh[1]["results"]=[x for x in sh[1]["results"] if x["row"]!="DISCOVERY"]; sh[2]["results"]=[x for x in sh[2]["results"] if x["row"]!="DISCOVERY"]'
case_ failed "a planned method with no exit status fails the record" "no exit status: it crashed" \
  'sh[2]["methods"]=[x for x in sh[2]["methods"] if x["method"] not in ("mA","mB","mC")]'
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 2 --only mA --out "$t/plan.json" >/dev/null 2>&1
case_ failed "a debug run (--only) is never clean" "" ""
grep -q '"clean": false' "$t/out/mode.json" && ok "(its run mode says so)" || fail "a --only run's mode is clean"
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 2 --record --out "$t/plan.json" >/dev/null 2>&1

# 3. The gate: a hosted record, committed, checked against a stand-in GitHub (`gh` on PATH).
fixture ""; assemble >/dev/null
g="$t/gate"; mkdir -p "$g/docs/tap-matrix" "$g/releases/ios" "$t/bin"
cd "$g"; git init -q; git config user.email t@e; git config user.name t
cp -R "$r/docs" . ; echo code > app.swift; git add -A; git commit -qm base; X="$(git rev-parse HEAD)"; XT="$(git rev-parse "$X^{tree}")"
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
  *"/jobs --jq .jobs[]") cat "$GH_FAKE/jobs.jsonl" ;;
  "api repos/o/r/actions/runs/77/attempts/1") cat "$GH_FAKE/run.json" ;;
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
exec(variant)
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
edit 'r["ci"]["shardCount"]=1; r["ci"]["shards"]=r["ci"]["shards"][:1]'; gate 1 "a record hiding a shard is refused" "shard 2/2" ""
edit 'r["ci"]["shards"][1]["conclusion"]="failure"'; gate 1 "a record saying a shard failed is refused" "the record says its job concluded 'failure'" ""
edit 'r["ci"]["repository"]="x/y"'; gate 1 "a record from another repository is refused" "its run is in" ""
edit 'r["mode"]["runner"]="mac"'; gate 1 "a hosted record whose mode doesn't name the hosted runner is refused" "doesn't name the hosted runner" ""
edit 'r.pop("ci"); r["runner"]="scripts/tap-matrix/run.sh"; r["mode"].pop("runner")'
gate 0 "(control) a Mac record is still accepted without --require-attested (the fallback)" - ""
gate 1 "a Mac record is refused with --require-attested" "attested records are required" "" --require-attested
edit 'r.pop("ci")'; gate 1 "a hosted runner's record with its ci block removed is refused" "names no hosted run" ""
Y="$Y0"
unset GITHUB_REPOSITORY
if PATH="$t/bin:$PATH" python3 -I "$here/check_record.py" "$Y" --repo "$g" > "$t/gate.txt" 2>&1; then fail "a hosted record with no repository to check it against passed"; fi
grep -q "GITHUB_REPOSITORY" "$t/gate.txt" && ok "a hosted record is refused when there's no repository to check it against" || fail "no-repository reason"
echo "ci: all tests passed"
