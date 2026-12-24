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
# What the Simulator's test reads and writes by path is in the run's own folder, never on the evidence's disk (2026-12-24).
on_internal() {   # on_internal <the script's text>
  local p; for p in 'TEST_RUNNER_TAPMATRIX_CASES="$work/cases.json"' 'cp "$cases_path" "$work/cases.json" ||' '-resultBundlePath "$work/' 'mv "$work/$m.xcresult" "$evidence/"'; do
    [[ "$1" == *"$p"* ]] || return 1
  done
}
text="$(cat "$here/sim_session.sh")"
on_internal "$text" && echo "ok   the test reads its cases and writes its result bundle in the run's own folder" || { echo "FAIL a Simulator's path on the evidence's disk"; exit 1; }
for m in 's|CASES="$work/cases.json"|CASES="$cases_path"|' 's|-resultBundlePath "$work/|-resultBundlePath "$evidence/|'; do
  other="$(sed "$m" <<< "$text")"; [ "$other" != "$text" ] || { echo "FAIL mutant changed nothing: $m"; exit 1; }
  ! on_internal "$other" || { echo "FAIL mutant NOT caught: $m"; exit 1; }; echo "ok   mutant caught: $m"
done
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
# Safety alerts: off for every method but those whose groups ask for it, set between the Simulator's stop and its start.
PYTHONPATH="$here" python3 - "$t" "$here" <<'PY' && echo "ok   Safety alerts: on only where a method's groups say so, one key, and set while the Simulator is stopped" || { echo "FAIL safety alerts"; exit 1; }
import os, plistlib, sys
import safety_alerts as a
t, here = sys.argv[1:]; p = os.path.join(t, "Library/Preferences/group.com.rohit.hearth.plist"); held = lambda: plistlib.load(open(p, "rb"))
assert a.set_switch(t, False) is False and not os.path.exists(p), "a new install is left alone"
assert a.set_switch(t, True) is False and held() == {a.KEY: True} and a.set_switch(t, True) is True
plistlib.dump({a.KEY: True, "x": [1]}, open(p, "wb")); assert a.set_switch(t, False) is True and held() == {"x": [1]}
g = [{"method": "m", "seed": {"safetyAlerts": True}}, {"method": "n", "seed": {}}, {"method": "o"}]
assert a.wanted(g, "m") and not a.wanted(g, "n") and not a.wanted(g, "o") and not a.wanted(g, "testSelfX")
try: a.wanted(g + [{"method": "m", "seed": {}}], "m"); raise SystemExit("a method with both was taken")
except ValueError: pass
# What the method before left open on a ChargePoint card is closed, each alone, and nothing else is touched.
plistlib.dump({"x": [1], **{k: b"step" for k in a.OPEN_STEPS}}, open(p, "wb"))
assert [a.set_switch(t, False, k) for k in a.OPEN_STEPS] == [True, True] and held() == {"x": [1]} and not any(a.set_switch(t, False, k) for k in a.OPEN_STEPS)
# Goodnight's settings are lent the same way: another method finds none, and nothing else is touched.
import json
plistlib.dump({"x": [1]}, open(p, "wb")); mine = a.goodnight(21)
assert a.set_switch(t, True, a.GOODNIGHT, mine) is False and held() == {"x": [1], a.GOODNIGHT: mine} and a.set_switch(t, False, a.GOODNIGHT, mine) is True and held() == {"x": [1]}
a.set_switch(t, True, a.GOODNIGHT, a.goodnight(9)); a.set_switch(t, True, a.GOODNIGHT, mine); assert held()[a.GOODNIGHT] == mine, "old hours stayed"
on = lambda c, h: (c["startHour"] <= h < c["endHour"]) if c["startHour"] < c["endHour"] else h >= c["startHour"] or h < c["endHour"]
for h in range(24):
    c = json.loads(a.goodnight(h)); assert c["enabled"] and c["startHour"] != c["endHour"] and all(on(c, (h + k) % 24) for k in range(23)), h
assert a.wanted([{"method": "m", "seed": {"goodnight": True}}], "m", "goodnight") and not a.wanted(g, "m", "goodnight")
kit = open(here + "/../../HearthKit/Sources/HearthKit/Goodnight/GoodnightStore.swift").read(), open(here + "/../../HearthKit/Sources/HearthKit/Goodnight/GoodnightConfig.swift").read()
assert f'"{a.GOODNIGHT}"' in kit[0] and all(f"var {k}:" in kit[1] for k in json.loads(mine)), "Goodnight's settings changed"
s = open(here + "/sim_session.sh").read(); s = s[s.index("\nmethod)"):]
assert s.index('simctl shutdown "$udid"') < s.index("safety_alerts.py") < s.rindex('simctl boot "$udid"') < s.index("xcodebuild test-without-building"), "not between the stop and the start"
assert f'"{a.KEY}"' in open(here + "/../../Shared/HouseFeaturesStore.swift").read(), "the app's own key changed"
PY
bash "$here/test_stop_rule.sh" || exit 1   # the run's own stop after a command nobody declared
echo "sim_only: all tests passed"
