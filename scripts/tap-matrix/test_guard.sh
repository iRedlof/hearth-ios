#!/bin/bash
# The coverage guard's own tests (I3 and its siblings), on a copy of the sources: the real tree
# passes, and each injected tappable element fails until it has an intent row. That includes a
# new button in the in-widget confirm step, a new key route in the card, a Live Activity URL and
# an `.invalidatableContent()`.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
fresh() { rm -rf "$t/r"; mkdir -p "$t/r"; cp -R "$repo/Shared" "$repo/HearthWidgets" "$repo/CpCardStages" "$t/r/";
          mkdir -p "$t/r/HearthCore/Sources/HearthCore"; cp "$repo/HearthCore/Sources/HearthCore/ChargePoint.swift" "$t/r/HearthCore/Sources/HearthCore/";
          for f in Hearth/Home/HomeFooter.swift HearthKit/Sources/HearthKit/Home/UpdateSource.swift HearthKit/Tests/HearthKitTests/UpdateSourceTests.swift HearthKit/Tests/HearthKitTests/CpCardModelTests.swift; do
            mkdir -p "$t/r/$(dirname "$f")"; cp "$repo/$f" "$t/r/$f"; done;
          mkdir -p "$t/r/docs" "$t/r/scripts"; cp -R "$repo/docs/tap-matrix" "$t/r/docs/"; cp -R "$repo/scripts/tap-matrix" "$t/r/scripts/"; }
guard() { python3 -I "$t/r/scripts/tap-matrix/coverage.py" --repo "$t/r" > "$t/out.txt" 2>&1; }
expect_fail() { if guard; then echo "FAIL $1 (the guard passed)"; exit 1; fi
  grep -q "$2" "$t/out.txt" && echo "ok   $1" || { echo "FAIL $1 (no '$2')"; tail -5 "$t/out.txt"; exit 1; }; }
inject() { python3 -I - "$t/r/$1" "$2" "$3" <<'PY'
import sys
path, anchor, add = sys.argv[1:]
s = open(path).read(); assert anchor in s, anchor
open(path, "w").write(s.replace(anchor, anchor + "\n" + add, 1))
PY
}
fresh; guard && echo "ok   the real tree is covered" || { echo "FAIL the real tree"; cat "$t/out.txt"; exit 1; }
fresh; inject Shared/CpConfirmStepView.swift "    @ViewBuilder private func key(_ button: CpPendingConfirmButton) -> some View {" \
  "        Button(intent: InjectedConfirmIntent()) { Text(\"New\") }"
expect_fail "I3: a new button in the in-widget confirm step fails" "UNMAPPED Shared/CpConfirmStepView.swift"
fresh; inject Shared/CpCard/CpCardView.swift "    @ViewBuilder private func routed(_ route: CpKeyRoute, origin: String) -> some View {" \
  "        Button(intent: InjectedStepAnswerIntent()) { label() }"
expect_fail "I3: a new step / key route on the card fails" "UNMAPPED Shared/CpCard/CpCardView.swift"
fresh; inject Shared/AlarmGarageRowView.swift "    @ViewBuilder private var control: some View {" \
  "        GrownKey(intent: InjectedDoorIntent()) { label(\"New\") }"
expect_fail "QA-177: a new GrownKey fails as a new Button does" "UNMAPPED Shared/AlarmGarageRowView.swift"
fresh; inject Shared/Panels/LightsPager.swift "struct LightsPagerKey: View {" \
  "    var injected: some View { UsableKey(intent: InjectedPageIntent(), enabled: true, dimmed: 1) { Text(\"x\") } }"
expect_fail "QA-223: a new UsableKey fails as a new Button does" "UNMAPPED Shared/Panels/LightsPager.swift"
fresh; inject HearthWidgets/CpLiveActivityWidget.swift "struct CpLiveActivityWidget: Widget {" \
  "    var injected: some View { Text(\"x\").widgetURL(injectedLink) }"
expect_fail "F-103: a new Live Activity widgetURL fails" "UNMAPPED HearthWidgets/CpLiveActivityWidget.swift"
fresh; inject Shared/BeaconFreshness.swift "import SwiftUI" "private let injectedFace = Text(\"x\").invalidatableContent()"
expect_fail "QA-89: a new .invalidatableContent() fails until mapped" "invalidatable-label"
expect_fail "a bare waiting look fails even when mapped (2026-12-23: a tap on it unlocked)" "WAITING LOOK Shared/BeaconFreshness.swift"
for bare in "invalidatableContent ()" "waitingLook { EmptyView() }" "waitingLook(true) { Color.clear }" "waitingLook {"; do
  fresh; inject Shared/BeaconFreshness.swift "import SwiftUI" "private let injectedFace = Text(\"x\").$bare"
  expect_fail "a waiting look with no known catcher over it fails (.$bare)" "WAITING LOOK Shared/BeaconFreshness.swift"
