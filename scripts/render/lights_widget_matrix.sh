#!/bin/bash
# Renders the paged Lights widget fixtures in every Card style (Lights redesign, Task 13).
#
#   scripts/render/lights_widget_matrix.sh <simulator-udid> <Hearth.app (Debug)> <output-dir>
#
# Each shot launches the DEBUG app on `-parityState lights-<state> -parityFlush` (ParityStateScreen,
# flush to the top-left), sized as an iPhone 17 Pro widget (338 x 158 medium, 338 x 354 large, in
# points), with `-parityPanelSize`, `-renderColorScheme` and `-parityCardStyle`, takes a simulator
# screenshot and crops the widget rect at @3x. The simulator is rebooted every 16 launches (its
# renderer goes black after about 20). Fixtures only: nothing reaches Home Assistant.
#
# Output: w_lights_<state>_<medium|large>_<light|dark>_<style>.png for parity41, parity41-p2 and
# parity41-alloff in all 10 backgrounds (120), parity41-pending in By state (4), and parity41 in By
# state with smaller/larger text (4). The widget card ignores the system appearance, so each light
# render matches its dark twin pixel for pixel (60 distinct images in the 120).
#
# Environment: STATES (default "parity41 parity41-p2 parity41-alloff"), STYLES (default all ten),
# EXTRAS=0 to skip the pending and text-size shots. Needs ImageMagick (`magick`).
set -u -o pipefail
[ $# -eq 3 ] || { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 64; }
readonly UDID="$1" APP="$2" OUT="$3"
readonly BUNDLE="com.rohit.hearth" SCALE=3 WIDTH=338 MEDIUM_HEIGHT=158 LARGE_HEIGHT=354 REBOOT_EVERY=16
readonly STATES="${STATES:-parity41 parity41-p2 parity41-alloff}"
readonly STYLES="${STYLES:-status black colour:ocean colour:night colour:plum colour:rose colour:forest colour:slate colour:graphite colour:snow}"
command -v magick >/dev/null || { echo "lights_widget_matrix.sh: needs ImageMagick (magick)" >&2; exit 1; }
[ -d "$APP" ] || { echo "lights_widget_matrix.sh: no app at $APP" >&2; exit 1; }
RAW="$(mktemp -d)" || exit 1
trap 'rm -rf "$RAW"' EXIT
mkdir -p "$OUT" || exit 1
launches=0

reboot() {
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1
    xcrun simctl boot "$UDID" >/dev/null 2>&1
    xcrun simctl bootstatus "$UDID" -b >/dev/null
    sleep 4
}

# shot <state> <medium|large> <light|dark> <-parityCardStyle value> <file label>
shot() {
    local state="$1" size="$2" scheme="$3" style="$4" label="$5" height=$MEDIUM_HEIGHT
    [ "$size" = large ] && height=$LARGE_HEIGHT
    [ $((launches % REBOOT_EVERY)) -eq 0 ] && reboot
    launches=$((launches + 1))
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
    xcrun simctl launch "$UDID" "$BUNDLE" -parityState "lights-$state" -parityFlush -parityWidth $WIDTH \
        -parityHeight $height -parityPanelSize "$size" -renderColorScheme "$scheme" -parityCardStyle "$style" >/dev/null
    sleep 3
    local raw="$RAW/shot.png"
    xcrun simctl io "$UDID" screenshot "$raw" >/dev/null 2>&1 || { echo "  screenshot failed: $state $size $scheme $label"; return; }
    magick "$raw" -crop $((WIDTH * SCALE))x$((height * SCALE))+0+0 +repage "$OUT/w_lights_${state}_${size}_${scheme}_${label}.png"
}

reboot
xcrun simctl install "$UDID" "$APP" || exit 1
for state in $STATES; do
    for size in medium large; do for scheme in light dark; do for style in $STYLES; do
        shot "$state" "$size" "$scheme" "$style" "${style#colour:}"
    done; done; done
done
if [ "${EXTRAS:-1}" != 0 ]; then
    for size in medium large; do for scheme in light dark; do shot parity41-pending "$size" "$scheme" status status; done; done
    for size in medium large; do for text in smaller larger; do shot parity41 "$size" dark "status,text=$text" "status-text-$text"; done; done
fi
xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
echo "rendered $launches widget fixtures into $OUT"
