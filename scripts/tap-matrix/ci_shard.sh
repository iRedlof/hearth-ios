#!/bin/bash
# One shard of the hosted tap-matrix run (.github/workflows/tap-matrix-sim.yml), on a fresh GitHub-hosted
# macOS runner: the same Simulator steps as run.sh (sim_session.sh), for this shard's methods, in chunks, so
# the workflow can upload what is done between them and a runner that is stopped doesn't lose everything.
#
#   ci_shard.sh chunk <c> <of> <plan.json> <shard index> <products dir> <identity dir> <out dir>
#   ci_shard.sh setup <c> <of> <plan.json> …   the same arguments: only what comes before the first method, as a step of its own, so that how
#                                      long it took can be read while the shard still runs. chunk 1 makes it itself when it wasn't made
#   ci_shard.sh end <out dir>          the stub stopped, the Simulator deleted (run however the chunks ended)
#
# The first chunk fails closed before any Simulator step unless the checkout is exactly the plan's commit
# and the downloaded products are the build job's (ci_part.py products).
# The runner is single-tenant and ephemeral, so run.sh's shared-Mac locks don't apply here.
# Commands only ever reach the loopback stub (127.0.0.1), as on the Mac.
#
# A chunk's exit says whether its methods were RUN, never what they found: a red tap is in results.jsonl and
# fails the record, and a finished shard passes its job. So "re-run failed jobs" can only repeat a shard that
# was dropped or stopped, never one that found something (ci_assemble.py refuses that too).
# A method whose machine doesn't get calm after its restart (settle.sh) is NOT RUN, and ends the shard: only a stop.
# Writes <out>/results.jsonl, methods.jsonl, timings.jsonl, settle.jsonl and part.json after every method; evidence in <out>/evidence-<c>.
set -euo pipefail
# Practice only (practice_cases.py): never on GitHub, whose results can count.
[ -z "${TAPMATRIX_ONLY_CASES+set}" ] || { echo "ci_shard: TAPMATRIX_ONLY_CASES is for practice on the Mac only"; exit 2; }
[ -z "${TAPMATRIX_TRIAL+set}" ] || { echo "ci_shard: TAPMATRIX_TRIAL is for practice on the Mac only"; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"; cd "$repo"
if [ "$1" = end ]; then
  out="$2"; [ -f "$out/session.env" ] || exit 0   # no Simulator was asked for
  . "$out/session.env"
  bash "$here/sim_session.sh" teardown
  exit 0
fi
[ "$1" = chunk ] || [ "$1" = setup ] || { echo "usage: ci_shard.sh chunk … | end …"; exit 2; }
mode="$1"; chunk="$2"; chunks="$3"; plan="$4"; index="$5"; dd="$6"; identity="$7"; out="$8"
log() { echo "[tap-matrix shard $index, chunk $chunk/$chunks $(date +%H:%M:%S)] $*"; }
field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"; }
sha="$(field "$plan" sha)"; scope="$(field "$plan" scope)"; device_type="iPhone 17 Pro"   # run.sh's default; no override
tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=all)" ]; }
tree_clean || { log "the checkout isn't exactly $sha (HEAD $(git rev-parse HEAD), or files changed)"; exit 2; }
methods="$(python3 -I "$here/ci_part.py" methods --plan "$plan" --part "$index")"
work="$out/work"; results="$out/results.jsonl"
overrides="$(env | { grep -E '^(TAPMATRIX_SLOT_|TAPMATRIX_LOCK_LIST_TOP|TAPMATRIX_DEVICE|STUB_DELAY|TAPMATRIX_ONLY|TAPMATRIX_EVIDENCE_ROOT)' || true; } | cut -d= -f1 | tr '\n' ' ')"
if [ "$chunk" = 1 ] && [ ! -e "$out/setup.ok" ]; then
  mkdir -p "$out" "$work"; : > "$results"; : > "$out/timings.jsonl"; : > "$out/methods.jsonl"
  date -u +%Y-%m-%dT%H:%M:%SZ > "$out/started"; printf '%s\n' $methods > "$work/expected-methods.txt"
  python3 -I "$here/ci_part.py" products --plan "$plan" --build "$identity/build.json" --dd "$dd" \
    || { log "the products aren't the build job's build of $sha"; exit 2; }
  app="$(find "$dd/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name Hearth.app | head -1)"
  xctestrun="$(find "$dd/Build/Products" -maxdepth 1 -name 'HearthTapMatrix_*.xctestrun' | head -1)"
  [ -n "$app" ] && [ -n "$xctestrun" ] || { log "no app or xctestrun in the products"; exit 2; }
  scope_rows=""
  if [ -n "$scope" ]; then scope_rows="$work/scope-rows.json"; python3 -I "$here/scope_rows.py" "$scope" "$scope_rows"; fi
  cat > "$out/session.env" <<ENV
