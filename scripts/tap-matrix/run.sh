#!/bin/bash
# The tap matrix's Simulator run (docs/tap-matrix/plan.md §4) and its pass record (§5).
#
#   scripts/tap-matrix/run.sh [--only testMethod[,testMethod…]] [--no-record] [--keep] [--minutes N]
#   scripts/tap-matrix/run.sh --part <GitHub run id>:<part> [--minutes N]      (all of them: mac_parts.sh <run id>)
#
# --part runs the Mac's part of a split run (tap-matrix-sim.yml with `mac`): the methods that run's plan gave that part of the
# Mac's, on the products that run built, never on a build of this Mac's. It writes no record; publish_part.sh hands
# the part over, and a joining run on GitHub makes the record.
#
# --side b: practice only, a second run beside the first, with its own locks (xcodebuild-b, then sim-04), Simulator, stub and
# evidence folder. Never recorded, never a part, and never with a Gate or a near-key method: those are timed too closely.
#
# To stop it: TERM (or INT) to this script. It ends the running step and starts no other, deletes its
# Simulator, and only then lets go of the locks. --minutes N does the same by itself (never with a record).
# --hold: the long run on this Mac (main, 2026-12-25). Between two methods it can wait instead of ending; without it nothing changes.
#   A planned break: while <evidence root>/<sha>/PAUSE exists, no next method starts. It leaves no red, and it clears no stop.
#   A stop (exit 86): the Simulator goes, what the run left is copied to stop-<n>/, and the run waits for a file GO-ON beside STOPPED
#   that says exactly "go on after <method> (stop <n>)". Only main's word makes one, after both reviewers saw the evidence. Then the next
#   method starts on a new Simulator. The stop stays: its red, STOPPED, and the run's exit 86.
#   Both are in waits.jsonl with their times. TERM and --minutes end a wait like a step; the time waited counts.
# It waits after a method, never inside one.
#
# Runs on a clean worktree at the commit to record. Mac rules (shared machine):
# - one heavy job at a time: the build holds /tmp/hearth-locks/xcodebuild.lock;
# - each Simulator step (setup, each test method) holds the build lock THEN the sim lock, the Mac's
#   one lock order (a Simulator run is a heavy job too); no lock is held between methods;
# - both run under `taskpolicy -b`;
# - a private DerivedData under /Volumes/xHome/DevCache, deleted afterwards (unless --keep); the build and the tests
#   come from the same fresh tree either way. It doesn't start without enough free space (enough_space);
# - a private Simulator, created and deleted by this run.
# Commands only ever reach the loopback stub (127.0.0.1); never production, never the sandbox brain.
#
# Writes releases/ios/<sha>.json (never overwritten) unless --no-record, plus evidence under
# $TAPMATRIX_EVIDENCE_ROOT/<sha>/ (default: hearth-task-artifacts/tap-matrix/runs).
set -euo pipefail

# Review I3: the run builds and tests a fresh detached worktree of the commit (never the caller's
# tree, which may be dirty or move mid-run); the record goes back to the caller's releases/ios/.
# The nested run proves it is the one this outer run made: a nonce only the outer run wrote, outside
# the tree, naming the fresh tree's path (review I-1: TAPMATRIX_FRESH can't be set from outside).
run_id="$(date +%m%d%H%M%S)-$RANDOM"
# bash answers a signal only when its foreground command ends, and a signal reaches one process, not what it
# started (2026-12-22: a stop at 40 minutes ended the outer script alone; the inner one went on to the next
# method). So whatever runs long runs in the background and is waited for, and a stop goes down to it.
child=""
waited() {   # waited <command…>: runs it to its end, or until a stop
  "$@" & child=$!
  local rc=0; wait "$child" || rc=$?
  child=""; return $rc
}
descendants() { local c; for c in $(pgrep -P "$1" 2>/dev/null); do echo "$c"; descendants "$c"; done; }   # each before its own
stop_tree() { stop_pids "$1" $(descendants "$1"); }   # it and everything under it
# stop_pids <pid…>, each before what it started, so none starts a next command: asked first; what is left after 20 s is killed.
# It returns when they are gone: KILL itself returns sooner. After 10 s more it gives up (1), with those still there in $left.
left=""
stop_pids() {
  local all="$*" p i
  for p in $all; do kill -TERM "$p" 2>/dev/null || true; done
  for i in $(seq 1 40); do
    left=""; for p in $all; do ! kill -0 "$p" 2>/dev/null || left="$left $p"; done
    [ -n "$left" ] || return 0
    sleep 0.5
  done
  for p in $left; do kill -KILL "$p" 2>/dev/null || true; done
  for i in $(seq 1 100); do
    left=""; for p in $all; do ! kill -0 "$p" 2>/dev/null || left="$left $p"; done
    [ -n "$left" ] || return 0
    sleep 0.1
  done
  return 1
}
is_lockf() { case "$(ps -o comm= -p "$1" 2>/dev/null)" in lockf|*/lockf|flock|*/flock) return 0 ;; esac; return 1; }
# Everything the running child does, but not the lockf processes nor the shell each holds its lock for: ending
# those lets the locks go while the step still runs (review of 49298319: 5 s, up to 20 s with a deaf xcodebuild).
end_step() {   # end_step <pid>
  local p steps="" held=""
  for p in "$1" $(descendants "$1"); do
    if is_lockf "$p"; then continue; fi
    if is_lockf "$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"; then held=1; continue; fi
    steps="$steps $p"
  done
  if [ -n "$held" ]; then stop_pids $steps; else stop_tree "$1"; fi   # no step under a lock: it only waits for one
}
if [ -z "${TAPMATRIX_FRESH:-}" ]; then
  origin="$(git rev-parse --show-toplevel)"; cd "$origin"; sha="$(git rev-parse HEAD)"
  if [ -n "$(git status --porcelain --untracked-files=all)" ] && ! printf '%s\n' "$@" | grep -qx -- '--no-record'; then
    echo "run.sh: the worktree has changes (tracked or untracked); a record must describe a commit exactly (use --no-record to try)"; exit 2
  fi
  src="/tmp/tapmatrix-src-${sha:0:10}-$run_id"
  git worktree add -q --detach "$src" "$sha"
  echo "TAPMATRIX-DIR $src"; echo "TAPMATRIX-DIR /tmp/tapmatrix-fresh-$run_id"   # what this run made (its tests remove exactly these)
  nonce="$(openssl rand -hex 16)"; umask 077; echo "$nonce $(cd "$src" && pwd -P)" > "/tmp/tapmatrix-fresh-$run_id"
  # A stop is passed on to the nested run, which ends its step and cleans up; this one waits for it, then removes the tree.
  trap '[ -z "$child" ] || kill -TERM "$child" 2>/dev/null' TERM INT
  nested() { cd "$src" && TAPMATRIX_FRESH="$nonce" TAPMATRIX_RUN="$run_id" TAPMATRIX_ORIGIN="$origin" TAPMATRIX_SHA="$sha" \
     exec bash "$src/scripts/tap-matrix/run.sh" "$@"; }
  set +e
  # cd into the fresh tree: the build, the guard, the cases and record.py all come from it (review I-1).
  nested "$@" & child=$!
  wait "$child"; rc=$?
  while kill -0 "$child" 2>/dev/null; do wait "$child"; rc=$?; done   # a stop ends the wait before the nested run is done
  set -e
  rm -f "/tmp/tapmatrix-fresh-$run_id"
  git worktree remove --force "$src" >/dev/null 2>&1 || true
  exit $rc
