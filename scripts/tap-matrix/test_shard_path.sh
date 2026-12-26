#!/bin/bash
# One shard's whole way, from the set-up to the last upload, with the real ci_shard.sh, sim_session.sh, stub_server.py, stop_rule.py and
# method_results.py together. Only Apple's tools, the wait for a calm machine and the pauses are stand-ins. (test_ci.sh has a stand-in for the session,
# which wrote the stub's log itself; so it couldn't see that a part whose first chunk is one self-test has no log yet: GitHub, 2026-12-25.)
# What each step reads must be there when nothing was asked of the home yet; and what can't be read later still stops the shard.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; real="$(cd "$here/../.." && pwd)"; t="$(cd "$(mktemp -d)" && pwd -P)"
unset TAPMATRIX_ONLY_CASES TAPMATRIX_TRIAL TAPMATRIX_ONLY GITHUB_RUN_ID GITHUB_RUN_ATTEMPT; export GITHUB_ACTIONS=true
stub_gone() { local p; for p in "$t"/*/work/stub.pid; do [ ! -s "$p" ] || kill "$(cat "$p")" 2>/dev/null; done; }
trap 'stub_gone; rm -rf "$t"' EXIT
ok() { echo "ok   $1"; }; fail() { echo "FAIL $1"; exit 1; }
r="$t/repo"; mkdir -p "$r/scripts/tap-matrix" "$r/docs/tap-matrix" "$t/bin" "$t/play/group" "$t/play/container/Documents/tap-matrix/stages"; export PLAY="$t/play"
cp "$here"/*.py "$here"/*.sh "$r/scripts/tap-matrix/"
cp "$real/.gitignore" "$r/" || fail "no .gitignore"   # as on GitHub: what python compiles beside its files doesn't make the checkout unclean
echo 'print("Xcode 27.3 Build version 27C47, CoreSimulator 1")' > "$r/scripts/tap-matrix/toolchain.py"
printf '#!/bin/bash\necho "{\\"method\\": \\"$1\\", \\"settled\\": true, \\"looks\\": 2, \\"seconds\\": 0}" >> "$2"\n' > "$r/scripts/tap-matrix/settle.sh"
cat > "$r/docs/tap-matrix/cases.json" <<'J'
{"groups":[{"id":"ga","surface":"s","method":"mA","seed":{},"cases":[{"id":"ga#0","row":"R-A","target":{"kind":"flow","steps":[]},"expect":{"outcome":"sends","service":"cover.close_cover"}}]},
 {"id":"gb","surface":"s","method":"mB","seed":{},"cases":[{"id":"gb#0","row":"R-B","target":{"kind":"flow","steps":[]},"expect":{"outcome":"sends","service":"cover.close_cover"}}]}],"notAutomated":{}}
J
echo '{}' > "$r/docs/tap-matrix/scopes.json"; echo '{"seconds": {}}' > "$r/docs/tap-matrix/shard-weights.json"
echo '{}' > "$PLAY/container/Documents/tap-matrix/ha.json"; echo '{"now": "2026-12-25T12:00:00Z", "phone": {"state": {}}}' > "$PLAY/container/Documents/tap-matrix/stages/B-idle.json"
cat > "$t/bin/xcrun" <<'X'
#!/bin/bash
# A Simulator that boots, stops and keeps an app: $PLAY/state is what it is.
[ "$1" = simctl ] || exit 0; id=11111111-1111-4111-8111-111111111111
case "$2 ${3:-}" in
"list runtimes") echo '{"runtimes":[{"platform":"iOS","isAvailable":true,"version":"27.0","buildversion":"24A434","identifier":"R","supportedDeviceTypes":[{"name":"iPhone 17 Pro"}]}]}' ;;
"list devices") printf '{"devices":{"R":[{"udid":"%s","name":"tapmatrix-%s","state":"%s"}]}}\n' "$id" "$TAPMATRIX_RUN" "$(cat "$PLAY/state")" ;;
"create "*) echo "$id"; echo Shutdown > "$PLAY/state" ;;
"boot "*) echo Booted > "$PLAY/state" ;;
"shutdown "*) echo Shutdown > "$PLAY/state" ;;
"get_app_container "*) [ "$5" = data ] && echo "$PLAY/container" || printf 'group.com.rohit.hearth\t%s\n' "$PLAY/group" ;;
"listapps "*) echo '{}' ;;
esac
exit 0
X
cat > "$t/bin/xcodebuild" <<'X'
#!/bin/bash
# A test method: a self-test asks the home nothing, mA and mB each send one Close through the real stub. $LOSE, $KILL, $WRONG name the method after which
# the stub's log is gone, the stub is dead, or an unlock was sent. Each names the home's own door (stop_rule.py: another one stops the run).
for a in "$@"; do case "$a" in HearthTapMatrixTests/*) m="${a##*/}" ;; esac; done; echo "$m" >> "$PLAY/ran"
post() { curl -sf --max-time 20 --cacert "$TAPMATRIX_WORK/certs/ca.pem" -X POST -H 'Content-Type: application/json' -H 'Authorization: Bearer x' -d "{\"entity_id\": \"$2\"}" "$TEST_RUNNER_TAPMATRIX_STUB/api/services/$1" > /dev/null || echo "the stub took no $1"; }
case "$m" in testSelf*) ;; *)
  post cover/close_cover cover.garage_door
  one="{\"n\": 1, \"group\": \"g$(tr AB ab <<< "${m#m}")\", \"case\": \"g$(tr AB ab <<< "${m#m}")#0\", \"row\": \"R-${m#m}\", \"target\": \"flow\", \"result\": \"passed\", \"detail\": \"\"}"
  echo "$one" > "$TEST_RUNNER_TAPMATRIX_RESULTS"; echo "x TAPMATRIX-RESULT $one"; echo "x TAPMATRIX-END {\"method\": \"$m\", \"count\": 1, \"failed\": 0, \"unexpected\": 0, \"launches\": 1}" ;;
esac
[ "$m" != "${WRONG:-}" ] || post lock/unlock lock.front_door
[ "$m" != "${LOSE:-}" ] || rm -f "$(cat "$TAPMATRIX_WORK/stub.log-path")"
[ "$m" != "${KILL:-}" ] || { kill -9 "$(cat "$TAPMATRIX_WORK/stub.pid")"; /bin/sleep 0.5; }
echo "Test Suite 'Selected tests' passed at now"
X
printf '#!/bin/bash\n/bin/sleep 0.05\n' > "$t/bin/sleep"; printf '#!/bin/bash\n' > "$t/bin/sync"; printf '#!/bin/bash\necho "{}"\n' > "$t/bin/plutil"; chmod +x "$t/bin"/*; export PATH="$t/bin:$PATH"
cd "$r" || exit 1; git init -q; git config user.email t@e; git config user.name t; git add -A; git commit -qm base; S="$(git rev-parse HEAD)"; T="$(git rev-parse "$S^{tree}")"
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 1 --out "$t/plan.json" > /dev/null 2>&1 || fail "no plan"
all="$(python3 -I scripts/tap-matrix/ci_part.py methods --plan "$t/plan.json" --part 1 | tr '\n' ' ')"; n="$(wc -w <<< "$all" | tr -d ' ')"   # a chunk for each method: the first is one self-test
[ "$(cut -d' ' -f1-2 <<< "$all" | tr ' ' '\n' | grep -c '^testSelf')" = 2 ] && [ "$(wc -w <<< "$all" | tr -d ' ')" -ge 4 ] || fail "the first two methods aren't self-tests: $all"
p="$t/dd/Build/Products"; d="$p/Debug-iphonesimulator"; mkdir -p "$d/Hearth.app/PlugIns/HearthWidgets.appex" "$d/HearthTapMatrixTests.xctest" "$t/identity"
echo app > "$d/Hearth.app/Hearth"; echo widgets > "$d/Hearth.app/PlugIns/HearthWidgets.appex/HearthWidgets"; echo tests > "$d/HearthTapMatrixTests.xctest/HearthTapMatrixTests"
touch "$p/HearthTapMatrix_x.xctestrun"; printf '{"sha":"%s","tree":"%s"}\n' "$S" "$T" > "$t/dd/tapmatrix-built-from.json"
python3 -I scripts/tap-matrix/build_identity.py --dd "$t/dd" --out "$t/identity/build.json" > /dev/null || fail "no identity"
shard() { bash scripts/tap-matrix/ci_shard.sh "$1" "$2" "$n" "$t/plan.json" 1 "$t/dd" "$t/identity" "$out" > "$out.$1$2.txt" 2>&1; }
way() {   # way <name>: set-up, then the chunks until one fails; $code and $last say how it ended
  out="$t/$1"; : > "$PLAY/ran"; code=0; last=setup; shard setup 1 || { code=$?; return 0; }
  for last in $(seq 1 "$n"); do shard chunk "$last" || { code=$?; break; }; done
}
end() { bash scripts/tap-matrix/ci_shard.sh end "$out" > "$out.end.txt" 2>&1; }
said() { cat "$out.chunk$last.txt" 2>/dev/null || cat "$out.setup1.txt"; }
state() { python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d["runs"], d["answers"], d["logLines"])' "$out/evidence-$1/stub-state.json"; }

way whole
[ "$last $code" = "$n 0" ] || fail "a part whose first chunk is one self-test: chunk $last ended with $code: $(said | tail -6)"
[ "$(tr '\n' ' ' < "$PLAY/ran")" = "$all" ] && ok "every method runs, though the home was asked nothing before the first chunk's end" || fail "ran: $(cat "$PLAY/ran")"
[ "$(grep -c '"POST"' "$out/evidence-1/stub-log.jsonl")" = 2 ] && [ "$(wc -l < "$out/evidence-$n/stub-log.jsonl")" = "$(wc -l < "$out/evidence-1/stub-log.jsonl")" ] && ok "both Closes are in the stub's one log, and the last chunk uploads it whole" || fail "the log: $(cat "$out/evidence-1/stub-log.jsonl")"
for f in part.json results.jsonl methods.jsonl timings.jsonl settle.jsonl setup.jsonl work/steps.jsonl evidence-1/stub-log.jsonl evidence-1/stub-state.json evidence-1/stub.out; do [ -e "$out/$f" ] || fail "$f, which is uploaded, isn't there"; done
[ "$(state 1)" = "yes yes 0" ] && [ "$(state "$n" | cut -d' ' -f1-2)" = "yes yes" ] && grep -q "stub listening" "$out/evidence-$n/stub.out" && ok "each upload says whether the stub ran and answered, with its own output" || fail "the stub's state: $(state 1), $(state "$n")"
grep -q "stop rule ok before the first test" "$out.setup1.txt" && ok "the stop rule is asked once before the first test" || fail "the set-up: $(cat "$out.setup1.txt")"
pid="$(cat "$out/work/stub.pid")"; end; kill -0 "$pid" 2>/dev/null && fail "the stub still runs after the end" || ok "the end stops the stub"

stopped_() {   # stopped_ <name> <the chunk it must stop in> <word in STOPPED> <title of the error> <words in the stored row>
  [ "$last $code" = "$2 86" ] && grep -q "$3" "$out/evidence-$last/STOPPED" && said | grep -q "::error title=$4::" && grep '"stop rule"' "$out/results.jsonl" | grep -q "$5" \
    && tail -1 "$out/methods.jsonl" | grep -q '"rc": 86' && [ "$(wc -l < "$PLAY/ran" | tr -d ' ')" = "$2" ] && ok "$1" || fail "$1: chunk $last ended with $code: $(cat "$out/evidence-$last/STOPPED" 2>/dev/null) $(said | tail -5)"; end; }
first="$(cut -d' ' -f1 <<< "$all")"; tap=$((n - 1)); one="$(cut -d' ' -f$tap <<< "$all")"
LOSE="$first" way lost-early; stopped_ "a log that is gone after a self-test stops the shard, as not checked" 1 "can't be checked: FileNotFoundError" "Not checked" "NOT CHECKED what the taps sent"
LOSE="$one" way lost-late; stopped_ "... and after a method that tapped" "$tap" "can't be checked: FileNotFoundError" "Not checked" "NOT CHECKED what the taps sent"
KILL="$first" way dead-early; stopped_ "a stub that is dead after a self-test stops it too, though its log is there" 1 "can't be checked: the stub doesn't answer" "Not checked" "NOT CHECKED what the taps sent"
[ "$(python3 -I -c 'import json, sys; d = json.load(open(sys.argv[1])); print(d["runs"], d["answers"])' "$out/evidence-1/stub-state.json")" = "no no" ] && ok "... and the upload says that it didn't run" || fail "the dead stub's state"
KILL="$one" way dead-late; stopped_ "... and after a method that tapped" "$tap" "can't be checked: the stub doesn't answer" "Not checked" "NOT CHECKED what the taps sent"
WRONG="$one" way wrong; stopped_ "a command no case declares is called that, and nothing else" "$tap" "lock.unlock reached the home 1 times" "Undeclared command" "UNDECLARED COMMAND"
# What can't be used is found before the first test, not after it.
cp "$here/stop_rule.py" "$t/rule.was"; echo 'def (' > scripts/tap-matrix/stop_rule.py; git commit -qam broken; S="$(git rev-parse HEAD)"; T="$(git rev-parse "$S^{tree}")"
python3 -I scripts/tap-matrix/ci_plan.py --sha "$S" --shards 1 --out "$t/plan.json" > /dev/null 2>&1; printf '{"sha":"%s","tree":"%s"}\n' "$S" "$T" > "$t/dd/tapmatrix-built-from.json"; python3 -I scripts/tap-matrix/build_identity.py --dd "$t/dd" --out "$t/identity/build.json" > /dev/null
way broken; [ "$last $code" = "setup 1" ] && [ ! -s "$PLAY/ran" ] && grep -q "the stop rule can't be used" "$out.setup1.txt" && ok "a stop rule that can't run ends the set-up, with no test begun" || fail "the broken rule: $last $code $(cat "$out.setup1.txt")"
echo "shard path: all tests passed"
