import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-74 and QA-87 (0.3.41):
/// - a joinAuto's run starts with Auto on, so its one `run` line says so (12-18: "Run started from
///   iPhone · Auto off", then "Auto on", in the same second);
/// - a station-details window (the Excluded chargers page) journals which kind of client opened it,
///   once per window, and its end, so a 30 s burst of station-info reads is never unexplained.
@Suite struct BrainJournalQA74QA87Tests {
    static let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
    static var view: JournalView { JournalView(timeZone: losAngeles, secrets: []) }

    static func lines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.flush()
        return await BrainJournalTests.lines(h)
    }

    // MARK: - QA-74

    @Test func aWidgetJoinAutosRunStartSaysAutoOn() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let row = try await h.phoneCommand(.joinAuto, via: .widget)
        #expect(row.outcome == "finished", "\(row.note)")
        let lines = await Self.lines(h)
        let runs = lines.filter { $0.kind == .run }
        #expect(runs.count == 1, "\(runs)")
        let started = try #require(runs.first)
        #expect(started.outcome == "started" && started.source == "iphone" && started.autoOn == true)
        #expect(started.device == String(PushFixtures.deviceA.suffix(4)))
        #expect(Self.view.text(started) == "Run started from iPhone · Auto on")
        #expect(!lines.contains { $0.kind == .auto }, "the start says it: no second line for the same Auto")
        #expect(h.logs.lines.filter { $0.contains("Run started from iphone; Auto on") }.count == 1)
    }

    @Test func aJoinAutoWhoseAutoIsRefusedStartsItsRunWithAutoOff() async throws {
        // Every run.json write after the join's first one fails: Auto on cannot be kept.
        let writes = RunFileWrites()
        let system = KeptFileOps.system
        let ops = KeptFileOps(write: { data, url, sync in
            if url.lastPathComponent == "run.json", writes.next() > 1 {
                throw BrainFileError.cannotWrite(path: url.path, errno: ENOSPC)
            }
            return try system.write(data, url, sync)
        }, remove: system.remove, moveAside: system.moveAside)
        let h = try await RuntimeHarness.auto(run: false, keptFiles: ops)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let row = try await h.command(.joinAuto)
        #expect(row.outcome == "failed")
        let runs = await Self.lines(h).filter { $0.kind == .run }
        #expect(runs.count == 1 && runs.first?.outcome == "started" && runs.first?.autoOn == false, "\(runs)")
    }

    @Test func aPlainJoinStillStartsWithAutoOffThenAutoOnIsItsOwnLine() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.phone])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join).outcome == "finished")
        #expect(try await h.phoneCommand(.autoOn).outcome == "finished")
        let lines = await Self.lines(h)
        let started = try #require(lines.first { $0.kind == .run })
        #expect(started.autoOn == false)
        let auto = try #require(lines.first { $0.kind == .auto })
        #expect(auto.autoOn == true && auto.seq > started.seq)
    }

    // MARK: - QA-87

    static func wanted(_ lines: [JournalEntry]) -> [JournalEntry] {
        lines.filter { $0.kind == .stationInfo && $0.outcome == "wanted" }
    }

    @Test func aStationsReadJournalsOneLinePerWindowWithItsClient() async throws {
        let h = try await StationInfoTests.harness(avoid: false)
        defer { h.cleanup() }
        _ = await h.runtime.locationStations(wantedBy: .phone)
        await h.runFor(65)
        // The page read again within its window: the window is extended, never journaled again.
        _ = await h.runtime.locationStations(wantedBy: .phone)
        _ = await h.runtime.locationStations(wantedBy: .dashboard)
        await h.runFor(65)
        var lines = await Self.lines(h)
        let first = Self.wanted(lines)
        #expect(first.count == 1, "\(first)")
        #expect(first.first?.source == "phone")
        #expect(first.first.map(Self.view.text) == "Station details wanted · phone")
        #expect(first.first?.deadline != nil, "until when, as first opened")
        #expect(!lines.contains { $0.kind == .stationInfo && $0.outcome == "ended" })

        // 30 min after the last read the window ends: one end line, then a new window journals again.
        await h.runFor(StationInfoPolicy.pageWants + 600)
        lines = await Self.lines(h)
        let ended = lines.filter { $0.kind == .stationInfo && $0.outcome == "ended" }
        #expect(ended.count == 1, "\(ended)")
        #expect(ended.first.map(Self.view.text) == "Station details no longer wanted")
        _ = await h.runtime.locationStations(wantedBy: .dashboard)
        lines = await Self.lines(h)
        #expect(Self.wanted(lines).map(\.source) == ["phone", "dashboard"])
        #expect(h.logs.lines.filter { $0.contains("Station details wanted by the dashboard") }.count == 1)
    }

    /// Concurrent page reads (the phone and the dashboard at once) open ONE window.
    @Test func concurrentStationsReadsJournalOneWindow() async throws {
        let h = try await StationInfoTests.harness(avoid: false)
        defer { h.cleanup() }
        let runtime = h.runtime
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<8 {
                group.addTask { _ = await runtime.locationStations(wantedBy: n % 2 == 0 ? .phone : .dashboard) }
            }
        }
        let lines = await Self.lines(h)
        #expect(Self.wanted(lines).count == 1, "\(Self.wanted(lines))")
        #expect(h.logs.lines.filter { $0.contains("Station details wanted by") }.count == 1)
    }

    @Test func aStationsReadWithNoLocationJournalsNothing() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await AvoidSharedTests.set(h) { $0.location = nil }
        #expect(await h.runtime.locationStations(wantedBy: .phone) == nil)
        #expect(Self.wanted(await Self.lines(h)).isEmpty)
    }

    @Test func eachRouteNamesItsClientByAFixedWord() {
        #expect(StationInfoClient(scope: .phone) == .phone)
        #expect(StationInfoClient(scope: .account) == .dashboard)
        #expect(StationInfoClient(scope: .legacy) == .legacy)
        #expect(StationInfoClient.allCases.map(\.rawValue) == ["phone", "dashboard", "legacy"])
    }
}