fi
run_id="${TAPMATRIX_RUN:?}"
repo="$(git rev-parse --show-toplevel)"; cd "$repo"
if [ "$(cat "/tmp/tapmatrix-fresh-$run_id" 2>/dev/null)" != "$TAPMATRIX_FRESH $(pwd -P)" ]; then
  echo "run.sh: not a fresh tree made by this run (TAPMATRIX_FRESH can't be set by hand)"; exit 2
fi
sha="$(git rev-parse HEAD)"; short="${sha:0:10}"
[ "$sha" = "$TAPMATRIX_SHA" ] || { echo "run.sh: the fresh tree is at $sha, not $TAPMATRIX_SHA"; exit 2; }
# The tree is exactly the commit: nothing changed, nothing untracked (ignored build output aside).
tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=all)" ]; }
only=""; record=1; keep=0; hold=0; build=1; scope=""; minutes=""; part=""; side=""
build_lock=xcodebuild; sim_lock=sim-03
while [ $# -gt 0 ]; do
  case "$1" in
    --only) only="$2"; shift 2 ;;
    --no-record) record=0; shift ;;
    --keep) keep=1; shift ;;
    --part) part="$2"; record=0; shift 2 ;;
    --minutes) minutes="$2"; shift 2 ;;
    --side) side="$2"; shift 2 ;;
    --hold) hold=1; shift ;;
    --no-build) build=0; shift ;;   # reuse this commit's DerivedData from an earlier (stopped) run
    # A scoped gate (docs/tap-matrix/scopes.json, owner-approved, one use): only the scope's groups run;
    # every other row is recorded outOfScope. Still a clean gating run.
    --scope) scope="$2"; shift 2 ;;
    *) echo "usage: run.sh [--scope NAME] [--only m1,m2] [--no-record] [--keep] [--no-build] [--minutes N] [--hold] | --part RUN:PART [--minutes N] [--hold]"; exit 2 ;;
  esac
done
# Review item 3: a gating (recorded) run takes no debug or tracing modes. --only, --no-build and every
# override env (slots, list top, device, stub delay) change what or how it tests, so they refuse.
overrides="$(env | { grep -E '^(TAPMATRIX_SLOT_|TAPMATRIX_LOCK_LIST_TOP|TAPMATRIX_DEVICE|STUB_DELAY|TAPMATRIX_ONLY|TAPMATRIX_TRIAL|TAPMATRIX_EVIDENCE_ROOT)' || true; } | cut -d= -f1 | tr '\n' ' ')"
if [ "$record" = 1 ] && { [ -n "$only" ] || [ "$build" = 0 ] || [ -n "$overrides" ]; }; then
  echo "run.sh: a recorded run is a clean run: no --only, no --no-build, no overrides (${overrides:-none}); use --no-record to try"; exit 2
