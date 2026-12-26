#!/bin/bash
# The tap matrix's Simulator session, in steps, so run.sh can take the locks per heavy step in the
# Mac's one order (xcodebuild.lock, THEN sim-03.lock; never the reverse, which deadlocked another lane
# on 2026-12-20) and hold none between test methods:
#   sim_session.sh setup        a private Simulator, the run's CA trusted there only, the build installed,
#                               the stub's data exported by the app (-tapMatrixExport), the stub started
#   sim_session.sh stub         the loopback stub (outside the locks)
#   sim_session.sh method <m>   one XCUITest method on a freshly rebooted Simulator (the renderer goes
#                               black after ~20 launches); its TAPMATRIX-RESULT lines appended
#   sim_session.sh method <m> <settle.jsonl>   the same on GitHub's Macs: first settle.sh, recorded there. Exit 75:
#                               the machine didn't get calm, so the method never started and has no result
#                               Exit 86: a tap sent a command to the lock, the alarm, the garage or the charger that no
#                               case declares (stop_rule.py): nothing more is tapped, $TAPMATRIX_EVIDENCE/STOPPED says why
#   sim_session.sh late         after the last method: exit 86 if the home got such a command since (no Simulator needed)
#   sim_session.sh stub-state   whether the stub runs and answers now, and its own output, into the evidence (GitHub: with every chunk's upload)
#   sim_session.sh teardown     the stub stopped, the screenshots collected, the Simulator deleted
# State lives in $TAPMATRIX_WORK (udid, stub pid and URL).
set -uo pipefail
END_WAIT=120   # s from a method's last line to its suite's end, before a hung xcodebuild is stopped
work="$TAPMATRIX_WORK"; certs="$work/certs"; data="$work/data"; evidence="$TAPMATRIX_EVIDENCE"
here="$(cd "$(dirname "$0")" && pwd)"
ios_version="27.0"   # what the matrix runs on, everywhere; changing it is a change of what was tested
cases_path="$(cd "$here/../.." && pwd)/docs/tap-matrix/cases.json"
log() { echo "[tap-matrix sim $(date +%H:%M:%S)] $*"; }
udid="$(cat "$work/udid" 2>/dev/null || true)"; steps="$work/steps.jsonl"

