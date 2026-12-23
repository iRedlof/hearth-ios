#!/bin/bash
# Every part of the Mac's share of a split run, one after another: mac_parts.sh <run id> [<parts in all>]
# (The plan fixed the parts before the first tap; run.sh --part <run id>:<k> runs one. The count is the plan's; without it
# this goes on until the plan has no further part.)
#
# A part that ran to its end is run again only when all that failed in it is on repeats.py's closed list, at most twice, with
# the reasons written first. One that was stopped is repeated whole, unless
# something in it had failed: a repeat can't clear that (ci_assemble.py, rule 7), so nothing more is run. After three stopped
# attempts of a part, or without room for a Simulator, it stops too: a part starts with 16 GB free on this Mac's own disk
# (a Simulator grows to about 7) and 60 GB that macOS would free by itself. Not there: it waits 20 minutes at most (coordinator, 2026-12-23).
# Every attempt stays in its folder.
# Then: publish_part.sh <run id>.
set -uo pipefail
run="${1:?usage: mac_parts.sh <run id> [<parts>]}"; of="${2:-}"; child=""
[[ "$run" =~ ^[0-9]+$ ]] && [[ "$of" =~ ^[0-9]*$ ]] || { echo "mac_parts: the run id and the number of parts are numbers"; exit 2; }
repo="$(git rev-parse --show-toplevel)"; cd "$repo" || exit 1; sha="$(git rev-parse HEAD)"
root="${TAPMATRIX_PARTS_ROOT:-/Volumes/xHome/Github/hearth-task-artifacts/tap-matrix/runs}/${sha:0:10}/part-$run"
say() { echo "[mac_parts $(date +%H:%M:%S)] $*"; }
trap '[ -z "$child" ] || kill -TERM "$child" 2>/dev/null; [ -z "$child" ] || wait "$child"; say "stopped"; exit 143' TERM INT
# What macOS would free by itself for a program that needs it, in GB. Only read. 10 s at most; a read that fails or takes longer is 0.
important() { perl -e 'alarm shift; exec @ARGV' 10 osascript -l JavaScript -e 'ObjC.import("Foundation"); var v = Ref(), k = $.NSURLVolumeAvailableCapacityForImportantUsageKey; $.NSURL.fileURLWithPath("/System/Volumes/Data").getResourceValueForKeyError(v, k, null) ? Math.floor(ObjC.unwrap(v[0]) / 1073741824) : 0' 2>/dev/null || echo 0; }
state() { python3 -I scripts/tap-matrix/ci_part.py state --dir "$root" --part "mac-$1"; }   # finished, new, stopped N, repeat N: why, or failed: why
log="$(mktemp)"; k=1; found=0
while [ -z "$of" ] || [ "$k" -le "$of" ]; do
  now="$(state "$k")" || { say "part $k's attempts can't be read"; exit 1; }
  case "$now" in
    finished) k=$((k + 1)); continue ;;
    failed:*) say "part $k was stopped after a failure, which no repeat clears: ${now#failed: }"; exit 1 ;;
    "stopped "*) [ "${now#stopped }" -lt 3 ] || { say "part $k was stopped ${now#stopped } times"; exit 1; } ;;
  esac
  room=""
  for minute in $(seq 0 20); do
    free="$(df -Pk /System/Volumes/Data 2>/dev/null | awk 'NR == 2 { print int($4 / 1048576) }')"; more="$(important)"; [[ "$more" =~ ^[0-9]+$ ]] || more=0
    [ "${free:-0}" -lt 16 ] || [ "$more" -lt 60 ] || { room=1; break; }
    [ "$minute" != 0 ] || say "disk: ${free:-no} GB free on this Mac's own disk and $more GB that macOS would free: part $k waits for 16 and 60"
    [ "$minute" = 20 ] || { sleep 60 & wait $!; }
  done
  [ -n "$room" ] || { say "stopped: disk, ${free:-no} GB free on this Mac's own disk and $more GB that macOS would free: a part needs 16 and 60"; exit 1; }
  say "part $k (${now}): starts"
  bash scripts/tap-matrix/run.sh --part "$run:$k" > "$log" 2>&1 & child=$!
  wait "$child"; rc=$?; child=""; cat "$log"
  # Its step, its Simulator and its stub may still be there: another attempt would run beside them.
  if grep -q "STOP FAILED" "$log"; then say "part $k couldn't be stopped cleanly: end what it left (its log names it), then start this again"; exit 1; fi
  if grep -q "ci_part: mac-$k is not in the plan" "$log"; then [ -z "$of" ] && [ "$k" -gt 1 ] && { say "all $((k - 1)) parts are done"; break; }; exit 1; fi
  after="$(state "$k")"
  [ "$after" != "$now" ] || { say "part $k didn't start (exit $rc)"; exit 1; }   # no attempt was made: the log says why
  [ "$after" != finished ] || [ "$rc" = 0 ] || found=1
done
[ "$found" = 0 ] || say "some of the parts found failures: the record will say which"
say "hand them over: bash scripts/tap-matrix/publish_part.sh $run"