fi
if [ -n "$part" ]; then
  [[ "$part" =~ ^([0-9]+):([1-9][0-9]*)$ ]] || { echo "run.sh: --part takes a GitHub run id and the number of the Mac's part: 77:1"; exit 2; }
  part="${BASH_REMATCH[1]}"; mine="mac-${BASH_REMATCH[2]}"
  # It counts for a record, so it is as clean as a recorded run.
  if [ -n "$only$scope$overrides" ] || [ "$build" = 0 ]; then
    echo "run.sh: a part of a run is clean: no --only, no --scope, no --no-build, no overrides (${overrides:-none})"; exit 2
  fi
fi
if [ -n "$minutes" ]; then
  [[ "$minutes" =~ ^[1-9][0-9]*$ ]] || { echo "run.sh: --minutes takes a whole number of minutes"; exit 2; }
  [ "$record" = 0 ] || { echo "run.sh: a recorded run has no time limit; use --no-record"; exit 2; }
fi
tree_clean || { echo "run.sh: the fresh tree isn't exactly $sha"; exit 2; }
if [ -n "$side" ]; then
  [ "$side" = b ] || { echo "run.sh: --side takes b, the one second place there is"; exit 2; }
  # Its evidence never lies beside the first run's, and it builds nothing: the first run's products are tested.
  if [ "$record" = 1 ] || [ -n "$part$scope" ] || [ "$build" = 1 ] || [ "$keep" = 0 ] || [ "$hold" = 1 ] || [ -z "$only" ] || [ -z "${TAPMATRIX_EVIDENCE_ROOT:-}" ]; then
    echo "run.sh: --side b is practice: only with --no-record --no-build --keep, --only and an evidence folder of its own"; exit 2
  fi
  python3 -I -c '
import json, sys
single = {g["method"] for g in json.load(open(sys.argv[1]))["groups"] if g.get("alone")}
if bad := [m for m in sys.argv[2].split(",") if m in single or m.startswith("testNear")]: sys.exit("run.sh: %s runs with no other run beside it" % bad[0])' \
    docs/tap-matrix/cases.json "$only" || exit 2
  build_lock=xcodebuild-b; sim_lock=sim-04
fi
# PRACTICE ONLY: named cases of ChargePoint's sweeps, without the sweeps. An override, so a recorded run and a part have refused it above.
if [ -n "${TAPMATRIX_ONLY_CASES+set}" ]; then
  python3 -I scripts/tap-matrix/practice_cases.py docs/tap-matrix/cases.json "$only" "$TAPMATRIX_ONLY_CASES" || exit 2
fi
# TRIAL ONLY: a faster way of tapping empty points, tried on named methods. Refused above in a recorded run and a part, like every override.
if [ -n "${TAPMATRIX_TRIAL+set}" ]; then
  case "$TAPMATRIX_TRIAL" in press|groups|press,groups|groups,planted|press,groups,planted) ;; *) echo "run.sh: TAPMATRIX_TRIAL is press, groups or both, and groups may have ,planted; not '$TAPMATRIX_TRIAL'"; exit 2;; esac
  [ -n "$only" ] || { echo "run.sh: TAPMATRIX_TRIAL goes with --only and its methods"; exit 2; }
fi
# A Gate needs a Simulator to itself (another card's widget would read while it taps). Each call makes one: a Gate is the only method it names.
[ -z "$only" ] || python3 -I -c '
import json, sys
single = {g["method"] for g in json.load(open(sys.argv[1]))["groups"] if g.get("alone")}; asked = [m for m in sys.argv[2].split(",") if m]
if len(asked) > 1 and single & set(asked): sys.exit("run.sh: %s needs a Simulator to itself: --only it alone" % sorted(single & set(asked))[0])' \
  docs/tap-matrix/cases.json "$only" || exit 2
if [ -n "$scope" ] && ! python3 -I -c 'import json,sys; a=(json.load(open(sys.argv[1])).get(sys.argv[2]) or {}).get("approval") or {}; sys.exit(0 if a.get("text") and a.get("id") else 1)' docs/tap-matrix/scopes.json "$scope"; then
  echo "run.sh: scope '$scope' has no owner approval in docs/tap-matrix/scopes.json"; exit 2
fi
# Per run (two runs of one commit never share a Simulator or state); the DerivedData per commit.
work="/tmp/tapmatrix-run-$run_id"; dd="/Volumes/xHome/DevCache/tapmatrix-dd/$short"; data="$work/data"; certs="$work/certs"
echo "TAPMATRIX-DIR $work"
runs_root=/Volumes/xHome/Github/hearth-task-artifacts/tap-matrix/runs
evidence="${TAPMATRIX_EVIDENCE_ROOT:-$runs_root}/$short"; pause_file="$evidence/PAUSE"   # one place for all parts of a split run
device_type="${TAPMATRIX_DEVICE:-iPhone 17 Pro}"
partdir=""
if [ -n "$part" ]; then
  # Each attempt keeps its own folder, a stopped one too: the joining run sees them all (ci_assemble.py, rules 6 and 7).
  dd="/Volumes/xHome/DevCache/tapmatrix-dd/part-$part-$run_id"
  parts_so_far="$evidence/part-$part"; evidence="$parts_so_far/$mine"; mkdir -p "$evidence"; attempt=1
  while ! mkdir "$evidence/attempt-$attempt" 2>/dev/null; do attempt=$((attempt + 1)); done
  evidence="$evidence/attempt-$attempt"; partdir="$evidence"