export TAPMATRIX_WORK="$work" TAPMATRIX_APP="$app" TAPMATRIX_XCTESTRUN="$xctestrun" TAPMATRIX_RESULTS_FILE="$results"
export TAPMATRIX_ONLY="" TAPMATRIX_DEVICE="$device_type" TAPMATRIX_SHORT="${sha:0:10}" TAPMATRIX_SCOPE_ROWS="$scope_rows"
export TAPMATRIX_RUN="gh${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-s$index" TAPMATRIX_EVIDENCE="$out/evidence-1"
ENV
fi
. "$out/session.env"
export TAPMATRIX_EVIDENCE="$out/evidence-$chunk"; mkdir -p "$TAPMATRIX_EVIDENCE"
toolchain="$(python3 -I "$here/toolchain.py" versions)"
note() {   # part.json as it is now
  python3 -I "$here/ci_part.py" write --plan "$plan" --part "$index" --build "$identity/build.json" --dir "$out" \
    --attempt "${GITHUB_RUN_ATTEMPT:-1}" --run-id "${GITHUB_RUN_ID:-}" --toolchain "$toolchain" --runtime "$(cat "$work/runtime-build" 2>/dev/null || echo unknown)" \
    --device "$device_type" --host "github-actions" --overrides "$overrides" --tree-clean "$(tree_clean && echo true || echo false)" --started "$(cat "$out/started")"
}
if [ "$chunk" = 1 ] && [ ! -e "$out/setup.ok" ]; then
  # One more try, and only here: nothing has been tapped yet. Both tries stay in setup.jsonl, and in part.json (coordinator, 2026-12-23).
  for try in 1 2; do
    t0=$(date +%s); failed=""; log "Simulator setup, try $try"
    bash "$here/sim_session.sh" setup || failed=setup
    [ -n "$failed" ] || bash "$here/sim_session.sh" stub || failed=stub
    printf '{"try":%d,"at":%d,"seconds":%d,"failed":"%s"}\n' "$try" "$t0" $(( $(date +%s) - t0 )) "$failed" >> "$out/setup.jsonl"; note
    [ -n "$failed" ] || break
    log "$failed failed, try $try"
    [ "$try" = 1 ] && [ ! -s "$results" ] && [ ! -s "$out/methods.jsonl" ] || exit 1
    bash "$here/sim_session.sh" teardown
  done
  printf '{"step":"setup","seconds":%d}\n' $(( $(date +%s) - t0 )) >> "$out/timings.jsonl"
  note; : > "$out/setup.ok"
fi
[ "$mode" = chunk ] || { log "setup done"; exit 0; }
# The stub writes one log, all along, into the first chunk's folder. A later chunk takes its copy however it ends: after a stop (86) that log is the
# proof, and only this chunk's folder is uploaded then. The chunk's own exit stays.
keep_stub_log() {
  [ "$chunk" = 1 ] || cp "$out/evidence-1/stub-log.jsonl" "$TAPMATRIX_EVIDENCE/" || echo "::warning title=Stub log::the stub's log wasn't copied for chunk $chunk" || true
  # Whether the stub still ran, and what it said itself: nobody can ask it once the machine is gone.
  bash "$here/sim_session.sh" stub-state || echo "::warning title=Stub::its state and output weren't kept for chunk $chunk" || true
}
# Why it stopped, for the job's list of errors: a wrong command, or that nobody could tell (stop_rule.py's STOPPED, this chunk's).
say_stop() {   # say_stop <when>
  if grep -q "can't be checked: " "$TAPMATRIX_EVIDENCE/STOPPED" 2>/dev/null; then echo "::error title=Not checked::what the taps sent couldn't be checked $1 (evidence: STOPPED); nothing more is tapped"
  else echo "::error title=Undeclared command::the home got a command no case declares $1; nothing more is tapped"; fi
}
trap keep_stub_log EXIT
# What still came after the last method, or before one that didn't start: stored before the last note and the upload (stop_rule.py).
late() {
  bash "$here/sim_session.sh" late && return 0
  cp "$work/methods.jsonl" "$out/methods.jsonl.new" 2>/dev/null && mv "$out/methods.jsonl.new" "$out/methods.jsonl"; note
  say_stop "after the chunk's last method"; log "STOPPED (evidence: STOPPED)"; exit 86
}
# This chunk's share: every <of>th method from the <c>th, so each chunk is a like mix of long and short ones.
at=0; run=0
for m in $methods; do
  at=$((at + 1)); [ $(( (at - 1) % chunks + 1 )) = "$chunk" ] || continue
  t0=$(date +%s)
  rc=0; bash "$here/sim_session.sh" method "$m" "$out/settle.jsonl" || rc=$?
  # settle.sh's own last word on it: calm or not, and how long that took (`seconds` stays what the method itself takes).
  read -r calm waited <<< "$(python3 -I -c '
import json, sys
ends = [d for d in map(json.loads, open(sys.argv[1])) if d["method"] == sys.argv[2] and "settled" in d]
print(ends[-1]["settled"], ends[-1]["seconds"]) if ends else print("unknown 0")' "$out/settle.jsonl" "$m" 2>/dev/null || echo unknown 0)"
  if [ "$rc" = 75 ] && [ "$calm" = False ]; then
    [ ! -s "$out/methods.jsonl" ] || late
    note; echo "::error title=Machine not calm::NOT RUN: $m, before its first tap (settle.jsonl)"
    log "$m: NOT RUN, the machine didn't get calm after its restart; nothing of it was tapped. The shard stops here"; exit 3
  fi
  [ "$rc" = 0 ] || log "$m: failures or faults (in the results; the record judges them)"
  cp "$work/methods.jsonl" "$out/methods.jsonl.new" 2>/dev/null && mv "$out/methods.jsonl.new" "$out/methods.jsonl"
  printf '{"method":"%s","seconds":%d,"waited":%d,"load":"%s"}\n' "$m" $(( $(date +%s) - t0 - waited )) "$waited" "$(uptime | sed 's/.*load average[s]*: *//; s/[ ,].*//')" >> "$out/timings.jsonl"
  grep -q "\"method\": \"$m\"" "$out/methods.jsonl" || { [ ! -s "$out/methods.jsonl" ] || late; note; log "$m left no exit status"; exit 1; }
  note; run=$((run + 1))
  [ "$rc" != 86 ] || { say_stop "in $m"; log "STOPPED after $m (evidence: STOPPED)"; exit 86; }
done
[ ! -s "$out/methods.jsonl" ] || late
log "done: $run methods"