# Every simctl call here has a limit, and its start and end are kept in steps.jsonl (limited.py; exit 124: it didn't end in time). Generous ones: a
# GitHub Mac took 17 minutes to settle after a boot. `command xcrun` is for what must run on: the recorder, its screenshots and the log's stream.
xcrun() {
  local limit=180
  [ "$1" = simctl ] || { command xcrun "$@"; return; }
  case "$2" in bootstatus) limit=1200 ;; boot|install|spawn) limit=600 ;; launch) limit=300 ;; esac
  python3 -I "$here/limited.py" "$limit" "$steps" "simctl $2" -- xcrun "$@"
}
step() { printf '{"step":"%s","event":"%s","at":"%s"}\n' "$1" "$2" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$steps"; }   # the steps that aren't simctl's

# I4: the harness only ever drives a Simulator it created. A UDID that isn't a Simulator (a
# physical device, a stale id) is refused before any install or test; nothing here can reach one.
assert_simulator() {
  python3 -I "$here/sim_only.py" "$1" --name "tapmatrix-$TAPMATRIX_RUN" || { log "REFUSED: $1 is not a Simulator this run created"; exit 3; }
}

# This run's Simulators by their exact name, "tapmatrix-<run>": never a pattern, other runs have their own.
made_here() {
  xcrun simctl list devices -j 2>/dev/null | python3 -I -c '
import json, sys
print("\n".join(d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d.get("name") == sys.argv[1]))' "tapmatrix-$TAPMATRIX_RUN" 2>/dev/null
}

# Hearth's App Group on the running Simulator: its folder, or nothing.
app_group() { xcrun simctl get_app_container "$udid" com.rohit.hearth groups 2>/dev/null | awk -F'\t' '$1=="group.com.rohit.hearth"{print $2}'; }

# This run's Simulator's state as simctl tells it ("Shutdown", "Booted", ...); nothing when it can't be read.
sim_state() {
  xcrun simctl list devices -j 2>/dev/null | python3 -I -c '
import json, sys
print(next((d["state"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["udid"] == sys.argv[1]), ""))' "$udid" 2>/dev/null
}

# Does this run's own stub still run and answer? Its log is only worth reading then: a dead one's says nothing of what was sent since. (Its certificate is
# this run's own, so no other run's stub can answer for it.) Three tries, for a busy Mac.
stub_answers() {
  local i
  for i in 1 2 3; do
    kill -0 "$(cat "$work/stub.pid" 2>/dev/null)" 2>/dev/null || return 1
    curl -sf --max-time 20 --cacert "$certs/ca.pem" "$(cat "$work/stub.url" 2>/dev/null)/_stub/health" 2>/dev/null | grep -q '"ok": *true' && return 0
    sleep 1
  done
  return 1
}

# Did a tap send what no case declares (stop_rule.py)? Or can't that be told: the log is gone, or the stub doesn't answer? Then 86,
# and the stop is stored where every record is made from: the method's exit is 86 and a failed row says why, without a path of this Mac. In bash, so that it's stored when python is what failed.
stop_check() {   # stop_check <method> [--late]
  local why what="UNDECLARED COMMAND, the run stopped" line="$TAPMATRIX_RESULTS_FILE" m="$1" had; shift; had="$(cat "$evidence/STOPPED" 2>/dev/null)"   # a run that went on has an earlier stop in it
  why="$(python3 -I "$here/stop_rule.py" --cases "$cases_path" --method "$m" --runner "$work/runner-$m.jsonl" --log "$(cat "$work/stub.log-path" 2>/dev/null)" --mark "$work/stop.mark" --flag "$evidence/STOPPED" "$@" 2>&1)" \
    && { stub_answers && return 0; why="can't be checked: the stub doesn't answer"; echo "$m: $why" >> "$evidence/STOPPED"; }
  [ "$(cat "$evidence/STOPPED" 2>/dev/null)" != "$had" ] || { why="can't be checked: the stop rule didn't run: $why"; echo "$m: $why" >> "$evidence/STOPPED"; }
  case "$why" in "can't be checked: "*) what="NOT CHECKED what the taps sent, the run stopped" ;; esac
  log "  $m: STOP: $why"
  printf '{"group": "%s", "row": "*", "target": "stop rule", "result": "failed", "detail": "%s: %s"}\n' "$m" "$what" "$(tr '\n/\\"\t' '     ' <<< "$why" | tr -d '\000-\037' | cut -c1-600)" >> "$line"
  perl -pi -e 's/"rc": -?\d+/"rc": 86/ if eof' "$work/methods.jsonl" 2>/dev/null
  tail -1 "$work/methods.jsonl" 2>/dev/null | grep -q "\"method\": \"$m\", \"rc\": 86[,}]" || echo "the stop of $m isn't stored" >> "$work/methods.jsonl"   # unreadable: no record can pass
  return 86
}

# A case that locked the tiles' record (stub_server.py, lock_tile_record) and never got to free it, as in a stopped run: a folder
# without write permission can't be deleted with the Simulator.
free_tiles() {
  [ ! -d "$1" ] || find "$1" -type d -name TileRuns ! -perm -200 -exec chmod 700 {} \; || log "a locked tile record in $1 wasn't freed"
}

case "${1:-}" in
setup)
  # One iOS version on every host, by name: a host with others (GitHub's image has three) must not pick its own,
  # and a Mac that loses it doesn't start. Its build goes in the record (runtime-build).
  # (Among those that can run the device: the hosted image also has device-specific runtimes, which `simctl create` refuses.)
  runtime_id="$(xcrun simctl list runtimes -j | python3 -I -c '
import json,sys; dev,want=sys.argv[1:3]
rs=[r for r in json.load(sys.stdin)["runtimes"] if r["platform"]=="iOS" and r["isAvailable"] and r["version"]==want
    and any(d.get("name")==dev for d in r.get("supportedDeviceTypes",[]))]