fi
# A void run's mark and results stay where they are, and no other run starts beside them: they would be taken for its own.
if [ -e "$evidence/VOID.txt" ] || [ -e "$evidence/results.void.jsonl" ]; then
  echo "run.sh: $evidence holds a void run's results. Keep them: rename that folder, then start again"; exit 2
fi
# Nor beside a stop: a command nobody declared is read by the reviewer before anything is tapped again.
if [ -e "$evidence/STOPPED" ]; then
  echo "run.sh: $evidence/STOPPED: a tap sent a command no case declares. The reviewer first; then rename that folder"; exit 2
fi
mkdir -p "$work" "$evidence" /tmp/hearth-locks
results="$evidence/results.jsonl"; : > "$results"
started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
log() { echo "[tap-matrix $(date +%H:%M:%S)] $*"; }
# However it ends: the timer goes, and the Simulator if one was made (a no-op before that).
timer=""; session=0
# What every run here found stays, each in a folder of its own, wherever its evidence goes: a later split run of this
# commit has to name it (ci_runs.py history). A part's own folder is that already. The Simulator starts only after it exists.
ledger=""
keep_ledger() {
  [ -n "$ledger" ] || return 0
  cp "$evidence"/results*.jsonl "$ledger/" 2>/dev/null || true; cp "$work"/methods.jsonl "$work"/runner-*.jsonl "$ledger/" 2>/dev/null || true
  touch "$ledger/results.jsonl" "$ledger/methods.jsonl"
  python3 -I scripts/tap-matrix/ci_part.py local --dir "$ledger" --expected "$work/expected-methods.txt" --sha "$sha" --started "$started" $([ ! -f "$evidence/VOID.txt" ] || echo --void)
}
finish() {
  [ -z "$timer" ] || stop_tree "$timer" || log "the time limit's timer is still there:$left"
  timer=""
  [ "$session" = 0 ] || bash scripts/tap-matrix/sim_session.sh teardown; session=0
  [ -s "$stopping" ] || rm -rf "$work/products"   # the build's copy; it stays while a step that couldn't be ended may still read it
  keep_ledger
  # Before part.json there was no Simulator, so nothing was tapped: that was no attempt at the part.
  [ -z "$partdir" ] || [ -f "$partdir/part.json" ] || rm -rf "$partdir"
}
# A stop: the running step with everything under it, then the Simulator, then the locks. No later step starts.
# While $stopping exists, the shell under lockf keeps the locks and starts nothing.
# A step that can't be ended may still use the Simulator: that is left in place, and the locks stay taken until the step is gone.
stopping="$work/stopping"
hold_lock() {   # hold_lock <stopping> <run's pid>: what the shell under lockf does before it lets go. $stopping names a step that couldn't be ended
  local p busy
  while [ -e "$1" ]; do
    busy=""; ! kill -0 "$2" 2>/dev/null || busy=1
    for p in $(cat "$1" 2>/dev/null); do case "$(ps -o stat= -p "$p" 2>/dev/null)" in ""|Z*) ;; *) busy=1 ;; esac; done   # Z: dead already
    [ -n "$busy" ] || return 0
    sleep 0.2
  done
}
export -f hold_lock
stop_failed() {   # stop_failed <pid…>
  local who
  log "STOP FAILED: still there 10 s after they were killed:"
  ps -o pid=,ppid=,stat=,args= -p "$(echo "$*" | tr -s ' ' ,)" 2>/dev/null | cut -c1-200 || true
  for who in "$build_lock" "$sim_lock"; do
    ! grep -q "^tap-matrix.*$short" "/tmp/hearth-locks/$who.who" 2>/dev/null || echo "tap-matrix $short: held by a step that couldn't be ended ($*)" > "/tmp/hearth-locks/$who.who"
  done
}
stopped() {
  trap '' TERM INT; trap - EXIT
  local i who stuck="" end=143
  log "stopped${minutes:+ (limit: $minutes minutes)}: ending the running step"
  : > "$stopping"
  [ -z "$child" ] || end_step "$child" || stuck="$left"
  # What the step already wrote is kept (it isn't a result: a method cut short has none).
  mkdir -p "$evidence/logs"; cp "$work"/runner-*.jsonl "$work"/test-*.log "$evidence/logs/" 2>/dev/null || true
  # What the method had sent by then is judged now (stop_rule.py): nobody does it later, and the next start would tap on.
  if [ -n "${running:-}" ] && ! bash scripts/tap-matrix/sim_session.sh cut "$running"; then
    end=86; log "STOPPED: $running was cut short after a tap sent a command no case declares; $evidence/STOPPED says which"
    [ -z "$partdir" ] || cp "$work/methods.jsonl" "$partdir/methods.jsonl" 2>/dev/null || true
  fi
  if [ -n "${resting:-}" ] && ! bash scripts/tap-matrix/sim_session.sh late; then   # ended in a planned break: what came in it is judged now, too
    end=86; log "STOPPED after $resting, in the break: the home got a command no case declares; $evidence/STOPPED says which"
    [ -z "$partdir" ] || cp "$work/methods.jsonl" "$partdir/methods.jsonl" 2>/dev/null || true
  fi
  [ "${session_rc:-0}" != 86 ] && [ ! -s "$evidence/STOPPED" ] || end=86   # ended while it waited after a stop, or after it went on from one
  if [ -n "$stuck" ]; then
    echo "$stuck" > "$stopping"; stop_failed $stuck; session=0
    finish || log "stopped: the rest of the clean-up failed"
    log "its Simulator (tapmatrix-$run_id) and its stub are left in place; its locks stay taken until those processes are gone"
    [ $end = 86 ] && exit 86; exit 1
  fi
  [ -z "$(find "$work" -maxdepth 1 -name '*.xcresult' | head -1)" ] || log "stopped: the cut-off method's unfinished result bundle stays in $work"
  finish || log "stopped: the clean-up failed"
  rm -f "$stopping"
  if [ -n "$child" ]; then
    for i in $(seq 1 20); do kill -0 "$child" 2>/dev/null || break; sleep 0.5; done   # the lock's shell ends, then lockf
    ! kill -0 "$child" 2>/dev/null || stop_tree "$child" || { stop_failed $left; [ $end = 86 ] && exit 86; exit 1; }
  fi
  for who in "$build_lock" "$sim_lock"; do   # a killed shell can't write that it let go
    if grep -q "^tap-matrix.*$short" "/tmp/hearth-locks/$who.who" 2>/dev/null; then echo "free (tap-matrix $short stopped $(date +%H:%M:%S))" > "/tmp/hearth-locks/$who.who"; fi
  done
  log "stopped: nothing of this run is left running"
  exit $end
}
trap stopped TERM INT; trap finish EXIT
if [ -n "$minutes" ]; then ( sleep $((minutes * 60)); kill -TERM $$ ) & timer=$!; fi

