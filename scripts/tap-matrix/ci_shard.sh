#!/bin/bash
# One shard of the hosted tap-matrix run (.github/workflows/tap-matrix-sim.yml), on a fresh GitHub-hosted
# macOS runner: the same Simulator steps as run.sh (sim_session.sh), for this shard's methods. It runs behind the job's
# steps (behind.sh), each of which uploads what there is, so a runner that is lost takes at most the last minutes with it.
#
#   ci_shard.sh run <plan.json> <shard index> <products dir> <identity dir> <out dir> [<until, epoch>]
#   ci_shard.sh take <out dir> <k> [last]   what there is now, in <out dir>/up-<k>, and the evidence of the methods that ended since, in
#                                      evidence-<k>; `last`, when nothing runs any more: the evidence of the method that was cut short too
#   ci_shard.sh end <out dir>          the stub stopped, the Simulator deleted (run however the methods ended)
#
# It fails closed before any Simulator step unless the checkout is exactly the plan's commit
# and the downloaded products are the build job's (ci_part.py products).
# The runner is single-tenant and ephemeral, so run.sh's shared-Mac locks don't apply here.
# Commands only ever reach the loopback stub (127.0.0.1), as on the Mac.
#
# Its exit says whether its methods were RUN, never what they found: a red tap is in results.jsonl and
# fails the record, and a finished shard passes its job. So "re-run failed jobs" can only repeat a shard that
# was dropped or stopped, never one that found something (ci_assemble.py refuses that too).
# A method whose machine doesn't get calm after its restart (settle.sh) is NOT RUN, and ends the shard: only a stop.
# A method that by its usual time wouldn't end 10 min before <until> isn't started: only a stop too, and known before GitHub's own.
# Writes <out>/results.jsonl, methods.jsonl, timings.jsonl, settle.jsonl and part.json after every method, and then puts them aside together
# (<out>/whole-<n>): what is uploaded is always one moment's, whatever is being written. Only the load and what the running method has written
# so far are newer, up to their last whole line.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"; cd "$repo"
if [ "$1" = end ]; then
  out="$2"; [ -f "$out/session.env" ] || exit 0   # no Simulator was asked for
  . "$out/session.env"
  bash "$here/sim_session.sh" teardown
  exit 0
fi
if [ "$1" = take ]; then
  out="$2"; k="$3"; up="$out/up-$k"; mkdir -p "$up" "$out/evidence-$k"
  n="$(cat "$out/whole" 2>/dev/null || true)"; [ -z "$n" ] || cp "$out/whole-$n/"* "$up/"
  part_of() { [ ! -f "$1" ] || python3 -I -c 'import sys; b = open(sys.argv[1], "rb").read(); open(sys.argv[2], "wb").write(b[:b.rfind(b"\n") + 1])' "$1" "$2"; }
  part_of "$out/settle.jsonl" "$up/settle.jsonl"
  printf '{"at":%d,"load":"%s"}\n' "$(date +%s)" "$(sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}')" >> "$out/loads.jsonl"; cp "$out/loads.jsonl" "$up/"
  for f in "$out/work/"runner-*.jsonl; do part_of "$f" "$up/$(basename "$f")"; done
  for d in "$out/evidence-ready/"* ${4:+"$out/evidence-now/"*}; do
    [ -d "$d" ] || continue
    mv "$d" "$out/evidence-$k/"; part_of "$out/evidence-stub/stub-log.jsonl" "$out/evidence-$k/stub-log.jsonl"
  done
  exit 0
