#!/bin/bash
# I4: the harness only targets a Simulator it created. sim_only.py refuses a physical device's id,
# an unknown id and any other Simulator; and no tap-matrix script names a device destination or a
# device tool (devicectl, ios-deploy, simctl against an id it didn't check).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
cat > "$t/devices.json" <<'J'
{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
  {"udid": "11111111-1111-1111-1111-111111111111", "name": "tapmatrix-abc", "state": "Booted"},
  {"udid": "22222222-2222-2222-2222-222222222222", "name": "hearth-qa-live-03", "state": "Booted"}]}}
J
ok()  { python3 -I "$here/sim_only.py" "$1" --devices-json "$t/devices.json" >/dev/null && echo "ok   $2" || { echo "FAIL $2"; exit 1; }; }
no()  { if python3 -I "$here/sim_only.py" "$1" --devices-json "$t/devices.json" >/dev/null; then echo "FAIL $2"; exit 1; else echo "ok   $2"; fi; }
ok 11111111-1111-1111-1111-111111111111 "the run's own Simulator is allowed"
no 22222222-2222-2222-2222-222222222222 "another lane's Simulator is refused"
no 00008140-001A2B3C4D5E801E "a physical device id is refused"
no "" "an empty id is refused"
python3 -I "$here/sim_only.py" 11111111-1111-1111-1111-111111111111 --name tapmatrix-abc --devices-json "$t/devices.json" >/dev/null \
  && echo "ok   pinned to this run's own name, its Simulator is allowed" || { echo "FAIL pinned own"; exit 1; }
if python3 -I "$here/sim_only.py" 11111111-1111-1111-1111-111111111111 --name tapmatrix-def --devices-json "$t/devices.json" >/dev/null; then
  echo "FAIL another run's tapmatrix Simulator was allowed"; exit 1; else echo "ok   another run's tap-matrix Simulator is refused when pinned"; fi
# No script may reach a device: only `id=$udid` (checked) or the generic Simulator destination.
if grep -n -E "devicectl|ios-deploy|idevice|platform=iOS[^ S]|platform=iOS\"|-destination [\"']?generic/platform=iOS[\"' ]" "$here"/*.sh "$here"/*.py | grep -v "test_sim_only.sh" | grep -v "iOS Simulator"; then
  echo "FAIL a tap-matrix script names a device destination or tool"; exit 1
fi
echo "ok   no tap-matrix script names a device destination or tool"
grep -nE "sim(ctl| [0-9]+) uninstall" "$here"/sim_session.sh | grep -q "uninstall" && { echo "FAIL simctl uninstall used"; exit 1; } || echo "ok   nothing is uninstalled; installs go only to the checked Simulator"
grep -q 'assert_simulator "$udid"' "$here/sim_session.sh" && echo "ok   every Simulator step checks its UDID first" || { echo "FAIL no UDID check"; exit 1; }
# A step that couldn't put the Simulator in the method's own state ends the method before its first tap, without a result (the real
# sim_session.sh on stand-ins, its minutes made seconds).
s="$t/repo/scripts/tap-matrix"; mkdir -p "$s" "$t/repo/docs/tap-matrix" "$t/bin" "$t/w"; cp "$here"/*.py "$s/"; cp "$here/../../docs/tap-matrix/cases.json" "$t/repo/docs/tap-matrix/"
sed 's/sim 60 /sim 1 /; s/sim 900 /sim 1 /' "$here/sim_session.sh" > "$s/sim_session.sh"
echo 11111111-1111-1111-1111-111111111111 > "$t/w/udid"; echo https://127.0.0.1:1 > "$t/w/stub.url"
cat > "$t/bin/xcrun" <<'SH'
#!/bin/bash
echo "$2" >> "$T/calls"; [ "$2" != "${HANGS:-}" ] || exec sleep 20; [ "$2" != "${FAILS:-}" ] || exit 5
[ "$2" != list ] || cat "$T/devices.json"
[ "$2" != get_app_container ] || [ -n "${NAMELESS:-}" ] || printf 'group.com.rohit.hearth\t%s\n' "$T/group"
SH
printf '#!/bin/bash\necho xcodebuild >> "$T/calls"; exit 1\n' > "$t/bin/xcodebuild"; printf '#!/bin/bash\nshift; exec "$@"\n' > "$t/bin/taskpolicy"; chmod +x "$t/bin/"*
method() {   # method <what is wrong> <words, or empty: xcodebuild starts>
  : > "$t/calls"; rm -f "$t/w/methods.jsonl"
  env PATH="$t/bin:$PATH" T="$t" ${1:-A=1} TAPMATRIX_WORK="$t/w" TAPMATRIX_EVIDENCE="$t/w" TAPMATRIX_RUN=abc TAPMATRIX_XCTESTRUN=x TAPMATRIX_RESULTS_FILE="$t/w/r.jsonl" \
    bash "$s/sim_session.sh" method testApp > "$t/log" 2>&1 && rc=0 || rc=$?
  if [ -z "$2" ]; then grep -q xcodebuild "$t/calls"; else [ "$rc" = 1 ] && grep -q "testApp: NOT RUN, $2" "$t/log" && ! grep -q xcodebuild "$t/calls" && [ ! -e "$t/w/methods.jsonl" ]; fi \
    || { cat "$t/log" "$t/calls"; echo "FAIL a method with ${1:-nothing wrong} (exit $rc)"; exit 1; }
}
last="$t/group/Library/Application Support/CPBrain"; mkdir -p "$last"; echo '{}' > "$last/cp-brain-command.json"
method "" ""; [ ! -e "$last/cp-brain-command.json" ] || { echo "FAIL the last method's command is still there"; exit 1; }
method HANGS=ui "the text size large couldn't be set"; method FAILS=ui "the text size large couldn't be set"
method HANGS=get_app_container "the app's folder wasn't named (exit 142)"; method FAILS=get_app_container "the app's folder wasn't named (exit 5)"
method NAMELESS=1 "the app's folder wasn't named (exit 0)"; mkdir "$last/cp-brain-command.json"; method "" "the last method's command couldn't be cleared"; rmdir "$last/cp-brain-command.json"
method HANGS=bootstatus "the Simulator didn't start"
echo "ok   a text size that isn't set, a last command that can't be looked for or a Simulator that doesn't start: the method isn't run"
echo "sim_only: all tests passed"
