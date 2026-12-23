#!/bin/bash
# A long command behind a hosted job's steps (tap-matrix-sim.yml): it runs on by itself, and each step only looks at it for a few minutes.
#
#   behind.sh start <dir> <command…>
#   behind.sh look <dir> <until, epoch> <this look> <the last look> [<file>]
#   behind.sh end <dir>
#
# GitHub uploads an artifact between a job's steps only: a step that runs for hours uploads nothing, and when the machine is lost all of it
# is (three times on 2026-12-22). So no step runs for longer than LOOK seconds, and GitHub's own upload action comes after each one.
# look: comes back when the command has ended, at <until>, after LOOK seconds, or as soon as <file> has a line more, if enough looks are
#       left to reach <until> without that one. Says on its last line whether another look is needed: "over" or "goes on".
# end:  the command's own exit status. If it still runs, it is stopped (its own process group, by its saved id) and this fails.
set -uo pipefail
LOOK="${BEHIND_LOOK:-300}"; do_="$1"; dir="$2"; shift 2
lines() { [ -f "${1:-}" ] && wc -l < "$1" | tr -d ' ' || echo 0; }
runs() { [ ! -f "$dir/rc" ] && kill -0 "$(cat "$dir/pid")" 2>/dev/null; }
show() {   # what the command has said since the last look
  local from to; from="$(cat "$dir/shown" 2>/dev/null || echo 0)"; to="$(lines "$dir/log")"
  [ "$to" -le "$from" ] || sed -n "$((from + 1)),${to}p" "$dir/log"; echo "$to" > "$dir/shown"
}
case "$do_" in
start)
  mkdir -p "$dir"; [ ! -e "$dir/pid" ] || { echo "behind: $dir already has a command"; exit 2; }
  # A session of its own, so that it outlives the step and is one group to stop.
  perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' bash -c 'd="$1"; shift; "$@"; echo $? > "$d/rc.new"; mv "$d/rc.new" "$d/rc"' behind "$dir" "$@" \
    > "$dir/log" 2>&1 < /dev/null &
  echo $! > "$dir/pid" ;;
look)
  until="$1"; at="$2"; last="$3"; file="${4:-}"; began=$(date +%s); had="$(lines "$file")"
  while runs; do
    now=$(date +%s)
    [ "$now" -lt "$until" ] && [ $((now - began)) -lt "$LOOK" ] || break
    [ -z "$file" ] || [ "$(lines "$file")" -le "$had" ] || [ $(( (last - at) * LOOK )) -lt $((until - now)) ] || break
    sleep "${BEHIND_STEP:-5}"
  done
  show
  if runs && [ "$(date +%s)" -lt "$until" ]; then echo "goes on"; else echo "over"; fi ;;
end)
  show; pid="$(cat "$dir/pid")" || exit 1
  if runs; then
    echo "::error title=Stopped::it still ran when the job's time was up, and was stopped"
    kill -TERM -- "-$pid" 2>/dev/null; sleep 5; kill -KILL -- "-$pid" 2>/dev/null; exit 1
  fi
  [ -f "$dir/rc" ] || { echo "::error title=Lost::it ended without a word"; exit 1; }
  exit "$(cat "$dir/rc")" ;;
*) echo "usage: behind.sh start | look | end"; exit 2 ;;
esac