# 1. The guard (fails closed before any build).
python3 -I scripts/tap-matrix/coverage.py --json "$work/coverage.json" | tail -3
python3 -I scripts/tap-matrix/cases.py --check
python3 -I scripts/tap-matrix/table.py --check
tree_clean || { log "the tree changed while the guard ran: not exactly $sha"; exit 2; }

# The toolchain is read before the build and must stay the same to the end (2026-12-22: the App Store
# replaced Xcode mid-build). A change voids the run: no record, exit 4, its DerivedData (built by a mix)
# deleted, its results set aside. Void is neither a pass nor a test failure.
toolchain="$(python3 -I scripts/tap-matrix/toolchain.py versions)" || { log "can't tell which Xcode this is; not started"; exit 1; }
log "toolchain: $toolchain"
# A record counts only for a build by the release's Xcode (release_xcode.py). --part tests GitHub's build, which is.
if [ -z "$part" ] && ! other="$(python3 -I scripts/tap-matrix/release_xcode.py --built-by "$toolchain")"; then
  log "THIS RUN CAN'T COUNT FOR A RELEASE: ${other#release_xcode: }. For one that counts: tap-matrix-sim.yml, with or without this Mac's part"
  [ "$record" = 0 ] || { log "a recorded run would be refused by the gate; not started (--no-record to try)"; exit 2; }
fi
[ "$record" = 0 ] || log "its record is one PR's own proof; a release counts only on tap-matrix-sim.yml's"
# Free space, before anything is built. The Simulator and its temporary files must be on the Mac's own disk
# (simctl can't use another volume); the build and the evidence are on xHome. A disk that fills mid-run fails
# taps for no reason of the app's, and a recorded run can't be resumed.
enough_space() {   # enough_space <dir> <GB needed>
  local free; free="$(df -Pk "$1" 2>/dev/null | awk 'NR == 2 { print int($4 / 1048576) }')"
  [ "${free:-0}" -ge "$2" ] || { log "not started: $1 has ${free:-no} GB free, this run needs $2 GB"; return 1; }
}
[ -d /Volumes/xHome/DevCache ] || { log "not started: /Volumes/xHome/DevCache isn't there (is the disk mounted?)"; exit 1; }
enough_space /tmp 10 && enough_space /Volumes/xHome/DevCache 30 && enough_space "$evidence" 30 || exit 1
python3 -I scripts/tap-matrix/toolchain.py simctl --within 60 || { log "simctl isn't usable; not started"; exit 1; }
same_toolchain() {   # same_toolchain <when>: returns only if nothing changed
  local now; now="$(python3 -I scripts/tap-matrix/toolchain.py versions 2>&1)" || now="unreadable: $now"
  [ "$now" = "$toolchain" ] && return 0
  printf 'RUN VOID %s: the toolchain changed during the run\nwas: %s\nnow: %s\n' "$1" "$toolchain" "$now" | tee "$evidence/VOID.txt"
  mv "$results" "$evidence/results.void.jsonl"
  [ "${session_rc:-0}" != 86 ] || { rm -rf "$dd"; exit 86; }   # it went on after a stop, which stays its exit; VOID.txt says the rest
  rm -rf "$dd"
  exit 4
}