if len(rs)!=1: sys.exit(f"{len(rs)} runtimes")
print(rs[0]["identifier"], "%s (%s)" % (rs[0]["version"], rs[0]["buildversion"]))' "$TAPMATRIX_DEVICE" "$ios_version")" \
    || { log "not exactly one iOS $ios_version runtime here runs $TAPMATRIX_DEVICE"; exit 1; }
  echo "iOS ${runtime_id#* }" > "$work/runtime-build"; runtime_id="${runtime_id%% *}"
  echo "$runtime_id" > "$work/runtime"
  : > "$work/creating"   # from here one may exist though its id was never saved (a stop in between): teardown looks
  udid="$(xcrun simctl create "tapmatrix-$TAPMATRIX_RUN" "$TAPMATRIX_DEVICE" "$runtime_id")" || { log "simctl create failed"; exit 1; }
  echo "$udid" > "$work/udid"
  assert_simulator "$udid"
  log "Simulator $udid ($TAPMATRIX_DEVICE)"
  xcrun simctl boot "$udid" && xcrun simctl bootstatus "$udid" -b >/dev/null || { log "the Simulator didn't boot (exit $?)"; exit 1; }
  bash "$here/mkcert.sh" "$certs" >/dev/null
  xcrun simctl keychain "$udid" add-root-cert "$certs/ca.pem" || { log "CA not trusted"; exit 1; }
  xcrun simctl install "$udid" "$TAPMATRIX_APP" || { log "install failed"; exit 1; }
  xcrun simctl launch --terminate-running-process "$udid" com.rohit.hearth -tapMatrixExport >/dev/null
  sleep 8
  container="$(xcrun simctl get_app_container "$udid" com.rohit.hearth data)"
  rm -rf "$data"; cp -R "$container/Documents/tap-matrix" "$data" || { log "no export"; exit 1; }
  xcrun simctl terminate "$udid" com.rohit.hearth >/dev/null 2>&1
  log "exported $(ls "$data/stages" | wc -l | tr -d ' ') stages"
  ;;
stub)
  # Not a heavy step, and run OUTSIDE the locks: a background child of a locked step would inherit
  # the lock's descriptor and hold the build lock for the whole run.
  # Which cards count the taps their catcher takes, from the source this run was built from (#290 adds the widgets').
  catchers=""; for c in widget:WidgetTapCatcher chargePoint:CpWidgetTapCatcher; do
    grep -qs 'blankTaps"' "$here/../../Shared/${c#*:}.swift" && catchers="$catchers,${c%%:*}"
  done
  port=$(( 18400 + RANDOM % 400 ))
  # The home's log is there from the start, empty: the stub writes it only at the first request, and self-tests ask the home nothing (GitHub, 2026-12-25: a part
  # whose first chunk was one self-test was stopped for a log that wasn't there). So a log that is missing later has vanished (stop_rule.py: 86).
  # A second stub of the same run (after a stop) makes none: its log was there.
  if [ "$(cat "$work/stub.log-path" 2>/dev/null)" = "$evidence/stub-log.jsonl" ] && [ ! -f "$evidence/stub-log.jsonl" ]; then log "the home's log is gone: no new one in its place"; exit 1; fi
  mkdir -p "$evidence"; : >> "$evidence/stub-log.jsonl" || { log "the home's log can't be made"; exit 1; }
  cat "$evidence/stub-log.jsonl" 2>/dev/null | wc -l | tr -d ' ' > "$work/stop.mark"   # stop_rule.py reads on from here
  nohup python3 -I "$here/stub_server.py" --port "$port" --cert "$certs/server.pem" --key "$certs/server.key" \
    --data "$data" --log "$evidence/stub-log.jsonl" --stage B-idle --udid "$udid" --catchers "$catchers" > "$work/stub.out" 2>&1 < /dev/null &
  echo $! > "$work/stub.pid"; echo "$evidence/stub-log.jsonl" > "$work/stub.log-path"   # (a later chunk on GitHub has another evidence folder)
  for i in $(seq 1 20); do
    curl -s --cacert "$certs/ca.pem" "https://127.0.0.1:$port/_stub/health" >/dev/null && break
    kill -0 "$(cat "$work/stub.pid")" 2>/dev/null || { log "stub exited"; cat "$work/stub.out"; exit 1; }
    sleep 0.5
  done
  curl -s --cacert "$certs/ca.pem" "https://127.0.0.1:$port/_stub/health" >/dev/null || { log "stub didn't start in 10 s"; cat "$work/stub.out"; exit 1; }
  echo "https://127.0.0.1:$port" > "$work/stub.url"
  # A card's blank-tap count must be readable from the start (0 before the first), or no tap beside a key is ever
  # proven: the wording `defaults` uses for "no such key" changes with the system, so it is checked once, here.
  counts="$(curl -s --max-time 60 --cacert "$certs/ca.pem" "https://127.0.0.1:$port/_stub/blank-taps")"
  python3 -I -c 'import json, sys
