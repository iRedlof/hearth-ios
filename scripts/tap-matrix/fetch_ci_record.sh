#!/bin/bash
# Delivers a hosted run's record (tap-matrix-sim.yml) for its record-only PR (plan.md §5.2):
#
#   scripts/tap-matrix/fetch_ci_record.sh <run id>
# A run split with the Mac: the id of the joining run, which wrote and signed the record.
#
# Downloads the run's record artifact, verifies its attestation (this repository's tap-matrix-sim.yml,
# a GitHub-hosted runner) and writes releases/ios/<sha>.json byte for byte (never overwriting one).
# Nothing here is trusted by the gate: check_record.py re-verifies the committed bytes against GitHub
# (the attestation for that commit, run and attempt; the run and every shard job passed).
set -euo pipefail
run="${1:?usage: fetch_ci_record.sh <run id>}"
[[ "$run" =~ ^[0-9]+$ ]] || { echo "fetch_ci_record: the run id is a number"; exit 2; }
repo="$(git rev-parse --show-toplevel)"; cd "$repo"
slug="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
attempt="$(gh api "repos/$slug/actions/runs/$run" --jq .run_attempt)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
gh run download "$run" --repo "$slug" --name "tapmatrix-record-a$attempt" --dir "$t"
rec="$(find "$t" -maxdepth 1 -name '????????????????????????????????????????.json' | head -1)"
[ -n "$rec" ] || { echo "fetch_ci_record: run $run attempt $attempt has no record"; exit 1; }
gh attestation verify "$rec" --repo "$slug" --signer-workflow "$slug/.github/workflows/tap-matrix-sim.yml" \
  --deny-self-hosted-runners >/dev/null
sha="$(basename "$rec" .json)"
python3 -I - "$rec" <<'PY'
import json, sys
r = json.load(open(sys.argv[1])); c = r["ci"]
print(f"record {r['sha'][:12]}: {r['result']} · run {c['runId']} attempt {c['runAttempt']} · {c['shardCount']} shards"
      + (f" of run {c['shardsRunId']}" if c.get("shardsRunId", c["runId"]) != c["runId"] else "")
      + (" · with the Mac's part" if c.get("mac") else ""))
need = {e["runId"]: {"attempt": e["attempt"], "failed": e["failures"], "reason": "", "reviewer": ""}
        for e in (c.get("otherRuns") or []) + ((c.get("mac") or {}).get("otherRuns") or []) if e["failures"]}
if need:
    print(f"the gate refuses it until releases/ios/{r['sha']}.reasons.json answers for these runs (plan.md §4.1):\n" + json.dumps(need, indent=1))
PY
mkdir -p releases/ios
[ ! -e "releases/ios/$sha.json" ] || { echo "fetch_ci_record: releases/ios/$sha.json exists (a record is never overwritten)"; exit 1; }
cp "$rec" "releases/ios/$sha.json"
echo "wrote releases/ios/$sha.json: land it through a record-only PR"