# 2. Build (one heavy job).
# Every heavy step takes the build lock, THEN the sim lock (the Mac's one order: never the reverse).
heavy() {   # heavy <who> <command…>
  # The build lock first; the sim lock is only TRIED (-t 0). If another lane holds the Simulator, the
  # build lock is let go at once and the step retries in 30 s, so a long sim job elsewhere never
  # leaves the build lock held by a waiter (2026-12-20: a 2 h rail audit held sim-03 alone).
  local who="$1"; shift
  while :; do
    waited lockf -k "/tmp/hearth-locks/$build_lock.lock" lockf -k -t 0 "/tmp/hearth-locks/$sim_lock.lock" bash -c '
      stopping="$1"; run="$2"; b="/tmp/hearth-locks/$3.who"; s="/tmp/hearth-locks/$4.who"; shift 4
      [ ! -e "$stopping" ] || exit 143
      echo "$0 (held $(date +%H:%M:%S))" | tee "$b" > "$s"
      "$@"; rc=$?
      hold_lock "$stopping" "$run"   # a stop: until the Simulator is deleted
      echo "free ($0 released $(date +%H:%M:%S))" | tee "$b" > "$s"
      [ $rc -eq 75 ] && rc=1   # never mistaken for "the sim lock was busy"
      exit $rc' "$who" "$stopping" $$ "$build_lock" "$sim_lock" "$@"
    local rc=$?
    [ $rc -eq 75 ] || return $rc   # 75: lockf -t 0 found the sim lock busy
    waited sleep 30
  done
}
if [ -n "$part" ]; then
  bash scripts/tap-matrix/fetch_ci_build.sh "$part" "$sha" "$work/run" "$dd" "$runs_root/$short/build-$part" || { log "run $part's build can't be used"; exit 1; }
  python3 -I scripts/tap-matrix/ci_part.py ready --plan "$work/run/plan.json" --part "$mine" --dir "$parts_so_far" || { log "$mine can't start"; exit 1; }
  # A repeat's reasons are written now, before its Simulator and its first tap.
  python3 -I scripts/tap-matrix/ci_part.py repeat --part "$mine" --dir "$parts_so_far" --attempt "$attempt" || { log "$mine can't be repeated"; exit 1; }
  scope="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["scope"])' "$work/run/plan.json")"
elif [ "$build" = 1 ]; then
xcodegen generate --quiet
log "build (waiting for the build lock)"
waited lockf -k /tmp/hearth-locks/xcodebuild.lock bash -c "
  [ ! -e '$stopping' ] || exit 143
  echo \"tap-matrix build $short (held \$(date +%H:%M:%S))\" > /tmp/hearth-locks/xcodebuild.who
  taskpolicy -b xcodebuild build-for-testing -project Hearth.xcodeproj -scheme HearthTapMatrix \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath '$dd' \
    -skipMacroValidation -skipPackagePluginValidation > '$work/build.log' 2>&1
  rc=\$?; hold_lock '$stopping' $$; echo \"free (tap-matrix $short released \$(date +%H:%M:%S))\" > /tmp/hearth-locks/xcodebuild.who; exit \$rc" || true   # the log says whether it built
same_toolchain "after the build"   # first: a swap mid-build looks like a build failure
grep -q "TEST BUILD SUCCEEDED" "$work/build.log" || { grep -E "error:" "$work/build.log" | head -20; log "build failed"; exit 1; }
# C1: the products say which commit (and tree) they were built from; a record needs them to match.
printf '{"sha":"%s","tree":"%s"}\n' "$sha" "$(git rev-parse "$sha^{tree}")" > "$dd/tapmatrix-built-from.json"
fi
# Whatever a Simulator, simctl or a test reads lies on the internal disk: macOS can hold up a Simulator's reads from another
# volume without an end (2026-12-24). So the products are copied beside the run's certificates, whole (the .xctestrun names
# its bundles from its own folder), checked against the build, and deleted with the Simulator.
products="$work/products"
cp -R "$dd/Build/Products" "$products" && diff -rq "$dd/Build/Products" "$products" || { log "not started: the build's copy on the internal disk isn't the build"; exit 1; }
[ -z "$(find "$products" -type l -lname '/*' | head -1)" ] || { log "not started: the build has a link to a fixed path, which may lead off the internal disk"; exit 1; }
app="$(find "$products/Debug-iphonesimulator" -maxdepth 1 -name Hearth.app | head -1)"
xctestrun="$(find "$products" -maxdepth 1 -name 'HearthTapMatrix_*.xctestrun' | head -1)"
xcode="$toolchain"

# A scoped run taps only the scope's rows (scope_rows.py; the others are listed as not tapped). Always
# set here, so nothing from outside can make a full run skip a row.
TAPMATRIX_SCOPE_ROWS=""
if [ -n "$scope" ]; then
  TAPMATRIX_SCOPE_ROWS="$work/scope-rows.json"
  python3 -I scripts/tap-matrix/scope_rows.py "$scope" "$TAPMATRIX_SCOPE_ROWS" || { log "the scope's rows can't be read"; exit 2; }
fi
export TAPMATRIX_SCOPE_ROWS

# 3. The Simulator session (its own lock), torn down whatever happens.
export TAPMATRIX_WORK="$work" TAPMATRIX_APP="$app" TAPMATRIX_XCTESTRUN="$xctestrun" TAPMATRIX_RESULTS_FILE="$results" \
       TAPMATRIX_EVIDENCE="$evidence" TAPMATRIX_ONLY="$only" TAPMATRIX_DEVICE="$device_type" TAPMATRIX_SHORT="$short" TAPMATRIX_RUN="$run_id"