c = json.loads(sys.argv[1]); want = [k for k in sys.argv[2].split(",") if k]
sys.exit(0 if all(type(c.get(k)) is int for k in want) else 1)' "$counts" "$catchers" 2>/dev/null \
    || { log "the blank-tap count can't be read, so no tap could be proven: $counts"; kill "$(cat "$work/stub.pid")" 2>/dev/null; exit 1; }
  log "blank taps so far: $counts"
  # The stop rule once on a home nobody has asked anything, before the first test: what it can't read now, it couldn't after a tap either.
  why="$(python3 -I "$here/stop_rule.py" --cases "$cases_path" --method setup --runner "$work/runner-setup.jsonl" --log "$(cat "$work/stub.log-path")" --mark "$work/stop.mark" --flag "$work/stop-at-setup" --late 2>&1)" \
    && stub_answers || { log "the stop rule can't be used: ${why:-the stub gives no answer}"; kill "$(cat "$work/stub.pid")" 2>/dev/null; exit 1; }
  log "stop rule ok before the first test: the log is there, the stub answers"
  ;;
method)
  m="$2"; stub="$(cat "$work/stub.url")"
  [ -n "$udid" ] || { log "no Simulator (setup didn't run)"; exit 1; }
  assert_simulator "$udid"
  # Its App Group's folder is told only while it runs. It is the same one after the restart.
  group="$(app_group)"; [ -n "$group" ] || { xcrun simctl boot "$udid" >/dev/null 2>&1; xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1; group="$(app_group)"; }
  xcrun simctl shutdown "$udid" >/dev/null 2>&1
  # A running one could put the old value back over the switch set now: only a stopped one is touched (30 s to get there).
  for _ in $(seq 1 15); do state="$(sim_state)"; [ "$state" != Shutdown ] || break; sleep 2; done
  [ "$state" = Shutdown ] || { log "  $m: NOT STARTED: the Simulator didn't shut down (it says: ${state:-nothing})"; exit 1; }
  said="$(python3 -I "$here/safety_alerts.py" "$cases_path" "$m" "$group" 2>&1)" || { log "  $m: NOT STARTED: $said"; exit 1; }
  [ -z "$said" ] || log "  $m: $said"
  xcrun simctl boot "$udid" >/dev/null 2>&1; [ $? != 124 ] && { xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1; [ $? != 124 ]; } \
    || { log "  $m: NOT STARTED: the Simulator didn't boot in time"; exit 1; }
  # Each method starts with no brain command in flight: the last one (a hang method's accept, still
  # "working" for 65 s and its "didn't answer" note for 5 min) is the app's record by design, but it
  # leaked into the next method's cards (rerun 3: B-idle drew "Still working…" and lost its Join key).
  if [ -n "$group" ] && [ -f "$group/Library/Application Support/CPBrain/cp-brain-command.json" ]; then
    rm -f "$group/Library/Application Support/CPBrain/cp-brain-command.json" && log "  $m: the previous method's brain command record cleared"
  fi
  # A method whose groups need another text size (W-*-XXXL) runs at it; every other at the default.
  size="$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1])); s={g["seed"].get("contentSize") for g in d["groups"] if g["method"]==sys.argv[2]}-{None}
