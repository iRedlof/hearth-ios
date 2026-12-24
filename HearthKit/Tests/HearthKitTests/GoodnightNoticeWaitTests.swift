import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A Goodnight waits for iOS to take its notices once in all, not once for each (QA-407): its Arm left up to 11 s late, and
/// iOS ends a run after about 30 s.
@Suite("Goodnight waits for its notices once in all (QA-407)", .serialized)
struct GoodnightNoticeWaitTests {
    typealias House = GoodnightHouse
    private static let night = "/api/services/alarm_control_panel/alarm_arm_night"
    private static let limit = Duration.milliseconds(400)

    private final class Noted<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
    }

    /// iOS takes no notice until the run is over. The Goodnight's own notices share one limit and the garages' another here,
    /// as each is made alone; the app gives both the same one (`theAppGivesTheRunOneWait`).
    @Test(arguments: [["cover.test_left"], ["cover.test_left", "cover.test_right"]])
    func theArmLeavesInTimeHoweverManyNoticesIosIsSlowWith(garages: [String]) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let house = House(garages.map { House.cover($0, "open", name: $0) } + House.secure)
        let store = GoodnightRunStore(directory: folder), clock = house.clock(), ha = house.haConfig(doors: garages, garage: nil)
        let armedAfter = Noted<Duration?>(nil), over = Noted(false)
        let hangs: @Sendable () async -> Void = { for _ in 0..<4_000 where !over.value { try? await Task.sleep(for: .milliseconds(5)) } }
        var own = GoodnightAlert(show: { _, _ in await hangs() }, remove: {})
        var doors = GoodnightGarageAlert(show: { _, _ in await hangs() }, remove: {})
        (own.scheduleLimit, doors.limit) = (Self.limit, Self.limit)
        await House.quietMac()
        let began = ContinuousClock.now
        house.onItsWay = {
            guard $0 == Self.night else { return }
            armedAfter.value = began.duration(to: .now)
            over.value = true
        }
        _ = await own.covering(clock, home: "home", store: store, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha)) { [doors] ours, open in
            await house.run(ha: ha, clock: clock, ours: ours, open: open, watch: doors.watch(home: "home", store: store))
        }
        over.value = true
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == garages.count && house.isArmed)
        let after = try #require(armedAfter.value)
        #expect(after < Self.limit * 3, "two limits at most, not one for each notice: \(after)")
    }

    /// The notice from before the Arm goes to iOS while Goodnight reads the panel. Only the Arm itself waits for it.
    @Test func theNoticeBeforeTheArmGoesUpDuringTheReading() async {
        let house = House()
        let ha = house.haConfig(garage: nil)
        let (read, early, shown) = (Noted(false), Noted(false), Noted(0))
        _ = await house.run(ha: ha, open: { names in
            guard names == [GoodnightNotice.alarm] else { return }
            shown.value += 1
            for _ in 0..<400 where !house.paths.contains("/api/states/" + House.panel) { try? await Task.sleep(for: .milliseconds(5)) }
            read.value = house.paths.contains("/api/states/" + House.panel)
            try? await Task.sleep(for: .milliseconds(100))
            early.value = house.paths.contains(Self.night)
        })
        #expect(shown.value == 1)
        #expect(read.value, "the reading doesn't wait for the notice")
        #expect(!early.value, "the Arm does")
        #expect(house.isArmed)
    }

    /// With no Arm to send, the notice from before it still never comes after the run's end.
    @Test func withNoArmToSendTheNoticeIsStillDoneFirst() async {
        let house = House()
        let done = Noted(false)
        house.onItsWay = { if $0 == "/api/services/lock/lock" { house.set(House.panel, "armed_night") } }
        _ = await house.run(ha: house.haConfig(garage: nil), open: { names in
            guard names == [GoodnightNotice.alarm] else { return }
            try? await Task.sleep(for: .milliseconds(150))
            done.value = true
        })
        #expect(done.value)
        #expect(!house.paths.contains(Self.night))
    }

    @Test func theAppGivesTheRunOneWait() throws {
        func source(_ path: String) throws -> String {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../" + path), encoding: .utf8)
        }
        let intent = try source("Shared/RunGoodnightIntent.swift")
        #expect(intent.components(separatedBy: "NoticeWaits(").count == 2, "one for the whole run")
        #expect(intent.components(separatedBy: "waits: waits)").count == 3, "Goodnight's own notices and its garages'")
        #expect(intent.contains("await GoodnightShared.disarmSuperseded(waits)"), "and the earlier Disarm's")
    }

    /// The card's garage key: Goodnight's notice about it changes while the door is read, and only the command waits.
    @Test func theCardsGarageKeyReadsMeanwhile() throws {
        let door = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Shared/DoorActionIntent.swift"), encoding: .utf8)
        let run = try #require(door.components(separatedBy: "private static func run(store: HaStateStore").last)
        let starts = try #require(run.range(of: "let superseded = Task { await GoodnightShared.garageSuperseded(entityID, home: config.baseUrl) }"))
        let reads = try #require(run.range(of: "read: {")), waits = try #require(run.range(of: "await superseded.value"))
        let sends = try #require(run.range(of: "try await client.callService("))
        #expect(starts.lowerBound < reads.lowerBound && reads.lowerBound < waits.lowerBound && waits.lowerBound < sends.lowerBound)
    }
}
