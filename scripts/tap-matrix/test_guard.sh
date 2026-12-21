#!/bin/bash
# The coverage guard's own tests (I3 and its siblings), on a copy of the sources: the real tree
# passes, and each injected tappable element fails until it has an intent row. That includes a
# new button in the in-widget confirm step, a new key route in the card, a Live Activity URL and
# an `.invalidatableContent()`.
set -euo pipefail
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
fresh() { rm -rf "$t/r"; mkdir -p "$t/r"; cp -R "$repo/Shared" "$repo/HearthWidgets" "$repo/CpCardStages" "$t/r/";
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
fresh; inject HearthWidgets/CpLiveActivityWidget.swift "struct CpLiveActivityWidget: Widget {" \
  "    var injected: some View { Text(\"x\").widgetURL(injectedLink) }"
expect_fail "F-103: a new Live Activity widgetURL fails" "UNMAPPED HearthWidgets/CpLiveActivityWidget.swift"
fresh; inject Shared/BeaconFreshness.swift "import SwiftUI" "private let injectedFace = Text(\"x\").invalidatableContent()"
expect_fail "QA-89: a new .invalidatableContent() fails until mapped" "invalidatable-label"
fresh; python3 -I - "$t/r/CpCardStages/CpCardStageInputs.swift" <<'PY'
import sys; p = sys.argv[1]; s = open(p).read()
s = s.replace('CpCardStageInput(id: "28-overdue"', 'CpCardStageInput(id: "29-injected", title: "", caption: "", state: state(nil, now: now)),\n            CpCardStageInput(id: "28-overdue"', 1)
open(p, "w").write(s)
PY
expect_fail "a new card stage fails until it has rows" "STAGE 29-injected"
fresh; inject Shared/CpCard/CpCardView.swift "    private var refresh: some View {" "    private var injectedHit: some View { Text(\"x\").frame(minHeight: 44).contentShape(Rectangle()) }"
expect_fail "F-109b: a new enlarged touch area (contentShape / frame(min…)) fails until it has an EDGE row" "hit-shape"
echo "coverage guard: all guard tests passed"
