#!/bin/bash
# Waits on one of GitHub's Macs, after a method's Simulator was started again, until the machine is calm: before the
# method's first tap, and before its own clock starts. (ci_shard.sh asks for it; run.sh, on this Mac, never does.)
#
#   settle.sh <method> <record.jsonl> [<looks, 25>] [<load that counts as settled, 40>]
#
# machine_check.sh proves once that a machine can settle; every restart sets it off again (run 51231582305: a load above
# 400 after a method). It only waits: nothing is judged differently for it, and the limit is the machine check's. Each look, a
# minute apart, is kept in <record.jsonl>, then how it ended and after how long.
# Exit 0: at the limit or under twice in a row. Exit 3: not calm, or its record can't be written, and the method must not
# start: neither a pass nor a failure.
set -uo pipefail
m="$1"; out="$2"; looks="${3:-25}"; limit="${4:-40}"; low=0; seen=""; began=$(date +%s)
say() { echo "[settle $(date +%H:%M:%S)] $m: $*"; }
ended() { printf '{"method":"%s","settled":%s,"looks":%d,"seconds":%d}\n' "$m" "$1" "$2" $(( $(date +%s) - began )) >> "$out"; }
for look in $(seq 1 "$looks"); do
  sleep 60
  now="$(sysctl -n vm.loadavg | awk '{print $2}')"; seen="$seen $now"
  printf '{"method":"%s","look":%d,"load":"%s","limit":"%s"}\n' "$m" "$look" "$now" "$limit" >> "$out" || { say "its record can't be written"; exit 3; }
  if awk -v a="$now" -v b="$limit" 'BEGIN { exit !(a ~ /^[0-9.]+$/ && a + 0 <= b + 0) }'; then low=$((low + 1)); else low=0; fi
  [ "$low" -lt 2 ] || { ended true "$look" || { say "its record can't be written"; exit 3; }; say "calm after $look looks:$seen"; exit 0; }
done
ended false "$looks"; say "NOT calm after $looks looks:$seen"
exit 3
