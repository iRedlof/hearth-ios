"""safety_alerts.py <cases.json> <method> <the App Group's folder>: Hearth's "Safety alerts" switch as the method needs it, set while its
Simulator is shut down, so that nothing holds an older value: off, as in a new install, and on only where the method's groups say so
(seed "safetyAlerts"). With it on, an Arm that isn't confirmed is sent a second time (#333), so a method that turned it on by its own taps
must not leave it on for the next. Prints a line when the switch was changed; exit 1: it couldn't be."""
import json
import os
import plistlib
import sys

KEY = "houseFeatures.safetyEnabled"   # Shared/HouseFeaturesStore.swift


def wanted(groups, method):
    said = {bool((g.get("seed") or {}).get("safetyAlerts")) for g in groups if g["method"] == method}
    if len(said) > 1:
        raise ValueError(f"{method} has groups with the switch on and groups with it off")
    return said == {True}


def set_switch(folder, on):
    """Whether it was on before. Only this one key is touched."""
    path = os.path.join(folder, "Library", "Preferences", "group.com.rohit.hearth.plist")
    held = {}
    if os.path.exists(path):
        with open(path, "rb") as f:
            held = plistlib.load(f)
    was = held.get(KEY)
    if on == bool(was) and (on or KEY not in held):
        return bool(was)
    new = {k: v for k, v in held.items() if k != KEY}
    if on:
        new[KEY] = True
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".new", "wb") as f:
        plistlib.dump(new, f, fmt=plistlib.FMT_BINARY)
    os.replace(path + ".new", path)
    return bool(was)


if __name__ == "__main__":
    try:
        if not os.path.isdir(sys.argv[3]):
            raise ValueError("the App Group's folder isn't there")
        with open(sys.argv[1], encoding="utf-8") as f:
            on = wanted(json.load(f)["groups"], sys.argv[2])
        was = set_switch(sys.argv[3], on)
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as e:
        sys.exit(f"Safety alerts couldn't be set: {e}")
    if on or was:
        print(f"Safety alerts {'on' if on else 'off'} for this method" + (", left on by an earlier one" if was and not on else ""))
