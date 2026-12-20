#!/bin/bash
# QA-73 render harness: installs the render host on the sim, runs it, copies the PNGs out. Run under sim-03.lock.
set -u -o pipefail
UDID="$1"; APP="$2"; OUT="$3"
BUNDLE="${4:-com.rohit.hearth.cardrender}"; DIR="${5:-card-stages}"
echo "card-stages render (held $(date +%H:%M:%S))" > /tmp/hearth-locks/sim-03.who
xcrun simctl bootstatus "$UDID" -b >/dev/null || exit 1
xcrun simctl install "$UDID" "$APP" || exit 1
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" >/dev/null || exit 1
container="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)" || exit 1
waited=0
while [ ! -s "$container/Documents/$DIR/status.txt" ]; do
    [ "$waited" -ge 180 ] && { echo "no status"; break; }
    sleep 2; waited=$((waited + 2))
done
cat "$container/Documents/$DIR/status.txt"; echo
rm -rf "$OUT" && mkdir -p "$OUT" && cp "$container/Documents/$DIR/"* "$OUT/"
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
xcrun simctl uninstall "$UDID" "$BUNDLE"
xcrun simctl shutdown "$UDID"
echo "free (card-stages released $(date +%H:%M:%S))" > /tmp/hearth-locks/sim-03.who
ls "$OUT" | wc -l