print(s.pop() if len(s)==1 else "large")' "$cases_path" "$m")"
  xcrun simctl ui "$udid" content_size "$size" >/dev/null 2>&1 || log "  $m: text size $size not set"
  # A probe is filmed, and the app's own log around it is kept (which intent ran, 2026-12-21).
  # A background job of a script ignores SIGINT, so the recorder never finalised its file (no .mp4 on
  # 2026-12-21): perl restores SIGINT's default before exec'ing it. The host's own framebuffer is also
  # grabbed once a second (simctl io screenshot), to compare with what the runner's screenshots saw.
  video=""; frames=""; stream=""
  if [[ "$m" == testProbe* ]]; then
    # simctl io can't write to the external evidence volume ("you don't have permission", OSStatus
    # -12204, 2026-12-21): it writes under the run's /tmp work dir, copied to the evidence after.
    perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' xcrun simctl io "$udid" recordVideo --codec=h264 --force "$work/$m.mp4" \
      > "$work/video-$m.log" 2>&1 & video=$!
    # The chrono subsystem and the widget renderer, streamed live through the probe (coordinator, 2026-12-21).
    command xcrun simctl spawn "$udid" log stream --style compact --level debug \
      --predicate 'subsystem BEGINSWITH "com.apple.chrono" OR (process == "runningboardd" AND eventMessage CONTAINS "WidgetRenderer")' \
      > "$work/$m-stream.txt" 2>&1 & stream=$!
    mkdir -p "$work/$m-frames"
    ( while :; do command xcrun simctl io "$udid" screenshot "$work/$m-frames/$(python3 -I -c 'import time; print("%.2f" % time.time())').png" \
        > /dev/null 2>&1; sleep 0.5; done ) & frames=$!
    sleep 2
  fi
  # (No diagnostics on a failure: a failed test made xcodebuild collect them for minutes, until the watchdog.)
  rm -f "$work/runner-$m.jsonl"
  # The test reads the cases from the run's own folder, on the internal disk like everything a Simulator reads (run.sh).
  cp "$cases_path" "$work/cases.json" || { log "  $m: NOT STARTED: the cases can't be copied"; exit 1; }
  # Every app that could come to the front, so none is ever taken for the Home Screen (frontmost()).
  if ! xcrun simctl listapps "$udid" 2>/dev/null | plutil -convert json -o "$work/apps.json" - 2>/dev/null; then
    log "  $m: the Simulator's apps can't be listed"; rm -f "$work/apps.json"
  fi
  # GitHub's Macs only (ci_shard.sh names the file): the last thing before the tests, so nothing above sets the load off
  # again after it, and outside the watchdog's 60 min.
  # The tests' own start raises the load again: it is kept too, now and every 30 s while they run, to set beside each result's
  # time. Only kept: no result depends on it.
  during() { [ -z "$1" ] || printf '{"method":"%s","during":true,"at":%d,"load":"%s"}\n' "$m" "$(date +%s)" "$(sysctl -n vm.loadavg | awk '{print $2}')" >> "$1"; }
  if [ -n "${3:-}" ]; then step "settle $m" start; bash "$here/settle.sh" "$m" "$3" || { step "settle $m" "end: not calm"; exit 75; }; step "settle $m" end; fi
  during "${3:-}"; sampled=$(date +%s); step "tests $m" start
  # The shared Mac runs tests at background priority; a GitHub-hosted runner is this run's alone, and
  # there background throttling only slows every method (scheduling only: nothing tested changes).
  nice=(taskpolicy -b); [ "${GITHUB_ACTIONS:-}" = true ] && nice=()
  TEST_RUNNER_TAPMATRIX_STUB="$stub" TEST_RUNNER_TAPMATRIX_CASES="$work/cases.json" \
  TEST_RUNNER_TAPMATRIX_RESULTS="$work/runner-$m.jsonl" TEST_RUNNER_TAPMATRIX_SCOPE_ROWS="${TAPMATRIX_SCOPE_ROWS:-}" \
  TEST_RUNNER_TAPMATRIX_APPS="$work/apps.json" TEST_RUNNER_TAPMATRIX_ONLY_CASES="${TAPMATRIX_ONLY_CASES:-}" TEST_RUNNER_TAPMATRIX_TRIAL="${TAPMATRIX_TRIAL:-}" \
  ${nice[@]+"${nice[@]}"} xcodebuild test-without-building -xctestrun "$TAPMATRIX_XCTESTRUN" -destination "id=$udid" \
    -only-testing "HearthTapMatrixTests/TapMatrixTests/$m" -resultBundlePath "$work/$m.xcresult" \
    -collect-test-diagnostics never \
    > "$work/test-$m.log" 2>&1 &
  xb=$!
  # Watchdog (it holds both locks while it runs): xcodebuild has been seen to linger after its tests
  # finished (2026-12-20, ~8 min). 5 min after the suite's end line, or at its limit (method_limit.py: 60 min,
  # and more for a Gate and the long methods beside keys), it is stopped.
  limit="$(python3 -I "$here/method_limit.py" "$cases_path" "$m")" || limit=3600
  started=$(date +%s); ended=""; said=""; hung=""; watchdog=false; lost=""
  while kill -0 "$xb" 2>/dev/null; do
    now=$(date +%s)
    [ $((now - sampled)) -lt 30 ] || { during "${3:-}"; sampled=$now; }
    if [ -z "$ended" ] && grep -q "Test Suite 'Selected tests' \(passed\|failed\)" "$work/test-$m.log" 2>/dev/null; then ended=$now; fi
    # The method wrote its last line, and its suite never ended: xcodebuild hangs then, seen after methods with failed rows (3 times on
    # 2026-12-23; its suite ends 5 s after that line at most, 59 methods). Asked to stop after END_WAIT s, so that it writes what it has: every
    # result is in the harness's own file already. Stopped by the watchdog like any other, so the method has failed, whatever its rows say.
    if [ -z "$said" ] && grep -q 'TAPMATRIX-END .*"method": *"'"$m"'"' "$work/test-$m.log" 2>/dev/null; then said=$now; fi
    if [ -z "$ended" ] && [ -n "$said" ] && [ $((now - said)) -gt "$END_WAIT" ]; then
      log "  $m: its last line was written, but xcodebuild hung for $((now - said)) s; stopped by the watchdog, its results are kept"; watchdog=true; hung=1; kill -INT "$xb" 2>/dev/null
      for _ in $(seq 1 60); do kill -0 "$xb" 2>/dev/null || break; sleep 0.5; done; kill -9 "$xb" 2>/dev/null
      break
    fi
    # 5 min after the suite's end (xcodebuild writes a large result bundle after a long method:
    # recorded run 1 stopped 6 methods at 60 s), 60 min in all. A stop still fails the record.
    if { [ -n "$ended" ] && [ $((now - ended)) -gt 300 ]; } || [ $((now - started)) -gt "$limit" ]; then
      log "  $m: xcodebuild lingered; stopped by the watchdog after $(( (now - started) / 60 )) min (its limit: $((limit / 60)) min)"; watchdog=true; kill "$xb" 2>/dev/null; sleep 3; kill -9 "$xb" 2>/dev/null
      break
    fi
    sleep 5
  done
  wait "$xb" 2>/dev/null; rc=$?; step "tests $m" "end: exit $rc"
  # Asked to stop, xcodebuild exits 75, which means "lock busy" and "not calm" to the callers: it's a plain failure here, and so is a 0.
  case "$hung$rc" in 10|175) log "  $m: xcodebuild's own exit after that was $rc; it counts as 1, a failure"; rc=1 ;; esac
  if [ -n "$frames" ]; then kill "$frames" 2>/dev/null; fi
  if [ -n "${stream:-}" ]; then kill "$stream" 2>/dev/null; cp "$work/$m-stream.txt" "$evidence/" 2>/dev/null; fi
  if [ -n "$video" ]; then
    kill -INT "$video" 2>/dev/null
    for _ in $(seq 1 20); do kill -0 "$video" 2>/dev/null || break; sleep 0.5; done   # the file is finalised on exit
    kill -0 "$video" 2>/dev/null && { log "  $m: the recorder didn't stop on SIGINT"; kill "$video" 2>/dev/null; }
    if [ -s "$work/$m.mp4" ]; then cp "$work/$m.mp4" "$evidence/"; else log "  $m: no video ($(tail -1 "$work/video-$m.log" 2>/dev/null))"; fi
    cp -R "$work/$m-frames" "$evidence/" 2>/dev/null
    xcrun simctl spawn "$udid" log show --last 6m --style compact --info --debug \
      --predicate 'subsystem BEGINSWITH "com.rohit.hearth"' > "$work/$m-applog.txt" 2>&1; mv "$work/$m-applog.txt" "$evidence/"
    # When WidgetKit says the new timeline arrived and was rendered (chronod, SpringBoard's widget
    # hosting), to set against when the host framebuffer changed.
    xcrun simctl spawn "$udid" log show --last 6m --style compact --info --debug \
      --predicate 'process == "chronod" OR (process == "SpringBoard" AND (category CONTAINS[c] "widget" OR eventMessage CONTAINS[c] "timeline" OR eventMessage CONTAINS[c] "reload"))' \
      > "$work/$m-widgetkit.txt" 2>&1; mv "$work/$m-widgetkit.txt" "$evidence/"
    # Archival failures and memory kills (the widget's 30 MB limit), anywhere in the last 6 min.
    xcrun simctl spawn "$udid" log show --last 6m --style compact --info --debug \
      --predicate 'eventMessage CONTAINS[c] "archival failed" OR eventMessage CONTAINS "EXC_RESOURCE" OR eventMessage CONTAINS[c] "jetsam" OR eventMessage CONTAINS[c] "memory limit"' \
      > "$work/$m-archival.txt" 2>&1; mv "$work/$m-archival.txt" "$evidence/"
  fi
  # Review C2: the method's exit and its results, for the record. The results come from the harness's own
  # file, checked against the log line by line: none can be lost, cut or missing (rerun L, 2026-12-22).
  summary="$(python3 -I "$here/method_results.py" --method "$m" --log "$work/test-$m.log" --runner "$work/runner-$m.jsonl" \
    --results "$TAPMATRIX_RESULTS_FILE" --methods "$work/methods.jsonl" --rc "$rc" --watchdog "$watchdog" --scope-rows "${TAPMATRIX_SCOPE_ROWS:-}")" || lost=1
  # Before anything is copied. A self-test taps nothing of Hearth's: what the home got meanwhile is judged with the next method.
  stop=""; case "$m" in testSelf*) ;; *) stop_check "$m" || stop=1 ;; esac
  # Everything this method left goes to the evidence volume now, not at the end (2026-12-22: a power cut
  # wiped /tmp and a run's logs with it). results.jsonl is there already, one method at a time.
  mkdir -p "$evidence/logs" && cp "$work/test-$m.log" "$work/methods.jsonl" "$work/expected-methods.txt" "$evidence/logs/" 2>/dev/null \
    || log "  $m: its log wasn't copied to the evidence"
  [ ! -f "$work/runner-$m.jsonl" ] || cp "$work/runner-$m.jsonl" "$evidence/logs/"
  [ ! -e "$work/$m.xcresult" ] || mv "$work/$m.xcresult" "$evidence/" || log "  $m: its result bundle stays in $work"
  sync
  log "  ${summary:-$m: its results could not be read}"
  python3 -I "$here/tile_times.py" "$TAPMATRIX_RESULTS_FILE" "$m" | sed '/^$/d; s/^/  /'   # said now: a stopped run has no record
  [ "$rc" = 0 ] && [ -n "$lost" ] && rc=1
  [ -z "$stop" ] || exit 86
  exit $rc
  ;;
