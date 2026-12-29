import Foundation
import Testing
@testable import HearthKit

/// iOS gives a tap on its own timers and on its waiting look to a key close by (QA-370). So a card whose keys arm, disarm, lock,
/// unlock, open or close draws nothing that moves outside a key. Read from the source: only taps on the Simulator show where iOS
/// sends a tap.
@Suite("Nothing moves beside a key that arms, locks or opens (QA-370)")
struct NothingMovesBesideAlarmKeysTests {
    /// How many lines of each widget file draw a system timer or the waiting look. A new one anywhere fails here until it stands
    /// inside a key, or is listed with no such key on its card and its own taps on the Simulator.
    private static let listed = [
        "Shared/WidgetProgressViews.swift": 1,          // the ring, checked below
        "Shared/BeaconFreshness.swift": 1,              // inside a key: the reload ring
        "Shared/WaitingLook.swift": 1,                  // the look itself
        "Shared/Panels/BeaconPanelKey.swift": 2,        // inside a key: its ring
        "Shared/Panels/LightsTile.swift": 1,            // a waiting light
        // ChargePoint's
        "Shared/CpBeaconView.swift": 1, "Shared/CpCard/CpCardView.swift": 2, "Shared/CpConfirmStepView.swift": 3,
        "Shared/CpLiveIslandViews.swift": 3, "Shared/CpLiveLockScreenView.swift": 1,
    ]

    @Test("Only the listed files draw something that moves, and none of them has such a key")
    func listedOnly() throws {
        let moving = /ProgressView\(|style: ?\.(timer|relative|offset)|Text\(timerInterval:|TimelineView|invalidatableContent|\.waitingLook/
        let commandKey = /\b(Alarm|Arm|Disarm|Lock|Unlock|Door|Garage)\w*Intent\(/
        var found: [String: Int] = [:], withKeys: Set<String> = []
        for folder in ["Shared", "HearthWidgets"] {
            let files = try #require(FileManager.default.enumerator(atPath: Self.root.appendingPathComponent(folder).path))
            for case let file as String in files where file.hasSuffix(".swift") {
                let path = "\(folder)/\(file)", lines = try Self.code(path)
                let count = lines.filter { $0.contains(moving) }.count
                if count > 0 { found[path] = count }
                if lines.contains(where: { $0.contains(commandKey) }) { withKeys.insert(path) }
            }
        }
        #expect(found == Self.listed)
        #expect(withKeys.isSuperset(of: ["Shared/AlarmBeaconView.swift", "Shared/AlarmGarageRowView.swift"]))
        #expect(withKeys.isDisjoint(with: Self.listed.keys))
    }

    @Test("Of a running step only the ring moves: no bar along the garage's row, no running seconds")
    func onlyTheRing() throws {
        let views = try Self.code("Shared/WidgetProgressViews.swift")
        let drawn = try #require(views.firstIndex { $0.contains("ProgressView(") })
        let owner = try #require(views[..<drawn].last { $0.hasPrefix("struct ") })
        #expect(owner.contains("WidgetProgressRing"))
        let overlays = try Self.code("Shared/AlarmCompactDoorRow.swift").filter { $0.contains(".overlay") }
        #expect(overlays.isEmpty)
    }

    @Test("Only a real key asks for the ring: Stop, and a door's while its step runs")
    func ringOnlyInKeys() throws {
        let alarm = ["AlarmBeaconView", "AlarmCompactDoorRow", "AlarmGarageRowView", "AlarmHouseRail"]
        let drawing = try alarm.filter { name in try Self.code("Shared/\(name).swift").contains { $0.contains("WidgetProgressRing(") } }
        #expect(drawing == ["AlarmBeaconView", "AlarmCompactDoorRow"])
        let garage = try Self.code("Shared/AlarmGarageRowView.swift")
        let asks = garage.indices.filter { garage[$0].contains("progress") && garage[$0].contains("ring") }
        #expect(asks.count == 2)
        let ask = try #require(asks.last)
        #expect(garage[ask].contains("label(keyWord(action), ring: action == .stop ? garage.progress?.ring : nil)"))
        // Inside the button's own label: no other branch begins between the two.
        let key = try #require(garage[..<ask].lastIndex { $0.contains("Button(intent: DoorActionIntent(") })
        #expect(!garage[key..<ask].contains { $0.contains("} else") })
    }

    @Test("A garage that can't be stopped has its running word and ring in a key that does nothing")
    func garageStepKey() throws {
        let row = try Self.code("Shared/AlarmGarageRowView.swift").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let begin = try #require(row.firstIndex(of: "} else if let progress = garage.progress, garage.action == nil {"))
        #expect(row[(begin + 1)...].prefix(5) == ["Button(intent: WidgetBlankTapIntent()) {",
                                                  "label(progress.action.keyWord, ring: progress.ring)",
                                                  "}.buttonStyle(.plain)", ".accessibilityRemoveTraits(.isButton)",
                                                  "} else if let action = garage.action {"])
        #expect(row.filter { $0.contains("WidgetBlankTapIntent") }.count == 1)
    }

    @Test("\"Locking…\" and \"Unlocking…\" with their ring lie in a key that does nothing, only while the step runs")
    func doorStepKey() throws {
        let card = try Self.code("Shared/AlarmBeaconView.swift").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let control = try #require(card.firstIndex { $0.contains("func doorControl(") })
        let begin = try #require(card[control...].firstIndex(of: "if let progress = snap.lockProgress {"))
        #expect(begin == control + 1)
        #expect(card[(begin + 1)...].prefix(5) == ["Button(intent: WidgetBlankTapIntent()) {",
                                                   "doorLabel(progress.action.keyWord, size: size, ring: progress.ring)",
                                                   "}.buttonStyle(.plain)", ".accessibilityRemoveTraits(.isButton)",
                                                   "} else if let held = snap.lockHeld, held.key != .rowAction {"])
        // No other label of the card asks for it, and no other key of it does nothing.
        #expect(card.filter { $0.contains("progress.ring") }.count == 1)
        #expect(card.filter { $0.contains("WidgetBlankTapIntent") }.count == 1)
    }

    @Test("The step's ring is there from the tap to the end, and not after it", arguments: ["lock", "unlock"])
    func doorStepRing(action: String) throws {
        let home = ArmHoldHome(), lock = ArmHoldHome.lock
        home.set(lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: 0)
        #expect(home.card.lockProgress == nil)
        let id = try #require(try home.tap(action, at: 1, on: lock))
        try home.draw(at: 1)
        let deadline = ArmHoldHome.at(31)
        #expect(home.card.lockProgress?.ring == ArmHoldHome.at(1)...deadline)
        #expect(home.cards.allSatisfy { ($0.card.lockProgress != nil) == ($0.at < deadline) })
        home.set(lock, action == "lock" ? "locked" : "unlocked")
        #expect(try home.store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: nil, heldSince: nil,
                                              now: ArmHoldHome.at(2)) != nil)
        try home.draw(at: 2)
        #expect(home.cards.allSatisfy { $0.card.lockProgress == nil })
        #expect(home.card.doorAction == (action == "lock" ? .unlock : .lock))
    }

    // MARK: Reading the source

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// A file's lines without their comments.
    private static func code(_ path: String) throws -> [String] {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            .components(separatedBy: "\n").map { $0.components(separatedBy: "//")[0] }
    }
}
