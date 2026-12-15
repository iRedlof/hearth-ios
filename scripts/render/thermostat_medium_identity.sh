#!/bin/bash
# Proves the medium Thermostat widget draws pixel-identically to a reference commit (the medium
# from before the compact Thermostat, 6da7d7e).
#
#   scripts/render/thermostat_medium_identity.sh <simulator-udid> <reference-ref> <work-dir>
#   scripts/render/thermostat_medium_identity.sh --compare <reference-dir> <head-dir>
#
# For the reference commit (a temporary detached worktree, removed after) and for this checkout,
# it adds the DEBUG exporter Hearth/ThermostatMediumRenderExport.swift (the reference gets this
# checkout's copy and one launch line in HearthApp.swift; it uses only API older than the compact
# Thermostat), builds the Debug app, installs it on the simulator, launches it with
# `-thermostatMediumRender export` and copies Documents/thermostat-medium-render out. Then it
# compares every PNG pair with ImageMagick `compare -metric AE` (differing pixels) and fails unless
# every count is 0. Fixtures only: nothing signs in to or reads Home Assistant.
#
# Run it holding the simulator's lock; every xcodebuild runs under the shared xcodebuild lock.
# Environment: HEARTH_XCODEBUILD_LOCK (default /tmp/hearth-locks/xcodebuild.lock).
set -u -o pipefail

readonly APP_BUNDLE="com.rohit.hearth"
readonly EXPORT_DIR="thermostat-medium-render"
readonly EXPORTER="Hearth/ThermostatMediumRenderExport.swift"
readonly LAUNCH_ANCHOR="else if let budget = ParityBudgetScreen.launch()"
readonly LAUNCH_LINE="else if ThermostatMediumRenderLaunch.requested() { ThermostatMediumRenderScreen() }"
readonly LOCK="${HEARTH_XCODEBUILD_LOCK:-/tmp/hearth-locks/xcodebuild.lock}"
readonly EXPORT_TIMEOUT_SECONDS=120

fail() { echo "thermostat_medium_identity.sh: $*" >&2; exit 1; }
usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }

compare_dirs() {
    local reference="$1" head="$2" total=0 differing=0 file name count
    [ -d "$reference" ] && [ -d "$head" ] || fail "missing render folder"
    printf '%-40s %s\n' "picture" "AE (differing pixels)"
    for file in "$reference"/*.png; do
        name="$(basename "$file")"
        [ -f "$head/$name" ] || { printf '%-40s %s\n' "$name" "MISSING at head"; differing=$((differing + 1)); continue; }
        # `compare` prints the metric on stderr and exits 1 when the images differ.
        count="$(compare -metric AE "$file" "$head/$name" null: 2>&1)"
        count="${count%% *}"
        printf '%-40s %s\n' "$name" "$count"
        total=$((total + 1))
        [ "$count" = "0" ] || differing=$((differing + 1))
    done
    for file in "$head"/*.png; do
        [ -f "$reference/$(basename "$file")" ] || { echo "$(basename "$file") only at head"; differing=$((differing + 1)); }
    done
    echo "pairs=$total differing=$differing"
    [ "$total" -gt 0 ] && [ "$differing" -eq 0 ]
}

# Builds <checkout> into <derived>, installs and runs the exporter, and copies its PNGs to <out>.
render_checkout() {
    local checkout="$1" derived="$2" out="$3" app container status waited=0
    (cd "$checkout" && xcodegen generate --quiet) || fail "xcodegen failed in $checkout"
    lockf -k "$LOCK" xcodebuild -project "$checkout/Hearth.xcodeproj" -scheme Hearth -configuration Debug \
        -destination "id=$UDID" -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO build -quiet \
        || fail "build failed in $checkout"
    app="$derived/Build/Products/Debug-iphonesimulator/Hearth.app"
    xcrun simctl install "$UDID" "$app" || fail "install failed"
    xcrun simctl launch --terminate-running-process "$UDID" "$APP_BUNDLE" -thermostatMediumRender export >/dev/null \
        || fail "launch failed"
    container="$(xcrun simctl get_app_container "$UDID" "$APP_BUNDLE" data)" || fail "no data container"
    while :; do
        status="$(cat "$container/Documents/$EXPORT_DIR/status.txt" 2>/dev/null || true)"
        [ -n "$status" ] && break
        [ "$waited" -ge "$EXPORT_TIMEOUT_SECONDS" ] && fail "the exporter wrote no status in $checkout"
        sleep 2; waited=$((waited + 2))
    done
    xcrun simctl terminate "$UDID" "$APP_BUNDLE" >/dev/null 2>&1 || true
    case "$status" in thermostat-medium-render-done*) ;; *) fail "exporter: $status" ;; esac
    rm -rf "$out" && mkdir -p "$out" && cp "$container/Documents/$EXPORT_DIR/"*.png "$out/" || fail "copy failed"
    echo "$checkout: $status"
}

if [ "${1:-}" = "--compare" ]; then
    [ $# -eq 3 ] || usage
    compare_dirs "$2" "$3"
    exit $?
fi
[ $# -eq 3 ] || usage
readonly UDID="$1" REFERENCE="$2"
mkdir -p "$3" || fail "cannot create $3"
WORK="$(cd "$3" && pwd)" || fail "cannot resolve $3"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)" || fail "cannot resolve the repository root"
readonly WORK ROOT
readonly REFERENCE_TREE="$WORK/reference-worktree"

cleanup() { git -C "$ROOT" worktree remove --force "$REFERENCE_TREE" >/dev/null 2>&1 || true; }
trap cleanup EXIT

git -C "$ROOT" worktree add --detach "$REFERENCE_TREE" "$REFERENCE" >/dev/null || fail "cannot check out $REFERENCE"
cp "$ROOT/$EXPORTER" "$REFERENCE_TREE/$EXPORTER" || fail "cannot add the exporter"
grep -q "ThermostatMediumRenderLaunch" "$REFERENCE_TREE/Hearth/HearthApp.swift" || \
    sed -i '' "s|^\\( *\\)$LAUNCH_ANCHOR|\\1$LAUNCH_LINE\\
\\1$LAUNCH_ANCHOR|" "$REFERENCE_TREE/Hearth/HearthApp.swift"
grep -q "ThermostatMediumRenderLaunch" "$REFERENCE_TREE/Hearth/HearthApp.swift" || fail "cannot add the launch line"

render_checkout "$REFERENCE_TREE" "$WORK/derived-reference" "$WORK/reference"
render_checkout "$ROOT" "$WORK/derived-head" "$WORK/head"
compare_dirs "$WORK/reference" "$WORK/head"