late)
  # Once more after the last method, before the results are handed on: what still came is stored with that method.
  m="$(tail -1 "$work/methods.jsonl" 2>/dev/null | sed -n 's/^{"method": "\([A-Za-z0-9_]*\)".*/\1/p')"
  rc=0; stop_check "$m" --late || rc=86
  [ $rc = 86 ] || [ -s "$(cat "$work/stub.log-path")" ] || log "NO HOME LOG so far: nothing asked the home for anything (self-tests alone), so this shows nothing about commands"
  mkdir -p "$evidence/logs"; cp "$work/methods.jsonl" "$evidence/logs/" 2>/dev/null
  exit $rc
  ;;
cut)
  # The run was stopped from outside in the middle of this method: nobody else judges what it sent. It has no line yet, so it gets its own.
  m="${2:?cut <method>}"; mkdir -p "$evidence/logs"
  case "$m" in testSelf*) exit 0 ;; esac
  tail -1 "$work/methods.jsonl" 2>/dev/null | grep -q "\"method\": \"$m\"," || own=1
  before="$(cat "$work/methods.jsonl" 2>/dev/null; echo .)"
  [ -z "${own:-}" ] || printf '{"method": "%s", "rc": 143, "watchdog": false}\n' "$m" >> "$work/methods.jsonl"
  rc=0; stop_check "$m" || rc=86
  [ $rc = 86 ] || printf '%s' "${before%.}" > "$work/methods.jsonl"   # a clean one has no result, as before
  cp "$work/methods.jsonl" "$evidence/logs/" 2>/dev/null
  exit $rc
  ;;
