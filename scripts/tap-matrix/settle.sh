#!/bin/bash
# Waits on one of GitHub's Macs, after a method's Simulator was started again, until the machine is calm: before the
# method's first tap, and before its own clock starts. (ci_shard.sh asks for it; run.sh, on this Mac, never does.)
#
#   settle.sh <method> <record.jsonl> [<looks, 40>] [<load that counts as settled, 40>] [<minutes by the clock, 30>]
#
# machine_check.sh proves once that a machine can settle; every restart sets it off again (run 51231582305: a load above
# 400 after a method). It only waits: nothing is judged differently for it, and the limit is the machine check's. Each look, a
# minute apart, is kept in <record.jsonl>, then how it ended, from when to when and after how many looks.
# It ends after so many looks or so many minutes by the clock, whichever is first: a shard's job has 345 minutes for all its waits (ci_plan.py).
# Exit 0: at the limit or under twice in a row. Exit 3: not calm, or its record can't be written, and the method must not
# start: neither a pass nor a failure.
set -uo pipefail
m="$1"; out="$2"; looks="${3:-40}"; limit="${4:-40}"; clock="${5:-30}"; low=0; seen=""; job=""; made=0; began=$(date +%s); reading="$(mktemp)" || exit 3
say() { echo "[settle $(date +%H:%M:%S)] $m: $*"; }
ended() { local now_s; now_s=$(date +%s); printf '{"method":"%s","settled":%s,"looks":%d,"seconds":%d,"from":%d,"to":%d}\n' "$m" "$1" "$2" $((now_s - began)) "$began" "$now_s" >> "$out"; }
load() { sysctl -n vm.loadavg | awk '{print $2}'; }
busiest() {   # as in machine_check.sh: printed only, the programs' names and percent, never their arguments
  local top; top="$(perl -e 'alarm 10; exec @ARGV' ps -Acro pcpu=,comm= 2>/dev/null | head -5 | awk '{ p = $1; $1 = ""; printf "%s%s %s%%", (NR > 1 ? ", " : ""), substr($0, 2), p }')" || true
  say "look $n: load $now; busiest: ${top:-not read}"; return 0
}
# The clock's own end, also in the middle of a look: on an overloaded machine one took 22 minutes (run 51807737001). Everything that can take long
# therefore runs beside the script, which only waits for it: `wait` is what a signal ends at once.
perl -e 'my ($m, $p) = @ARGV; select undef, undef, undef, $m * 60; kill "USR1", $p if getppid == $p' "$clock" $$ & guard=$!; disown "$guard"
look() { { sleep 60; load; } > "$reading" & job=$!; wait "$job"; job=""; now="$(cat "$reading")"; }
passed() { awk -v a="$began" -v b="$(date +%s)" 'BEGIN { printf "%.1f", (b - a) / 60 }'; }
trap 'trap "" USR1; kill "$guard" $job 2>/dev/null; rm -f "$reading"' EXIT
trap 'ended false "$made"; say "NOT calm after $made looks:$seen ($clock minutes by the clock were over in the middle of a look; $(passed) min)"; exit 3' USR1
for n in $(seq 1 "$looks"); do
  look; made=$n; seen="$seen $now"
  printf '{"method":"%s","look":%d,"load":"%s","limit":"%s","seconds":%d}\n' "$m" "$n" "$now" "$limit" $(( $(date +%s) - began )) >> "$out" || { say "its record can't be written"; exit 3; }
  busiest
  if awk -v a="$now" -v b="$limit" 'BEGIN { exit !(a ~ /^[0-9.]+$/ && a + 0 <= b + 0) }'; then low=$((low + 1)); else low=0; fi
  [ "$low" -lt 2 ] || { ended true "$n" || { say "its record can't be written"; exit 3; }; say "calm after $n looks:$seen ($(passed) min)"; exit 0; }
done
ended false "$looks"; say "NOT calm after $looks looks:$seen ($(passed) min)"
exit 3
