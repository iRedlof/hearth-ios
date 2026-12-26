#!/bin/bash
# Can this hosted Mac run a Simulator at all? The first step of every shard (tap-matrix-sim.yml), before anything is tapped.
#
#   machine_check.sh <out dir> [<looks, 10>] [<load that counts as settled, 40>] [<minutes by the clock, 120>]
#
# Since image 20261216.0451 a booted Simulator can keep GitHub's xcode-27 machines at a load of 266 to 596 without ever
# settling (actions/runner-images#15553). So: one Simulator, booted alone, and the load each minute until it is at the
# limit or under it twice in a row, for at most so many looks or so many minutes by the clock, whichever ends first. It is started only once the machine itself is calm by the same rule, or after 10 minutes: a new one
# is busy with its own start-up, and one whose Simulator started into that went up to 753 (run 51311811961) where one that was calm
# first came down (run 51334868839). The limit is a first value, to be set from the samples: every one is kept, with the
# image, in <out dir>/load.jsonl, and ci_shard.sh adds the load after each method to its timings.
# Exit 0: usable. Exit 3: NOT USABLE, and the shard stops: nothing ran, so it is neither a pass nor a failure of the
# app's. "Re-run failed jobs" gives it another machine. Every method starts the Simulator again later: this says that
# the machine can settle, not that it will each time.
set -uo pipefail
out="$1"; looks="${2:-10}"; limit="${3:-40}"; clock="${4:-120}"; job=""; began=$(date +%s); udid=""; boot=""; seen=""; booted=""; low=0
mkdir -p "$out"; samples="$out/load.jsonl"; reading="$out/reading"; : > "$samples"
say() { echo "[machine $(date +%H:%M:%S)] $*"; [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- $*" >> "$GITHUB_STEP_SUMMARY"; }
load() { sysctl -n vm.loadavg | awk '{print $2}'; }
sample() {   # sample <minute> <load>
  printf '{"minute":%d,"load":"%s","booted":%s,"image":"%s","limit":"%s","seconds":%d}\n' "$1" "$2" "$([ -n "$booted" ] && echo true || echo false)" "${ImageVersion:-?}" "$limit" $(( $(date +%s) - began )) >> "$samples"
}
busiest() {   # printed only, to see what keeps the machine busy: the program's name and its percent, never its arguments. Nothing is decided by it.
  local top; top="$(perl -e 'alarm 10; exec @ARGV' ps -Acro pcpu=,comm= 2>/dev/null | head -5 | awk '{ p = $1; $1 = ""; printf "%s%s %s%%", (NR > 1 ? ", " : ""), substr($0, 2), p }')" || true
  echo "[machine $(date +%H:%M:%S)] busiest: ${top:-not read}"; return 0
}
unusable() { echo "::error title=Machine not usable::NOT RUN: $*"; say "NOT RUN, machine not usable, nothing was tapped: $*"; exit 3; }
gone() {   # only the Simulator and the waits this check started, each call with a limit of its own: longer after "usable", when a test's Simulator comes next
  local ended=$? each=20 left=""; [ "$ended" != 0 ] || each=120
  trap '' USR1; kill "$guard" $job $boot 2>/dev/null; rm -f "$reading"
  [ -n "$udid" ] || return 0
  for what in shutdown delete; do perl -e 'alarm shift; exec @ARGV' "$each" xcrun simctl "$what" "$udid" > /dev/null 2>&1 || left="$left $what"; done
  [ -z "$left" ] || { echo "::warning title=Machine check::the check's Simulator may still be there"; say "the check's Simulator may still be there (failed or cut after $each s:$left)"; }
}
# The clock's own end, also in the middle of a look: on an overloaded machine one took 22 minutes (run 51807737001). Everything that can take long
# therefore runs beside the script, which only waits for it: `wait` is what a signal ends at once.
perl -e 'my ($m, $p) = @ARGV; select undef, undef, undef, $m * 60; kill "USR1", $p if getppid == $p' "$clock" $$ & guard=$!; disown "$guard"
look() { { sleep 60; load; } > "$reading" & job=$!; wait "$job"; job=""; now="$(cat "$reading")"; }
passed() { awk -v a="$began" -v b="$(date +%s)" 'BEGIN { printf "%.1f", (b - a) / 60 }'; }
trap gone EXIT
timeup() { unusable "the load didn't settle at $limit in $clock minutes by the clock, over in the middle of a look (load by the look:$seen; $(passed) min; actions/runner-images#15553)"; }
trap timeup USR1
now="$(load)"; sample 0 "$now"
calm() { awk -v a="$1" -v b="$limit" 'BEGIN { exit !(a ~ /^[0-9.]+$/ && a + 0 <= b + 0) }'; }
say "image ${ImageOS:-?} ${ImageVersion:-?}, $(sysctl -n hw.ncpu) CPUs, $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, load $now before the boot"
for n in $(seq 0 10); do   # look 0 is the one above
  if calm "$now"; then low=$((low + 1)); else low=0; fi
  [ "$low" -lt 2 ] && [ "$n" -lt 10 ] || break
  look; sample 0 "$now"; say "before the boot: load $now"; busiest
done
# Not calm by then: said, and tried all the same. Nothing is tapped before the load is at the limit with the Simulator running.
if [ "$low" -lt 2 ]; then say "NOT CALM before the boot, after 10 more looks (load $now): started anyway"; else say "calm before the boot (load $now)"; fi
low=0
xcrun simctl create "tapmatrix-check-${GITHUB_RUN_ID:-local}" "iPhone 17 Pro" com.apple.CoreSimulator.SimRuntime.iOS-27-0 > "$reading" & job=$!
wait "$job" || unusable "no Simulator could be made"
job=""; udid="$(cat "$reading")"
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1 & boot=$!
for n in $(seq 1 "$looks"); do
  look
  if [ -z "$booted" ] && ! kill -0 "$boot" 2>/dev/null; then
    wait "$boot"; rc=$?; boot=""
    [ "$rc" = 0 ] || unusable "the Simulator didn't boot (exit $rc; load by the look:$seen)"
    booted=1
  fi
  seen="$seen $now"; sample "$n" "$now"
  say "look $n, $(passed) min: load $now$([ -n "$booted" ] || echo ', still booting')"; busiest
  if [ -n "$booted" ] && calm "$now"; then low=$((low + 1)); else low=0; fi
  [ "$low" -lt 2 ] || { say "usable: at $limit or under twice in a row, after $n looks, $(passed) min"; exit 0; }
done
unusable "the load didn't settle at $limit in $looks looks, $(passed) min$([ -n "$booted" ] || echo ', and the Simulator never finished booting') (by the look:$seen; actions/runner-images#15553)"
