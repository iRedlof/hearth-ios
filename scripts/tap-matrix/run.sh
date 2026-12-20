#!/bin/bash
# The tap matrix's Simulator run (docs/tap-matrix/plan.md §4) and its pass record (§5).
#
#   scripts/tap-matrix/run.sh [--only testMethod[,testMethod…]] [--no-record] [--keep]
#
# Runs on a clean worktree at the commit to record. Mac rules (shared machine):
# - one heavy job at a time: the build holds /tmp/hearth-locks/xcodebuild.lock;
# - the Simulator run holds the build lock too (it is a heavy job), and /tmp/hearth-locks/sim-03.lock;
# - both run under `taskpolicy -b`;
# - a private DerivedData under /tmp, deleted afterwards (unless --keep);
# - a private Simulator, created and deleted by this run.
# Commands only ever reach the loopback stub (127.0.0.1); never production, never the sandbox brain.
#
# Writes releases/ios/<sha>.json (never overwritten) unless --no-record, plus evidence under
# $TAPMATRIX_EVIDENCE_ROOT/<sha>/ (default: hearth-task-artifacts/tap-matrix/runs).
set -euo pipefail

repo="$(git rev-parse --show-toplevel)"; cd "$repo"
sha="$(git rev-parse HEAD)"; short="${sha:0:10}"
only=""; record=1; keep=0
while [ $# -gt 0 ]; do
  case "$1" in
    --only) only="$2"; shift 2 ;;
    --no-record) record=0; shift ;;
    --keep) keep=1; shift ;;
    *) echo "usage: run.sh [--only m1,m2] [--no-record] [--keep]"; exit 2 ;;
  esac
done
if [ -n "$(git status --porcelain --untracked-files=no)" ] && [ "$record" = 1 ]; then
  echo "run.sh: the worktree has changes; a record must describe a commit exactly (use --no-record to try)"; exit 2
fi
work="/tmp/tapmatrix-run-$short"; dd="$work/dd"; data="$work/data"; certs="$work/certs"
evidence="${TAPMATRIX_EVIDENCE_ROOT:-/Volumes/xHome/Github/hearth-task-artifacts/tap-matrix/runs}/$short"
device_type="${TAPMATRIX_DEVICE:-iPhone 17 Pro}"
mkdir -p "$work" "$evidence" /tmp/hearth-locks
results="$evidence/results.jsonl"; : > "$results"
started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
log() { echo "[tap-matrix $(date +%H:%M:%S)] $*"; }

# 1. The guard (fails closed before any build).
python3 -I scripts/tap-matrix/coverage.py --json "$work/coverage.json" | tail -3
python3 -I scripts/tap-matrix/cases.py --check
python3 -I scripts/tap-matrix/table.py --check

# 2. Build (one heavy job).
xcodegen generate --quiet
log "build (waiting for the build lock)"
lockf -k /tmp/hearth-locks/xcodebuild.lock bash -c "
  echo 'tap-matrix build $short (held \$(date +%H:%M:%S))' > /tmp/hearth-locks/xcodebuild.who
  taskpolicy -b xcodebuild build-for-testing -project Hearth.xcodeproj -scheme HearthTapMatrix \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath '$dd' \
    -skipMacroValidation -skipPackagePluginValidation > '$work/build.log' 2>&1
  rc=\$?; echo 'free (tap-matrix $short released \$(date +%H:%M:%S))' > /tmp/hearth-locks/xcodebuild.who; exit \$rc"
grep -q "TEST BUILD SUCCEEDED" "$work/build.log" || { grep -E "error:" "$work/build.log" | head -20; log "build failed"; exit 1; }
app="$(find "$dd/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name Hearth.app | head -1)"
xctestrun="$(find "$dd/Build/Products" -maxdepth 1 -name 'HearthTapMatrix_*.xctestrun' | head -1)"
xcode="$(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')"

# 3. The Simulator session (its own lock), torn down whatever happens.
export TAPMATRIX_WORK="$work" TAPMATRIX_APP="$app" TAPMATRIX_XCTESTRUN="$xctestrun" TAPMATRIX_RESULTS_FILE="$results" \
       TAPMATRIX_EVIDENCE="$evidence" TAPMATRIX_ONLY="$only" TAPMATRIX_DEVICE="$device_type" TAPMATRIX_SHORT="$short"
# A Simulator test run is a heavy job too (Mac rule 2026-12-20: the iOS lanes run ONE heavy job,
# leaving a slot for Android): it holds the build lock and the sim lock for its whole length.
log "Simulator session (waiting for the build lock, then the sim lock)"
set +e
lockf -k /tmp/hearth-locks/xcodebuild.lock bash -c "
  echo 'tap-matrix Simulator run $short (held \$(date +%H:%M:%S))' > /tmp/hearth-locks/xcodebuild.who
  lockf -k /tmp/hearth-locks/sim-03.lock bash scripts/tap-matrix/sim_session.sh
  rc=\$?; echo 'free (tap-matrix $short released \$(date +%H:%M:%S))' > /tmp/hearth-locks/xcodebuild.who; exit \$rc"
session_rc=$?
set -e
runtime="$(cat "$work/runtime" 2>/dev/null || echo unknown)"

# 4. The record.
if [ "$record" = 1 ]; then
  python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$results" --coverage "$work/coverage.json" \
    --out "releases/ios/$sha.json" --xcode "$xcode" --runtime "$runtime" --device "$device_type" \
    --evidence "$evidence" --started "$started" --configs "Debug-simulator"
  cp "releases/ios/$sha.json" "$evidence/record.json"
else
  python3 -I scripts/tap-matrix/record.py --sha "$sha" --results "$results" --coverage "$work/coverage.json" \
    --out "$evidence/record-$(date +%H%M%S).json" --xcode "$xcode" --runtime "$runtime" --device "$device_type" \
    --evidence "$evidence" --started "$started" --configs "Debug-simulator"
fi
[ "$keep" = 1 ] || rm -rf "$dd"
log "done (session exit $session_rc); evidence in $evidence"
exit "$session_rc"