fi
[ "$1" = run ] || { echo "usage: ci_shard.sh run … | take … | end …"; exit 2; }
plan="$2"; index="$3"; dd="$4"; identity="$5"; out="$6"; until="${7:-}"
log() { echo "[tap-matrix shard $index $(date +%H:%M:%S)] $*"; }
field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"; }
sha="$(field "$plan" sha)"; scope="$(field "$plan" scope)"; device_type="iPhone 17 Pro"   # run.sh's default; no override
tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=all)" ]; }
tree_clean || { log "the checkout isn't exactly $sha (HEAD $(git rev-parse HEAD), or files changed)"; exit 2; }
methods="$(python3 -I "$here/ci_part.py" methods --plan "$plan" --part "$index")"
work="$out/work"; results="$out/results.jsonl"
overrides="$(env | { grep -E '^(TAPMATRIX_SLOT_|TAPMATRIX_LOCK_LIST_TOP|TAPMATRIX_DEVICE|STUB_DELAY|TAPMATRIX_ONLY|TAPMATRIX_EVIDENCE_ROOT)' || true; } | cut -d= -f1 | tr '\n' ' ')"
mkdir -p "$out/evidence-stub" "$out/evidence-ready" "$out/evidence-now" "$work"; : > "$results"; : > "$out/timings.jsonl"; : > "$out/methods.jsonl"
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
export TAPMATRIX_RUN="gh${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-s$index" TAPMATRIX_EVIDENCE="$out/evidence-stub"
ENV
. "$out/session.env"
# However it ends, the method that was running keeps what it left.
trap 'for d in "$out/evidence-now/"*; do [ ! -d "$d" ] || mv "$d" "$out/evidence-ready/"; done' EXIT
toolchain="$(python3 -I "$here/toolchain.py" versions)"
whole=0
note() {   # part.json as it is now, and all of it aside together
  python3 -I "$here/ci_part.py" write --plan "$plan" --part "$index" --build "$identity/build.json" --dir "$out" \
    --attempt "${GITHUB_RUN_ATTEMPT:-1}" --run-id "${GITHUB_RUN_ID:-}" --toolchain "$toolchain" --runtime "$(cat "$work/runtime-build" 2>/dev/null || echo unknown)" \
    --device "$device_type" --host "github-actions" --overrides "$overrides" --tree-clean "$(tree_clean && echo true || echo false)" --started "$(cat "$out/started")"
  whole=$((whole + 1)); mkdir -p "$out/whole-$whole"; cp "$out/part.json" "$results" "$out/methods.jsonl" "$out/timings.jsonl" "$out/whole-$whole/"
  echo "$whole" > "$out/whole.new"; mv "$out/whole.new" "$out/whole"
}
t0=$(date +%s); log "Simulator setup"
bash "$here/sim_session.sh" setup || { note; log "setup failed"; exit 1; }
bash "$here/sim_session.sh" stub || { note; log "stub failed"; exit 1; }
printf '{"step":"setup","seconds":%d}\n' $(( $(date +%s) - t0 )) >> "$out/timings.jsonl"
note
run=0
for m in $methods; do
  t0=$(date +%s)
  if [ -n "$until" ]; then
    usual="$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); sys.dont_write_bytecode = True
import ci_plan, json, os
w = os.path.join(sys.argv[2], "docs", "tap-matrix", "shard-weights.json")
print(int((json.load(open(w)).get("seconds", {}) if os.path.exists(w) else {}).get(sys.argv[3], ci_plan.DEFAULT_SECONDS)))' "$here" "$repo" "$m")"
    if [ $((t0 + usual + 600)) -gt "$until" ]; then
      note; echo "::error title=No time left::NOT RUN: $m and what follows it, before its first tap: it takes about $((usual / 60)) min, and the job has $(( (until - t0) / 60 ))"
      log "$m: NOT RUN, no time left in this job. The shard stops here"; exit 4
    fi
  fi
  export TAPMATRIX_EVIDENCE="$out/evidence-now/$m"; mkdir -p "$TAPMATRIX_EVIDENCE"
  rc=0; bash "$here/sim_session.sh" method "$m" "$out/settle.jsonl" || rc=$?
  # settle.sh's own last word on it: calm or not, and how long that took (`seconds` stays what the method itself takes).
  read -r calm waited <<< "$(python3 -I -c '
import json, sys
ends = [d for d in map(json.loads, open(sys.argv[1])) if d["method"] == sys.argv[2] and "settled" in d]
print(ends[-1]["settled"], ends[-1]["seconds"]) if ends else print("unknown 0")' "$out/settle.jsonl" "$m" 2>/dev/null || echo unknown 0)"
  if [ "$rc" = 75 ] && [ "$calm" = False ]; then
    note; echo "::error title=Machine not calm::NOT RUN: $m, before its first tap (settle.jsonl)"
    log "$m: NOT RUN, the machine didn't get calm after its restart; nothing of it was tapped. The shard stops here"; exit 3
  fi
  [ "$rc" = 0 ] || log "$m: failures or faults (in the results; the record judges them)"
  cp "$work/methods.jsonl" "$out/methods.jsonl.new" 2>/dev/null && mv "$out/methods.jsonl.new" "$out/methods.jsonl"
  printf '{"method":"%s","seconds":%d,"waited":%d,"load":"%s"}\n' "$m" $(( $(date +%s) - t0 - waited )) "$waited" "$(uptime | sed 's/.*load average[s]*: *//; s/[ ,].*//')" >> "$out/timings.jsonl"
  grep -q "\"method\": \"$m\"" "$out/methods.jsonl" || { note; log "$m left no exit status"; exit 1; }
  mv "$out/evidence-now/$m" "$out/evidence-ready/$m"
  note; run=$((run + 1))
done
log "done: $run methods"
