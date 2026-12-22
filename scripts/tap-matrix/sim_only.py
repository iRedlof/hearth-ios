#!/usr/bin/env python3
"""I4: exit 0 only if <udid> is a Simulator (in `xcrun simctl list devices -j`) named `tapmatrix-*`,
i.e. one this harness created. A physical device's id, or any other Simulator, exits 1.
Usage: sim_only.py <udid> [--name NAME] [--devices-json FILE]   (the file stands in for simctl in the tests)
--name pins it to this run's own Simulator (`tapmatrix-<sha>`): another run's is refused too."""
import json, subprocess, sys


def simulators(devices_json=None):
    raw = open(devices_json).read() if devices_json else subprocess.run(
        ["xcrun", "simctl", "list", "devices", "-j"], capture_output=True, text=True, check=True).stdout
    out = {}
    for runtime, devices in json.loads(raw).get("devices", {}).items():
        for d in devices:
            out[d["udid"]] = d["name"]
    return out


def main():
    if len(sys.argv) < 2:
        print("usage: sim_only.py <udid>"); return 2
    udid = sys.argv[1]
    dj = sys.argv[sys.argv.index("--devices-json") + 1] if "--devices-json" in sys.argv else None
    sims = simulators(dj)
    if udid not in sims:
        print(f"sim_only: {udid} is not a Simulator (a physical device or an unknown id): refused"); return 1
    if not sims[udid].startswith("tapmatrix-"):
        print(f"sim_only: {udid} ({sims[udid]}) is a Simulator this harness didn't create: refused"); return 1
    if "--name" in sys.argv and sims[udid] != sys.argv[sys.argv.index("--name") + 1]:
        print(f"sim_only: {udid} ({sims[udid]}) is not this run's Simulator: refused"); return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
