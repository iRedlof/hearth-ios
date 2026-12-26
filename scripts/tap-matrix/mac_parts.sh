#!/bin/bash
# Every part of the Mac's share of a split run, one after another: mac_parts.sh <run id> [<parts in all>, or ""] [--hold]
# (--hold goes to run.sh: a planned break between two methods, and a stop that waits for the word to go on.)
# (The plan fixed the parts before the first tap; run.sh --part <run id>:<k> runs one. The count is the plan's; without it
# this goes on until the plan has no further part.)
#
# A part that ran to its end is run again only when all that failed in it is on repeats.py's closed list, at most twice, with
# the reasons written first. One that was stopped is repeated whole, unless
# something in it had failed: a repeat can't clear that (ci_assemble.py, rule 7), so nothing more is run. After three stopped
# attempts of a part, or without room for a Simulator, it stops too: a part starts with 14 GB free on this Mac's own disk
# (a Simulator grows to about 7) and 60 GB that macOS would free by itself. Not there: it waits 20 minutes at most (coordinator, 2026-12-23).
# A part with one of ci_part.py's LONG_RUNS needs 20 and 60. While they aren't there, the next part that isn't one goes first; it is looked at again
# before every part, and only when nothing else is left is its room waited for. So it steps back and is never left out: the plan stays what it was.
# A tap that sent a command no case declares ends it all, exit 86, now and at every later start (stop_rule.py): the reviewer first.
# The parts not run yet can be started again by hand, once part-<run id>/GO-ON-PARTS says exactly, for each STOPPED in its order,
#   go on with the other parts after mac-<k>/attempt-<n>/STOPPED <that file's sha256>
# Only main's word makes one (2026-12-25). Their results count; the stopped part isn't run again, and the exit stays 86 to the end.
# Every attempt stays in its folder.
# Then: publish_part.sh <run id>.
set -uo pipefail
run="${1:?usage: mac_parts.sh <run id> [<parts>]}"; of="${2:-}"; hold="${3:-}"; child=""
[[ "$run" =~ ^[0-9]+$ ]] && [[ "$of" =~ ^[0-9]*$ ]] || { echo "mac_parts: the run id and the number of parts are numbers"; exit 2; }
[ -z "$hold" ] || [ "$hold" = --hold ] || { echo "mac_parts: after the number of parts comes --hold or nothing"; exit 2; }
repo="$(git rev-parse --show-toplevel)"; cd "$repo" || exit 1; sha="$(git rev-parse HEAD)"
root="${TAPMATRIX_PARTS_ROOT:-/Volumes/xHome/Github/hearth-task-artifacts/tap-matrix/runs}/${sha:0:10}/part-$run"
say() { echo "[mac_parts $(date +%H:%M:%S)] $*"; }
trap '[ -z "$child" ] || kill -TERM "$child" 2>/dev/null; [ -z "$child" ] || wait "$child"; say "stopped"; exit 143' TERM INT
# What macOS would free by itself for a program that needs it, in GB. Only read. 10 s at most; a read that fails or takes longer is 0.
important() { perl -e 'alarm shift; exec @ARGV' 10 osascript -l JavaScript -e 'ObjC.import("Foundation"); var v = Ref(), k = $.NSURLVolumeAvailableCapacityForImportantUsageKey; $.NSURL.fileURLWithPath("/System/Volumes/Data").getResourceValueForKeyError(v, k, null) ? Math.floor(ObjC.unwrap(v[0]) / 1073741824) : 0' 2>/dev/null || echo 0; }
state() { python3 -I scripts/tap-matrix/ci_part.py state --dir "$root" --part "mac-$1"; }   # finished, new, stopped N, repeat N: why, or failed: why
# Which parts need 20, from the plan the first part left here with GitHub's build (it has none of them: ci_plan.py). Not there yet: any later part is one.
plan="${root%/*}/build-$run/said/plan.json"; many="$of"; long="?"
need() {   # need <part>: $gb
  if [ "$long" = "?" ] && [ -f "$plan" ]; then
    read -r many long <<< "$(python3 -I scripts/tap-matrix/ci_part.py room --plan "$plan" || echo unread)"
    [[ "$many" =~ ^[0-9]+$ ]] || { many="$of"; long="?"; }
  fi
  if [ "$1" = 1 ]; then gb=14; elif [ "$long" = "?" ]; then gb=20; else case ",$long," in *",$1,"*) gb=20 ;; *) gb=14 ;; esac; fi
}
look() { free="$(df -Pk /System/Volumes/Data 2>/dev/null | awk 'NR == 2 { print int($4 / 1048576) }')"; more="$(important)"; [[ "$more" =~ ^[0-9]+$ ]] || more=0; [ "${free:-0}" -ge "$gb" ] && [ "$more" -ge 60 ]; }
word() { echo "go on with the other parts after ${1#"$root"/} $(shasum -a 256 < "$1" | cut -c1-64)"; }
undeclared() {   # any attempt of any part of this run, looked for before every start
  local f; for f in "$root"/mac-*/attempt-*/STOPPED; do
    [ ! -e "$f" ] || grep -Fxq -- "$(word "$f")" "$root/GO-ON-PARTS" 2>/dev/null || { say "STOPPED: a tap sent a command no case declares, nothing more is tapped: $f"; exit 86; }
  done
}
stays_red() {   # stays_red <exit>: however it ends, a stop with its word is still a stop
  local f; for f in "$root"/mac-*/attempt-*/STOPPED; do [ ! -e "$f" ] || { [ "$1" = 86 ] || say "this run stays stopped: $f"; exit 86; }; done
}
trap 'stays_red $?' EXIT
startable() {   # startable <part> <its state>: ends it all when no repeat can help that part
  case "$2" in
    undeclared:*) say "part $1: STOPPED, ${2#undeclared: }"; exit 86 ;;
    failed:*) say "part $1 was stopped after a failure, which no repeat clears: ${2#failed: }"; exit 1 ;;
    "stopped "*) [ "${2#stopped }" -lt 3 ] || { say "part $1 was stopped ${2#stopped } times"; exit 1; } ;;
  esac
}
log="$(mktemp)"; k=1; found=0; back=""
while [ -z "$of" ] || [ "$k" -le "$of" ]; do
  undeclared
  now="$(state "$k")" || { say "part $k's attempts can't be read"; exit 1; }
  case "$now" in finished) k=$((k + 1)); continue ;; left:*) say "part $k: ${now#left: }"; k=$((k + 1)); continue ;; esac
  startable "$k" "$now"   # before it steps back: the others would run for hours for a record that can't be made any more
  p="$k"; need "$k"
  if [ "$gb" = 20 ] && ! look; then
    for ((j = k + 1; j <= ${many:-0}; j++)); do   # never `seq`: macOS's counts down when nothing is left
      need "$j"; [ "$gb" = 14 ] || continue
      other="$(state "$j")" || { say "part $j's attempts can't be read"; exit 1; }
      case "$other" in finished|left:*) continue ;; esac
      startable "$j" "$other"; p="$j"; now="$other"; break
    done
    if [ "$p" != "$k" ] && [ "$back" != "$k" ]; then back="$k"; say "disk: ${free:-no} GB free and $more GB that macOS would free: part $k waits for 20 and 60, the others go first"; fi
    need "$p"
  fi
  room=""
  for minute in $(seq 0 20); do
    ! look || { room=1; break; }
    [ "$minute" != 0 ] || say "disk: ${free:-no} GB free on this Mac's own disk and $more GB that macOS would free: part $p waits for $gb and 60"
    [ "$minute" = 20 ] || { sleep 60 & wait $!; }
  done
  [ -n "$room" ] || { say "stopped: disk, ${free:-no} GB free on this Mac's own disk and $more GB that macOS would free: part $p needs $gb and 60"; exit 1; }
  say "part $p (${now}): starts"
  bash scripts/tap-matrix/run.sh --part "$run:$p" $hold > "$log" 2>&1 & child=$!
  wait "$child"; rc=$?; child=""; cat "$log"
  undeclared; [ "$rc" != 86 ] || { say "part $p stopped with 86, an undeclared command, and left no STOPPED: nothing more is tapped"; exit 86; }
  # Its step, its Simulator and its stub may still be there: another attempt would run beside them.
  if grep -q "STOP FAILED" "$log"; then say "part $p couldn't be stopped cleanly: end what it left (its log names it), then start this again"; exit 1; fi
  if grep -q "ci_part: mac-$p is not in the plan" "$log"; then [ -z "$of" ] && [ "$p" -gt 1 ] && { say "all $((p - 1)) parts are done"; break; }; exit 1; fi
  after="$(state "$p")"
  [ "$after" != "$now" ] || { say "part $p didn't start (exit $rc)"; exit 1; }   # no attempt was made: the log says why
  [ "$after" != finished ] || [ "$rc" = 0 ] || found=1
done
[ "$found" = 0 ] || say "some of the parts found failures: the record will say which"
say "hand them over: bash scripts/tap-matrix/publish_part.sh $run"
