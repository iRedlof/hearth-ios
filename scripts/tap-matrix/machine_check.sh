#!/bin/bash
# Can this hosted Mac run a Simulator at all? The first step of every shard (tap-matrix-sim.yml), before anything is tapped.
#
#   machine_check.sh <out dir> [<minutes, 10>] [<load that counts as settled, 40>]
#
# Since image 20261216.0451 a booted Simulator can keep GitHub's xcode-27 machines at a load of 266 to 596 without ever
# settling (actions/runner-images#15553). So: one Simulator, booted alone, and the load each minute until it is at the
# limit or under it twice in a row. It is started only once the machine itself is calm by the same rule, or after 10 minutes: a new one
# is busy with its own start-up, and one whose Simulator started into that went up to 753 (run 51311811961) where one that was calm
# first came down (run 51334868839). The limit is a first value, to be set from the samples: every one is kept, with the
# image, in <out dir>/load.jsonl, and ci_shard.sh adds the load after each method to its timings.
# Exit 0: usable. Exit 3: NOT USABLE, and the shard stops: nothing ran, so it is neither a pass nor a failure of the
# app's. "Re-run failed jobs" gives it another machine. Every method starts the Simulator again later: this says that
# the machine can settle, not that it will each time.
set -uo pipefail
out="$1"; minutes="${2:-10}"; limit="${3:-40}"; udid=""; boot=""; seen=""; booted=""; low=0
mkdir -p "$out"; samples="$out/load.jsonl"; : > "$samples"
say() { echo "[machine $(date +%H:%M:%S)] $*"; [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- $*" >> "$GITHUB_STEP_SUMMARY"; }
load() { sysctl -n vm.loadavg | awk '{print $2}'; }
sample() {   # sample <minute> <load>
  printf '{"minute":%d,"load":"%s","booted":%s,"image":"%s","limit":"%s"}\n' "$1" "$2" "$([ -n "$booted" ] && echo true || echo false)" "${ImageVersion:-?}" "$limit" >> "$samples"
}
unusable() { echo "::error title=Machine not usable::NOT RUN: $*"; say "NOT RUN, machine not usable, nothing was tapped: $*"; exit 3; }
gone() {   # only the Simulator and the wait this check started
  [ -z "$boot" ] || kill "$boot" 2>/dev/null
  [ -z "$udid" ] || { xcrun simctl shutdown "$udid"; xcrun simctl delete "$udid"; } > /dev/null 2>&1
}
trap gone EXIT
now="$(load)"; sample 0 "$now"
calm() { awk -v a="$1" -v b="$limit" 'BEGIN { exit !(a ~ /^[0-9.]+$/ && a + 0 <= b + 0) }'; }
say "image ${ImageOS:-?} ${ImageVersion:-?}, $(sysctl -n hw.ncpu) CPUs, $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, load $now before the boot"
for look in $(seq 0 10); do   # look 0 is the one above
  if calm "$now"; then low=$((low + 1)); else low=0; fi
  [ "$low" -lt 2 ] && [ "$look" -lt 10 ] || break
  sleep 60; now="$(load)"; sample 0 "$now"; say "before the boot: load $now"
done
# Not calm by then: said, and tried all the same. Nothing is tapped before the load is at the limit with the Simulator running.
if [ "$low" -lt 2 ]; then say "NOT CALM before the boot, after 10 more looks (load $now): started anyway"; else say "calm before the boot (load $now)"; fi
low=0
udid="$(xcrun simctl create "tapmatrix-check-${GITHUB_RUN_ID:-local}" "iPhone 17 Pro" com.apple.CoreSimulator.SimRuntime.iOS-27-0)" || { udid=""; unusable "no Simulator could be made"; }
xcrun simctl bootstatus "$udid" -b > /dev/null 2>&1 & boot=$!
for minute in $(seq 1 "$minutes"); do
  sleep 60
  if [ -z "$booted" ] && ! kill -0 "$boot" 2>/dev/null; then
    wait "$boot"; rc=$?; boot=""
    [ "$rc" = 0 ] || unusable "the Simulator didn't boot (exit $rc; load by the minute:$seen)"
    booted=1
  fi
  now="$(load)"; seen="$seen $now"; sample "$minute" "$now"
  say "minute $minute: load $now$([ -n "$booted" ] || echo ', still booting')"
  if [ -n "$booted" ] && calm "$now"; then low=$((low + 1)); else low=0; fi
  [ "$low" -lt 2 ] || { say "usable: at $limit or under twice in a row, after $minute min"; exit 0; }
done
unusable "the load didn't settle at $limit in $minutes minutes$([ -n "$booted" ] || echo ', and the Simulator never finished booting') (by the minute:$seen; actions/runner-images#15553)"
