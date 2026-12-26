"""safety_alerts.py <cases.json> <method> <the App Group's folder>: Hearth's "Safety alerts" switch as the method needs it, set while its
Simulator is shut down, so that nothing holds an older value: off, as in a new install, and on only where the method's groups say so
(seed "safetyAlerts"). Goodnight's own settings the same way (seed "goodnight"): on for the 23 hours from now, or gone. With it on, an Arm that isn't confirmed is sent a second time (#333), so a method that turned it on by its own taps
must not leave it on for the next. A ChargePoint question the method before left open is closed. Prints a line when the switch was changed; exit 1: it couldn't be."""
import json
import datetime
import os
import plistlib
import sys

KEY = "houseFeatures.safetyEnabled"   # Shared/HouseFeaturesStore.swift
# The ChargePoint question left open on the widget or the Live Activity: a failed or unanswered one stands for 5 minutes, so it covered the next
# method's card (practice of 12-23: 12 Beacon cases never tapped). Each method starts without one, as it starts without a running command.
OPEN_STEPS = ("cp.pendingConfirm.widget", "cp.pendingConfirm.liveActivity")   # Shared/CpPendingConfirmStore.swift
GOODNIGHT = "goodnight.config"   # HearthKit GoodnightStore.swift


def goodnight(hour):
    """GoodnightConfig as Hearth stores it (its hours are the phone's own): it may run now and for the next 22 hours."""
    return json.dumps({"enabled": True, "startHour": hour, "endHour": (hour + 23) % 24, "armMode": "night", "keepOnLights": []}).encode()


def wanted(groups, method, seed="safetyAlerts"):
    said = {bool((g.get("seed") or {}).get(seed)) for g in groups if g["method"] == method}
    if len(said) > 1:
        raise ValueError(f"{method} has groups with the switch on and groups with it off")
    return said == {True}


def set_switch(folder, on, key=KEY, value=True):
    """Whether it was set before. Only this one key is touched."""
    path = os.path.join(folder, "Library", "Preferences", "group.com.rohit.hearth.plist")
    held = {}
    if os.path.exists(path):
        with open(path, "rb") as f:
            held = plistlib.load(f)
    was = held.get(key)
    if (was == value) if on else key not in held:
        return bool(was)
    new = {k: v for k, v in held.items() if k != key}
    if on:
        new[key] = value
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
            groups = json.load(f)["groups"]
        on, night = wanted(groups, sys.argv[2]), wanted(groups, sys.argv[2], "goodnight")
        was = set_switch(sys.argv[3], on)
        had = set_switch(sys.argv[3], night, GOODNIGHT, goodnight(datetime.datetime.now().hour))
        steps = [k for k in OPEN_STEPS if set_switch(sys.argv[3], False, k)]
        if steps:
            print(f"closed what the method before left open: {', '.join(steps)}")
        if night or had:
            print(f"Goodnight is {'lent to this method' if night else 'off again'}")
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as e:
        sys.exit(f"Safety alerts couldn't be set: {e}")
    if on or was:
        print(f"Safety alerts {'on' if on else 'off'} for this method" + (", left on by an earlier one" if was and not on else ""))
