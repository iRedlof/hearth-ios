import Foundation
import Testing
@testable import HearthKit

/// Lock's key says "Locking…" at the tap, as iOS draws a Toggle's other look by itself. Read from the source: only the Simulator shows it.
@Suite("Lock's key answers the tap at once")
struct LockToggleTests {
    private static func key() throws -> [String] {
        try CpWidgetRefreshArrowTests.lines(try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift"),
                                            from: "private func doorButton(_ action: LockAction, size: DoorKeySize) -> some View {\n", to: "\n    }\n")
    }

    @Test("Only the plain Lock is one: Unlock keeps its question, and Try again its word")
    func onlyLock() throws {
        let card = try CpWidgetRefreshArrowTests.source("Shared/AlarmBeaconView.swift"), key = try Self.key()
        #expect(card.components(separatedBy: "Toggle(isOn:").count == 2)
        let unlock = try #require(key.firstIndex(of: "} else if action == .unlock {")), again = try #require(key.firstIndex(of: "} else if title != action.label {"))
        let toggle = try #require(key.firstIndex { $0.hasPrefix("Toggle(isOn: false, intent: AlarmControlIntent(action.rawValue, snapshot: snap, entityID: snap.lockID)) {") })
        #expect(unlock < again && again < toggle)
        #expect(key[unlock..<again].contains { $0.hasPrefix("Button(intent: AlarmGatedIntent(") })
        #expect(key[again..<toggle].contains { $0.hasPrefix("Button(intent: AlarmControlIntent(") })
    }

    @Test("It rests as Lock, says Locking in the same size, and is a button with its name for VoiceOver")
    func looks() throws {
        let key = try Self.key()
        #expect(key.contains(".toggleStyle(DoorKeyToggleStyle(running: doorLabel(title, size: size, tint: .clear).overlay { runningWord(.lock, size: size) }))"))
        #expect(key.suffix(4) == [".accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: snap.doorName))",
                                  ".accessibilityRemoveTraits(.isToggle)", ".accessibilityAddTraits(.isButton)", "}"])
        #expect(WidgetProgressAction.lock.keyWord == "Locking…")
    }
}