# The Simulator steps: setup, each method, teardown. Each heavy step holds both locks (build, then
# sim) for its own length only, so other lanes interleave and no lock order is ever inverted.
methods="$(python3 -I -c '
import json,sys
d=json.load(open(sys.argv[1])); seen=[]
only=[m for m in sys.argv[2].split(",") if m]
for g in d["groups"]:
    # Probes (surface "probe") are experiments, never part of a full or scoped run: --only names them.
    # Nor are the repeats of the near-key proof (proofOnly, QA-177).
    if (g["surface"] == "probe" or g.get("proofOnly")) and g["method"] not in only: continue
    if g["method"] not in seen: seen.append(g["method"])
if sys.argv[3]:   # a scope: the methods of its groups (by surface, or named)
    sc=json.load(open(sys.argv[4]))[sys.argv[3]]
    keep={g["method"] for g in d["groups"] if g["surface"] in sc.get("surfaces",[]) or g["id"] in sc.get("groups",[])}
    seen=[m for m in seen if m in keep]
# --only keeps the order it was given (a debug run puts what matters first); a full run keeps the table order.
print("\n".join([m for m in only if m in seen] if only else seen))' docs/tap-matrix/cases.json "$only" "$scope" docs/tap-matrix/scopes.json)"
part_note() {   # part.json as it is now (ci_part.py); $1: whether the tree is still exactly the commit
  [ -z "$partdir" ] || python3 -I scripts/tap-matrix/ci_part.py write --plan "$work/run/plan.json" --part "$mine" --build "$work/run/build.json" \
    --dir "$partdir" --attempt "$attempt" --run-id "$part" --toolchain "$toolchain" --runtime "$(cat "$work/runtime-build" 2>/dev/null || echo unknown)" \
    --device "$device_type" --host "mac" --overrides "$overrides" --tree-clean "$(tree_clean && echo true || echo false)" --started "$started"
}
# The harness's own self-tests run first, every run: a resolver, Lock Screen judge or OCR fault fails it.
methods="testSelfResolver testSelfEvidence testSelfLockJudge testSelfCardJudge testSelfStubLog testSelfScreenText testSelfWorking testSelfNear $methods"
if [ -n "$part" ]; then methods="$(python3 -I scripts/tap-matrix/ci_part.py methods --plan "$work/run/plan.json" --part "$mine")"; fi
printf '%s\n' $methods > "$work/expected-methods.txt"; rm -f "$work/methods.jsonl"
[ -z "$partdir" ] || touch "$partdir/results.jsonl" "$partdir/methods.jsonl"   # a missing one later is a fault, not "nothing ran"
part_note
if [ -z "$partdir" ]; then ledger="$runs_root/$short/local-$run_id"; mkdir -p "$ledger"; keep_ledger; fi
session=1   # from here a Simulator may exist: every end deletes it (finish)
set +e
session_rc=0
start_session() {
  log "Simulator setup (waiting for the build lock, then the sim lock)"
  heavy "tap-matrix $short setup" bash scripts/tap-matrix/sim_session.sh setup || { same_toolchain "at the Simulator setup"; log "setup failed"; return 1; }
  bash scripts/tap-matrix/sim_session.sh stub || { log "stub failed"; return 1; }
}
hold_poll=5; hold_late=30   # s: between two looks for a file; for a command still on its way when a method stopped the run
stops=0
wait_note() {   # wait_note <break|stop> <began|ended> <method before it>
  printf '{"wait": "%s", "event": "%s", "after": "%s", "at": "%s"}\n' "$1" "$2" "$3" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$evidence/waits.jsonl"
}
save_state() { if [ -n "$partdir" ]; then cp "$work/methods.jsonl" "$partdir/methods.jsonl" 2>/dev/null; part_note; else keep_ledger; fi; }
planned_break() {   # planned_break <method before it, or nothing>: 86 = the home got a command no case declares meanwhile
  [ "$hold" = 1 ] && [ -e "$pause_file" ] || return 0
  wait_note break began "$1"; log "BREAK after ${1:-the build}: the next method starts once $pause_file is gone"
  resting="$1"; while [ -e "$pause_file" ]; do waited sleep "$hold_poll"; done
  wait_note break ended "$1"; log "the break is over"
  [ -z "$1" ] || bash scripts/tap-matrix/sim_session.sh late || { resting=""; return 86; }
  resting=""
}
go_on_after() {   # go_on_after <method that stopped the run>: 0 = the word came and a new Simulator is up; else the run ends here
  [ "$hold" = 1 ] || return 1
  stops=$((stops + 1)); local kept="$evidence/stop-$stops" word="go on after $1 (stop $stops)" go="$evidence/GO-ON"
  waited sleep "$hold_late"
  local gone; gone="$(bash scripts/tap-matrix/sim_session.sh teardown 2>&1)"; session=0; [ -z "$gone" ] || echo "$gone"
  bash scripts/tap-matrix/sim_session.sh late || true   # what still came by then belongs to this stop: the next stub reads on behind it
  save_state
  mkdir "$kept" && cp "$evidence/STOPPED" "$results" "$work/methods.jsonl" "$kept/" || { log "the stop's evidence can't be kept: no going on"; return 1; }
  cp "$evidence/stub-log.jsonl" "$work"/runner-*.jsonl "$kept/" 2>/dev/null
  [ ! -d "$evidence/shots" ] || mv "$evidence/shots" "$kept/shots"
  [ ! -e "$go" ] || mv "$go" "$kept/GO-ON.too-early"   # written before anybody saw this stop
  ! grep -q "is LEFT" <<< "$gone" || { log "the stopped run's Simulator is still there: no new one beside it, no going on"; return 1; }
  wait_note stop began "$1"; log "WAITING after the stop: $kept is for both reviewers. It goes on only when $go says: $word"
  while :; do
    if [ -e "$go" ]; then
      if [ "$(cat "$go")" = "$word" ]; then mv "$go" "$kept/GO-ON"; break; fi
      mv "$go" "$kept/GO-ON.refused-$(date +%H%M%S)"; log "a GO-ON that doesn't say exactly '$word' was refused"
    fi
    waited sleep "$hold_poll"
  done
  wait_note stop ended "$1"; log "going on after $1 (stop $stops): the stop and its red stay, this run ends with 86"
  session=1; start_session
}
planned_break ""
start_session || exit 1
before=""; ended=""   # ended: the run stopped and doesn't go on
for m in $methods; do
  planned_break "$before" || { session_rc=86; log "STOPPED after $before, in the break: the home got a command no case declares; $evidence/STOPPED says which"; go_on_after "$before" || { ended=1; break; }; }
  same_toolchain "before $m"
  running="$m"; heavy "tap-matrix $short $m" bash scripts/tap-matrix/sim_session.sh method "$m"; method_rc=$?; running=""; before="$m"; [ $method_rc = 0 ] || [ $session_rc = 86 ] || session_rc=1
  save_state
  # A command to the lock, the alarm, the garage or the charger that no case declares (stop_rule.py): nothing more is tapped, whoever watches.
  if [ $method_rc = 86 ]; then session_rc=86; log "STOPPED after $m: a tap sent a command no case declares; $evidence/STOPPED says which"; [ "$m" != "${methods##*[[:space:]]}" ] && go_on_after "$m" || { ended=1; break; }; fi
