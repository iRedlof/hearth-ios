#!/bin/bash
# One shard of the hosted tap-matrix run (.github/workflows/tap-matrix-sim.yml), on a fresh
# GitHub-hosted macOS runner: the same Simulator steps as run.sh (sim_session.sh setup, stub, each
# method on a freshly rebooted private `tapmatrix-*` Simulator, teardown), for this shard's methods.
#
#   ci_shard.sh <plan.json> <shard index> <products dir (DerivedData)> <build.json> <out dir>
#
# Fails closed before any Simulator step unless:
# - the checkout is exactly the plan's commit (HEAD, no tracked or untracked change);
# - the downloaded products are the build job's: build_identity.py over them equals build.json,
#   which names the plan's commit and its tree.
# The runner is single-tenant and ephemeral, so run.sh's shared-Mac locks don't apply here.
# Commands only ever reach the loopback stub (127.0.0.1), as on the Mac.
# Writes <out>/results.jsonl, methods.jsonl, timings.jsonl and shard.json; evidence in <out>/evidence.
set -euo pipefail
plan="$1"; index="$2"; dd="$3"; build_json="$4"; out="$5"
here="$(cd "$(dirname "$0")" && pwd)"; repo="$(cd "$here/../.." && pwd)"; cd "$repo"
log() { echo "[tap-matrix shard $index $(date +%H:%M:%S)] $*"; }
field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"; }
sha="$(field "$plan" sha)"; count="$(field "$plan" shardCount)"
tree_clean() { [ "$(git rev-parse HEAD)" = "$sha" ] && [ -z "$(git status --porcelain --untracked-files=all)" ]; }
tree_clean || { log "the checkout isn't exactly $sha (HEAD $(git rev-parse HEAD), or files changed)"; exit 2; }
methods="$(python3 -I -c '
import json,sys
p=json.load(open(sys.argv[1])); k=int(sys.argv[2])
s=[x for x in p["shards"] if x["index"]==k]
if len(s)!=1: sys.exit(f"shard {k} is not in the plan")
print("\n".join(s[0]["methods"]))' "$plan" "$index")"
mkdir -p "$out/evidence"; work="$out/work"; mkdir -p "$work"
python3 -I "$here/build_identity.py" --dd "$dd" --out "$work/build-here.json" >/dev/null
python3 -I - "$build_json" "$work/build-here.json" "$sha" "$(git rev-parse "$sha^{tree}")" <<'PY' || { log "the products aren't the build job's build of $sha"; exit 2; }
import json, sys
want, got = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
ok = want == got and want.get("builtFrom") == sys.argv[3] and want.get("tree") == sys.argv[4] \
     and all(isinstance(want.get(k), str) and len(want[k]) == 64 for k in ("app", "widgets", "testBundle"))
sys.exit(0 if ok else 1)
PY
overrides="$(env | { grep -E '^(TAPMATRIX_SLOT_|TAPMATRIX_LOCK_LIST_TOP|TAPMATRIX_DEVICE|STUB_DELAY|TAPMATRIX_ONLY|TAPMATRIX_EVIDENCE_ROOT)' || true; } | cut -d= -f1 | tr '\n' ' ')"
app="$(find "$dd/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name Hearth.app | head -1)"
xctestrun="$(find "$dd/Build/Products" -maxdepth 1 -name 'HearthTapMatrix_*.xctestrun' | head -1)"
[ -n "$app" ] && [ -n "$xctestrun" ] || { log "no app or xctestrun in the products"; exit 2; }
device_type="iPhone 17 Pro"   # run.sh's default; a recorded run takes no override
results="$out/results.jsonl"; : > "$results"; : > "$out/timings.jsonl"
started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
export TAPMATRIX_WORK="$work" TAPMATRIX_APP="$app" TAPMATRIX_XCTESTRUN="$xctestrun" TAPMATRIX_RESULTS_FILE="$results" \
       TAPMATRIX_EVIDENCE="$out/evidence" TAPMATRIX_ONLY="" TAPMATRIX_DEVICE="$device_type" TAPMATRIX_SHORT="${sha:0:10}" \
       TAPMATRIX_RUN="gh${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-s$index"
rm -f "$work/methods.jsonl"
trap 'bash "$here/sim_session.sh" teardown' EXIT
trap 'bash "$here/sim_session.sh" teardown; trap - EXIT; exit 143' TERM INT
set +e
session_rc=0
log "Simulator setup"
t0=$(date +%s)
bash "$here/sim_session.sh" setup || { log "setup failed"; exit 1; }
bash "$here/sim_session.sh" stub || { log "stub failed"; exit 1; }
printf '{"step":"setup","seconds":%d}\n' $(( $(date +%s) - t0 )) >> "$out/timings.jsonl"
for m in $methods; do
  t0=$(date +%s)
  bash "$here/sim_session.sh" method "$m" || session_rc=1
  printf '{"method":"%s","seconds":%d}\n' "$m" $(( $(date +%s) - t0 )) >> "$out/timings.jsonl"
  cp "$work/test-$m.log" "$out/evidence/" 2>/dev/null || true   # kept even if the job is stopped later
done
bash "$here/sim_session.sh" teardown; trap - EXIT
set -e
cp "$work/methods.jsonl" "$out/methods.jsonl" 2>/dev/null || : > "$out/methods.jsonl"
runtime="$(sed 's/.*SimRuntime.//' "$work/runtime" 2>/dev/null || echo unknown)"
python3 -I - "$out/shard.json" <<PY
import json, sys
json.dump({"index": $index, "shardCount": $count, "sha": "$sha", "tree": "$(git rev-parse "$sha^{tree}")",
           "runId": "${GITHUB_RUN_ID:-}", "runAttempt": "${GITHUB_RUN_ATTEMPT:-}",
           "methods": """$methods""".split(), "build": json.load(open("$work/build-here.json")),
           "xcode": """$(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')""", "runtime": "$runtime", "device": "$device_type",
           "overrides": "${overrides% }", "treeCleanAfter": $(tree_clean && echo True || echo False),
           "startedAt": "$started", "endedAt": "$(date -u +%Y-%m-%dT%H:%M:%SZ)", "sessionRc": $session_rc},
          open(sys.argv[1], "w"), indent=1, sort_keys=True)
PY
cp "$work/build-here.json" "$out/evidence/" 2>/dev/null || true
rm -rf "$work"
log "done (session exit $session_rc)"
exit "$session_rc"
