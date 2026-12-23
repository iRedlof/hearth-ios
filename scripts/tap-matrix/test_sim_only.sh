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
grep -n "simctl install\|simctl uninstall" "$here"/sim_session.sh | grep -q "uninstall" && { echo "FAIL simctl uninstall used"; exit 1; } || echo "ok   nothing is uninstalled; installs go only to the checked Simulator"
grep -q 'assert_simulator "$udid"' "$here/sim_session.sh" && echo "ok   every Simulator step checks its UDID first" || { echo "FAIL no UDID check"; exit 1; }
# A method's limit against a hang: 60 min, 120 for a Gate, and its own for the nine long ones beside keys, each of them in a full run.
PYTHONPATH="$here" python3 - "$here/../../docs/tap-matrix/cases.json" <<'PY' && echo "ok   an ordinary method keeps 60 min; a Gate has 120; only the nine named have their own; a new one beside keys has to be placed" || { echo "FAIL the methods' limits"; exit 1; }
import json, sys
import method_limit as l
groups = json.load(open(sys.argv[1]))["groups"]; at = {m: l.seconds(groups, m) for m in {g["method"] for g in groups}}
gates = {g["method"] for g in groups if g.get("alone")}; full = {g["method"] for g in groups if not g.get("proofOnly")}
assert gates and all(at[m] == 7200 for m in gates) and not gates & set(l.NEAR)
assert set(l.NEAR) <= full and len(l.NEAR) == 9 and all(m.startswith("testNear") and 3600 < at[m] <= 133 * 60 for m in l.NEAR), l.NEAR
assert all(s == 3600 for m, s in at.items() if m not in gates and m not in l.NEAR) and at["testWidget00"] == at["testNearLightsLargeEdges0"] == 3600
assert l.seconds([], "testGone") == 3600 and l.seconds([{"method": "testNearNewGate", "alone": True}], "testNearNewGate") == 7200
assert not l.unplaced(groups), ("a method beside keys in neither list", l.unplaced(groups))
assert l.unplaced(groups + [{"method": "testNearNew", "ownRead": "x"}]) == ["testNearNew"], "a new one would get 60 min by oversight"
assert l.unplaced([g for g in groups if g["method"] != "testNearLightsLarge"]) == ["testNearLightsLarge"], "a name that is gone"
PY
grep -q 'limit="$(python3 -I "$here/method_limit.py" "$cases_path" "$m")" || limit=3600' "$here/sim_session.sh" && grep -q -- '-gt "$limit" \]' "$here/sim_session.sh" \
  && grep -q 'its limit: $((limit / 60)) min' "$here/sim_session.sh" && echo "ok   the session stops a method at that limit, and says which it was" || { echo "FAIL the session doesn't use the limit"; exit 1; }
echo "sim_only: all tests passed"