stub-state)
  # For the evidence only: it judges nothing and stops nothing.
  pid="$(cat "$work/stub.pid" 2>/dev/null)"; runs=no; kill -0 "$pid" 2>/dev/null && runs=yes; answers=no; stub_answers && answers=yes
  printf '{"at": "%s", "runs": "%s", "answers": "%s", "logLines": "%s"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$runs" "$answers" "$(wc -l < "$(cat "$work/stub.log-path" 2>/dev/null)" 2>/dev/null | tr -d ' ')" > "$evidence/stub-state.json"
  cp "$work/stub.out" "$evidence/stub.out"
  log "the stub at the end: runs $runs, answers $answers"
  ;;
teardown)
  [ -f "$work/stub.pid" ] && kill "$(cat "$work/stub.pid")" 2>/dev/null
  # simctl can hang here too (an Xcode swapped mid-run): then the Simulator is named, not waited for.
  if [ -z "$udid" ] && [ ! -e "$work/creating" ]; then :   # none was ever asked for
  elif ! python3 -I "$here/toolchain.py" simctl --within 60; then
    log "simctl doesn't answer: Simulator ${udid:-(id not saved)} (tapmatrix-$TAPMATRIX_RUN) is LEFT; delete it by hand"
  else
    if [ -z "$udid" ]; then   # the service may still be making it after simctl was ended
      for _ in 1 2 3 4; do udid="$(made_here | head -1)"; [ -z "$udid" ] || break; sleep 1.5; done
      [ -z "$udid" ] || log "Simulator $udid had no saved id; found by this run's name"
    fi
    [ -z "$udid" ] || runner="$(xcrun simctl get_app_container "$udid" com.rohit.hearth.tapmatrixtests.xctrunner data 2>/dev/null)"
    [ -n "${runner:-}" ] && [ -d "$runner/Documents/renders" ] && cp -R "$runner/Documents/renders" "$evidence/shots"
    for each in $udid $(made_here | grep -vx "${udid:-none}"); do
      free_tiles "$HOME/Library/Developer/CoreSimulator/Devices/$each/data/Containers/Shared/AppGroup"
      xcrun simctl shutdown "$each" >/dev/null 2>&1
      xcrun simctl delete "$each" >/dev/null 2>&1 || log "Simulator $each (tapmatrix-$TAPMATRIX_RUN) wasn't deleted: it is LEFT"
    done
  fi
  rm -rf "$certs" "$work/creating" "$work/udid" "$work/stub.pid" "$work/stub.url"
  ;;
*) echo "usage: sim_session.sh setup|stub|method <name>|late|cut <name>|stub-state|teardown"; exit 2 ;;
esac