done
if [ -z "$ended" ]; then   # after a stop the toolchain is no matter any more: nothing may turn the 86 into something else
  bash scripts/tap-matrix/sim_session.sh late || { session_rc=86; log "STOPPED after the last method: the home got a command no case declares; $evidence/STOPPED says which"; }
  [ -z "$partdir" ] || cp "$work/methods.jsonl" "$partdir/methods.jsonl" 2>/dev/null
fi
[ $session_rc = 86 ] || same_toolchain "at the end"
finish; trap - EXIT
[ $session_rc != 86 ] || trap 'exit 86' EXIT   # a red record's own exit, too
set -e
runtime="$(cat "$work/runtime" 2>/dev/null | sed 's/.*SimRuntime.//' || echo unknown)"

if [ -n "$partdir" ]; then
  part_note
  [ "$keep" = 1 ] || rm -rf "$dd"
  log "$mine of run $part done (session exit $session_rc), attempt $attempt: $partdir"
  log "when every part is done, hand them over: bash scripts/tap-matrix/publish_part.sh $part"
  exit "$session_rc"
fi

# 4. The record, bound to the build it tested (C1): the commit and tree the products were built from,
# and the hashes of the app, the widget extension and the test bundle that ran.
python3 -I scripts/tap-matrix/build_identity.py --dd "$dd" --out "$work/build.json"
clean=true; { [ -n "$only" ] || [ "$build" = 0 ] || [ -n "$overrides" ]; } && clean=false
# Review I3: still exactly the commit after the build and the run (HEAD, tracked and untracked files).
tree_clean || { log "the tree changed during the run (HEAD or files): the record can't be clean"; clean=false; }
printf '{"clean":%s,"only":"%s","noBuild":%s,"overrides":"%s","scope":"%s","freshTree":true}\n' "$clean" "$only" "$([ "$build" = 0 ] && echo true || echo false)" "${overrides% }" "$scope" > "$work/mode.json"
if [ "$record" = 1 ]; then
  python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$results" --coverage "$work/coverage.json" \
    --out "$TAPMATRIX_ORIGIN/releases/ios/$sha.json" --xcode "$xcode" --build-xcode "${xcode%%, CoreSimulator*}" --runtime "$runtime" --device "$device_type" \
    --evidence "$evidence" --started "$started" --configs "Debug-simulator" --build "$work/build.json" --mode "$work/mode.json" --scope "$scope" \
    --methods "$work/methods.jsonl" --expected-methods "$work/expected-methods.txt"
  cp "$TAPMATRIX_ORIGIN/releases/ios/$sha.json" "$evidence/record.json"
else
  python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$results" --coverage "$work/coverage.json" \
    --out "$evidence/record-$(date +%H%M%S).json" --xcode "$xcode" --build-xcode "${xcode%%, CoreSimulator*}" --runtime "$runtime" --device "$device_type" \
    --evidence "$evidence" --started "$started" --configs "Debug-simulator" --build "$work/build.json" --mode "$work/mode.json" --scope "$scope" \
    --methods "$work/methods.jsonl" --expected-methods "$work/expected-methods.txt"
fi
[ "$keep" = 1 ] || rm -rf "$dd"
log "done (session exit $session_rc); evidence in $evidence"
exit "$session_rc"
