#!/bin/bash
# old-drawing.sh <old Hearth.app> <the new build's folder> <evidence folder, new>: a card drawn by TestFlight 101, tapped after the new version is
# installed over it (testOldDrawing). PRACTICE ONLY: a debug build of 101's commit on a Simulator, no record. The caller holds both locks (xcodebuild.lock, then
# sim-03.lock) and has looked at the disk. It installs only these two apps, on the Simulator it made itself, and says what is installed by the
# widget's own files: both apps carry the same version number. Exit 0: every round passed; 1: one didn't; 2: not started.
set -uo pipefail
exec </dev/null
here="$(cd "$(dirname "$0")" && pwd)"; old="${1:-}"; build="${2:-}"; out="${3:-}"
no() { echo "old-drawing.sh: NOT STARTED: $*"; exit 2; }
new="$build/Build/Products/Debug-iphonesimulator/Hearth.app"
[ -d "$old" ] && [ -d "$new" ] || no "an app isn't there"
[ -n "$out" ] && [ ! -e "$out" ] || no "the evidence folder is missing or there already"
tests="$(ls "$build"/Build/Products/*.xctestrun 2>/dev/null)"; [ -n "$tests" ] && [ "$(wc -l <<< "$tests")" -eq 1 ] || no "not exactly one .xctestrun in $build"
code() {   # code <Hearth.app>: the widget extension's own code, whatever the build calls its files
  local w="$1/PlugIns/HearthWidgets.appex"; [ -f "$w/HearthWidgets" ] || return 1
  ( cd "$w" && find . -maxdepth 1 -type f \( -name HearthWidgets -o -name '*.dylib' \) | LC_ALL=C sort | tr '\n' '\0' | xargs -0 shasum -a 256 ) | shasum -a 256 | cut -d' ' -f1
}
old_code="$(code "$old")" && new_code="$(code "$new")" || no "a widget's code can't be read"
[ "$old_code" != "$new_code" ] || no "both apps have the same widget"
mkdir -p "$out"
run="olddraw-$(date +%H%M%S)-$$"; work="$(mktemp -d "/private/tmp/tapmatrix-run-$run.XXXXXX")" || no "no work folder"
desk="$work/install"; mkdir "$desk"
# simctl and the Simulator read both apps and the tests from this run's own folder, on the internal disk (run.sh does the same).
mkdir "$work/old" && cp -R "$old" "$work/old/Hearth.app" && diff -rq "$old" "$work/old/Hearth.app" || no "the old app couldn't be copied to the internal disk"
cp -R "$build/Build/Products" "$work/products" && diff -rq "$build/Build/Products" "$work/products" || no "the new build couldn't be copied to the internal disk"
old="$work/old/Hearth.app"; new="$work/products/Debug-iphonesimulator/Hearth.app"; tests="$work/products/$(basename "$tests")"
export TAPMATRIX_WORK="$work" TAPMATRIX_EVIDENCE="$out" TAPMATRIX_RUN="$run" TAPMATRIX_DEVICE="${TAPMATRIX_DEVICE:-iPhone 17 Pro}" TAPMATRIX_APP="$new" TAPMATRIX_XCTESTRUN="$tests"
export TAPMATRIX_RESULTS_FILE="$out/results.jsonl" TEST_RUNNER_TAPMATRIX_INSTALL="$desk"
: > "$TAPMATRIX_RESULTS_FILE"; echo testOldDrawing > "$work/expected-methods.txt"
say() { echo "[old drawing $(date +%H:%M:%S)] $*" | tee -a "$out/old-drawing.log"; }
say "old: $old ($old_code)"; say "new: $new ($new_code)"; say "tests: $tests"
clerk=""
end() { trap '' TERM INT; [ -z "$clerk" ] || { kill "$clerk" 2>/dev/null; wait "$clerk" 2>/dev/null; }; bash "$here/sim_session.sh" teardown; rm -rf "$work/old" "$work/products"; }
trap end EXIT; trap 'exit 143' TERM INT
bash "$here/sim_session.sh" setup && bash "$here/sim_session.sh" stub || { say "NOT STARTED: the Simulator or the stub"; exit 2; }
udid="$(cat "$work/udid")"
serve() {   # the clerk: one request at a time, "<id> old" or "<id> new", nothing else
  local id which from there is
  while :; do
    sleep 0.1; [ -f "$desk/ask" ] || continue
    read -r id which < "$desk/ask"; rm -f "$desk/ask"
    [[ "$id" =~ ^[0-9A-F-]{36}$ ]] || { say "refused: not a request"; continue; }
    case "$which" in old) from="$old" ;; new) from="$new" ;; *) say "refused: '$which'"; continue ;; esac
    python3 -I "$here/sim_only.py" "$udid" --name "tapmatrix-$run" || { say "refused: not this run's Simulator"; continue; }
    say "installing the $which app"; xcrun simctl install "$udid" "$from" >> "$out/old-drawing.log" 2>&1
    there="$(xcrun simctl get_app_container "$udid" com.rohit.hearth app 2>/dev/null)"; there="$(code "$there")"
    case "$there" in "$old_code") is=old ;; "$new_code") is=new ;; *) is=neither ;; esac
    say "installed now: $is"
    printf '{"installed":"%s","code":"%s","at":%s}\n' "$is" "$there" "$(date +%s)" > "$desk/part" && mv "$desk/part" "$desk/done-$id.json"
  done
}
serve & clerk=$!
bash "$here/sim_session.sh" method testOldDrawing; rc=$?
rows="$work/runner-testOldDrawing.jsonl"; cp "$rows" "$work/test-testOldDrawing.log" "$out/" 2>/dev/null
# Four rounds, each with its own result; the method's exit alone proves nothing.
python3 -I - "$rows" <<'PY' | tee -a "$out/old-drawing.log"
import json, os, sys
rows = [json.loads(l) for l in open(sys.argv[1])] if os.path.exists(sys.argv[1]) else []
want = ["Arm home", "Disarm", "Close", "Check again"]; by = {w: [r for r in rows if r.get("target") == w] for w in want}
for w in want: print(f"{w}: {[(r.get('result'), r.get('detail')) for r in by[w]] or 'NOT RUN'}")
print("ALL FOUR PASSED" if len(rows) == 4 and all(len(v) == 1 and v[0].get("result") == "passed" for v in by.values()) else "NOT ALL PASSED")
PY
/usr/bin/grep -q "^ALL FOUR PASSED$" "$out/old-drawing.log" && [ "$rc" = 0 ] && exit 0
exit 1
