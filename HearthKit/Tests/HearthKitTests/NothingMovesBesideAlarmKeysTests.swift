import Foundation
import Testing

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

    /// "Locking…", "Unlocking…" and the word of a garage that can't stop are labels, no controls: they say it in words only.
    @Test("Only Stop, a real key, asks for the ring")
    func ringOnlyInStop() throws {
        let alarm = ["AlarmBeaconView", "AlarmCompactDoorRow", "AlarmGarageRowView", "AlarmHouseRail"]
        let drawing = try alarm.filter { name in try Self.code("Shared/\(name).swift").contains { $0.contains("WidgetProgressRing(") } }
        #expect(drawing == ["AlarmCompactDoorRow"])
        #expect(try Self.code("Shared/AlarmBeaconView.swift").filter { $0.contains("ring:") } == [])
        let garage = try Self.code("Shared/AlarmGarageRowView.swift")
        let asks = garage.indices.filter { garage[$0].contains("progress") && garage[$0].contains("ring") }
        #expect(asks.count == 1)
        let ask = try #require(asks.first)
        #expect(garage[ask].contains("label(keyWord(action), ring: action == .stop ? garage.progress?.ring : nil)"))
        // Inside the button's own label: no other branch begins between the two.
        let key = try #require(garage[..<ask].lastIndex { $0.contains("Button(intent: DoorActionIntent(") })
        #expect(!garage[key..<ask].contains { $0.contains("} else") })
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