done
fresh; inject Shared/BeaconFreshness.swift "import SwiftUI" "private let injectedClock = Text(Date(), style: .timer)"
expect_fail "a new system timer fails until what catches a tap on it is known" "TIMER Shared/BeaconFreshness.swift"
fresh; inject Shared/BeaconFreshness.swift "import SwiftUI" "private let injectedFace = Text(\"x\").allowsHitTesting(false)"
expect_fail "allowsHitTesting on a widget's card fails" "HIT TESTING Shared/BeaconFreshness.swift"
fresh; inject Shared/WaitingLook.swift "import SwiftUI" "private let injectedFace = Text(\"x\").invalidatableContent()"
expect_fail "a second use where the look is made fails" "WAITING LOOK Shared/WaitingLook.swift"
fresh; python3 -I - "$t/r/CpCardStages/CpCardStageInputs.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
s = s.replace('CpCardStageInput(id: "28-overdue"', 'CpCardStageInput(id: "29-injected", title: "", caption: "", state: state(nil, now: now)),\n            CpCardStageInput(id: "28-overdue"', 1)
open(p, "w").write(s)
PY
expect_fail "a new card stage fails until it has rows" "STAGE 29-injected"
fresh; inject Shared/CpCard/CpCardView.swift "    private var refresh: some View {" "    private var injectedHit: some View { Text(\"x\").frame(minHeight: 44).contentShape(Rectangle()) }"
expect_fail "F-109b: a new enlarged touch area (contentShape / frame(min…)) fails until it has an EDGE row" "hit-shape"
# Approved substitutes and rulings that hold only while the code stays as it is (glimpse-82, 2026-12-20).
fresh; inject HearthCore/Sources/HearthCore/ChargePoint.swift "    case notQueued" "    case opensLater(Date)"
expect_fail "Q7: a new CpWaitlist case (an opens-later state) fails until CPB-SOON-JOIN is re-ruled" "SUBSTITUTE CPB-SOON-JOIN"
fresh; inject Shared/CpBeaconView.swift "    private var autoLabel: some View {" "    private var injected: some View { CpHomeCheck.card }"
expect_fail "CPB-CHECKING: widget code drawing the home-check card fails" "SUBSTITUTE CPB-CHECKING"
fresh; inject Shared/AlarmBeaconView.swift "import SwiftUI" "private let injectedTitle = Link(\"Readings ›\", destination: URL(string: \"hearth://x\")!)"
expect_fail "W-ALARM-TITLE: a title link on the Alarm widget fails" "SUBSTITUTE W-ALARM-TITLE"
fresh; python3 -I - "$t/r/HearthWidgets/HearthWidgetBundle.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
a = "content.widgetURL(thermostatReadingsURL(for: entry.payload?.destination ?? .inert))"
assert a in s; open(p, "w").write(s.replace(a, "content", 1))
PY
expect_fail "W-THERMO-LOCK*: the accessory losing its readings widgetURL fails" "SUBSTITUTE W-THERMO-LOCKCIRC"
fresh; python3 -I - "$t/r/Hearth/Home/HomeFooter.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
a = "if let url = updateSource.url {"
assert a in s; open(p, "w").write(s.replace(a, 'if let url = URL(string: "itms-beta://") {', 1))
PY
expect_fail "APP-HOME-UPDATE: an update control not gated by UpdateSource fails" "SUBSTITUTE APP-HOME-UPDATE"
fresh; python3 -I - "$t/r/Shared/CpBeaconView.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
a = "{ label() }.accessibilityLabel(cpOpenAppKeySpokenLabel)"
assert a in s; open(p, "w").write(s.replace(a, '{ label() }.accessibilityLabel("Open")', 1))
PY
expect_fail "F-110a: an Open-app Link not spoken as cpOpenAppKeySpokenLabel fails" "SUBSTITUTE F-110a"
fresh; python3 -I - "$t/r/Shared/CpBeaconView.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
a = "{ label() }.accessibilityLabel(cpOpenAppKeySpokenLabel)"
assert a in s
s = s.replace(a, '{ label() }\n            Text("x").accessibilityLabel(cpOpenAppKeySpokenLabel)', 1)
open(p, "w").write(s)
PY
expect_fail "F-110a: another view's spoken label next to an unlabelled Open-app Link fails (bound to its own Link)" "SUBSTITUTE F-110a"
fresh; inject Shared/CpBeaconView.swift "import SwiftUI" "private let injectedOpen = URL(string: \"chargepoint://site\")"
expect_fail "F-110a: chargepoint:// opened by anything but the Open-app Link fails" "SUBSTITUTE F-110a"
fresh; python3 -I - "$t/r/HearthKit/Tests/HearthKitTests/CpCardModelTests.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
a = "#expect(card.deadline == Self.now)"
assert a in s; open(p, "w").write(s.replace(a, "#expect(card.deadline != nil)", 1))
PY
expect_fail "CPW-X-LATEDONE: the QA-111 at-deadline test weakened fails" "SUBSTITUTE CPW-X-LATEDONE"
echo "coverage guard: all guard tests passed"
