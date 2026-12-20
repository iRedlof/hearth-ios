#!/bin/bash
# The tap matrix's Simulator session, run by run.sh under the sim lock. It:
# - creates a private Simulator and trusts the run's throwaway CA there only;
# - installs the build and exports the stub's data from the app (-tapMatrixExport);
# - starts the loopback stub;
# - runs each XCUITest method on a freshly rebooted Simulator (the renderer goes black after ~20
#   launches);
# - collects the TAPMATRIX-RESULT lines and the screenshots.
# Everything is torn down on exit: the stub stopped, the Simulator shut down and deleted.
set -uo pipefail
work="$TAPMATRIX_WORK"; certs="$work/certs"; data="$work/data"; evidence="$TAPMATRIX_EVIDENCE"
here="$(cd "$(dirname "$0")" && pwd)"
log() { echo "[tap-matrix sim $(date +%H:%M:%S)] $*"; }
echo "tap-matrix $TAPMATRIX_SHORT ($(date +%H:%M:%S))" > /tmp/hearth-locks/sim-03.who
udid=""; stub_pid=""
cleanup() {
  [ -n "$stub_pid" ] && kill "$stub_pid" 2>/dev/null
  if [ -n "$udid" ]; then
    xcrun simctl shutdown "$udid" >/dev/null 2>&1
    xcrun simctl delete "$udid" >/dev/null 2>&1
  fi
  rm -rf "$certs"
  echo "free (tap-matrix $TAPMATRIX_SHORT released $(date +%H:%M:%S))" > /tmp/hearth-locks/sim-03.who
}
trap cleanup EXIT

runtime_id="$(xcrun simctl list runtimes -j | python3 -I -c '
import json,sys; rs=[r for r in json.load(sys.stdin)["runtimes"] if r["platform"]=="iOS" and r["isAvailable"]]
print(sorted(rs,key=lambda r:r["version"])[-1]["identifier"])')"
xcrun simctl list runtimes | grep -F "$(echo "$runtime_id" | sed 's/.*SimRuntime.//')" > "$work/runtime" 2>/dev/null || echo "$runtime_id" > "$work/runtime"
udid="$(xcrun simctl create "tapmatrix-$TAPMATRIX_SHORT" "$TAPMATRIX_DEVICE" "$runtime_id")" || { log "simctl create failed"; exit 1; }
log "Simulator $udid ($TAPMATRIX_DEVICE)"
xcrun simctl boot "$udid" && xcrun simctl bootstatus "$udid" -b >/dev/null
bash "$here/mkcert.sh" "$certs" >/dev/null
xcrun simctl keychain "$udid" add-root-cert "$certs/ca.pem" || { log "CA not trusted"; exit 1; }
xcrun simctl install "$udid" "$TAPMATRIX_APP" || { log "install failed"; exit 1; }
xcrun simctl status_bar "$udid" override --time "9:41" >/dev/null 2>&1 || true   # cosmetic only

# The stub's data, exported by the app itself (the stage catalog's phone views + the demo house).
xcrun simctl launch --terminate-running-process "$udid" com.rohit.hearth -tapMatrixExport >/dev/null
sleep 8
container="$(xcrun simctl get_app_container "$udid" com.rohit.hearth data)"
rm -rf "$data"; cp -R "$container/Documents/tap-matrix" "$data" || { log "no export"; exit 1; }
xcrun simctl terminate "$udid" com.rohit.hearth >/dev/null 2>&1
log "exported $(ls "$data/stages" | wc -l | tr -d ' ') stages"

port=$(( 18400 + RANDOM % 400 ))
python3 -I "$here/stub_server.py" --port "$port" --cert "$certs/server.pem" --key "$certs/server.key" \
  --data "$data" --log "$evidence/stub-log.jsonl" --stage B-idle > "$work/stub.out" 2>&1 &
stub_pid=$!
sleep 1.5
curl -s --cacert "$certs/ca.pem" "https://127.0.0.1:$port/_stub/health" >/dev/null || { log "stub didn't start"; cat "$work/stub.out"; exit 1; }
stub="https://127.0.0.1:$port"

methods="$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1])); seen=[]
for g in d["groups"]:
    if g["method"] not in seen: seen.append(g["method"])
only=[m for m in sys.argv[2].split(",") if m]
print("\n".join(m for m in seen if not only or m in only))' "$(cd "$here/../.." && pwd)/docs/tap-matrix/cases.json" "$TAPMATRIX_ONLY")"
cases_path="$(cd "$here/../.." && pwd)/docs/tap-matrix/cases.json"
rc=0
for m in $methods; do
  log "method $m"
  xcrun simctl shutdown "$udid" >/dev/null 2>&1; xcrun simctl boot "$udid" >/dev/null 2>&1
  xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1
  # One heavy job at a time across the iOS lanes: each method holds the build lock while it runs.
  TEST_RUNNER_TAPMATRIX_STUB="$stub" TEST_RUNNER_TAPMATRIX_CASES="$cases_path" \
  TEST_RUNNER_TAPMATRIX_RESULTS="$work/runner-$m.jsonl" \
  lockf -k /tmp/hearth-locks/xcodebuild.lock bash -c '
    echo "tap-matrix '"$TAPMATRIX_SHORT"' '"$m"' (held $(date +%H:%M:%S))" > /tmp/hearth-locks/xcodebuild.who
    taskpolicy -b xcodebuild test-without-building -xctestrun "'"$TAPMATRIX_XCTESTRUN"'" -destination "id='"$udid"'" \
      -only-testing "HearthTapMatrixTests/TapMatrixTests/'"$m"'" -resultBundlePath "'"$evidence/$m.xcresult"'" \
      > "'"$work/test-$m.log"'" 2>&1
    rc=$?; echo "free (tap-matrix '"$TAPMATRIX_SHORT"' released $(date +%H:%M:%S))" > /tmp/hearth-locks/xcodebuild.who; exit $rc'
  [ $? -eq 0 ] || rc=1
  grep -o 'TAPMATRIX-RESULT {.*}' "$work/test-$m.log" | sed 's/^TAPMATRIX-RESULT //' >> "$TAPMATRIX_RESULTS_FILE"
  if ! grep -q 'TAPMATRIX-RESULT' "$work/test-$m.log"; then
    printf '{"group":"%s","row":"*","target":"method","result":"failed","detail":"no results (see test-%s.log)"}\n' "$m" "$m" >> "$TAPMATRIX_RESULTS_FILE"
    cp "$work/test-$m.log" "$evidence/" 2>/dev/null
  fi
  log "  $(grep -c '"result":"passed"' "$work/test-$m.log" 2>/dev/null || echo 0) passed, $(grep -c '"result":"failed"' "$work/test-$m.log" 2>/dev/null || echo 0) failed"
done
runner="$(xcrun simctl get_app_container "$udid" com.rohit.hearth.tapmatrixtests.xctrunner data 2>/dev/null)"
[ -n "$runner" ] && [ -d "$runner/Documents/renders" ] && cp -R "$runner/Documents/renders" "$evidence/shots"
exit $rc
