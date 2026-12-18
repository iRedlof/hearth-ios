import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// Plug counts in brain mode (owner bug, TestFlight 67): a refresh the owner asks for (Check now,
/// opening the app, pull to refresh) sends the brain's read-only `checkPlugs` when the counts are
/// missing or older than 2 minutes; the widget's own timeline never does.
@Suite struct CpBrainPlugCheckTests {
    private typealias F = CpBrainFixture
    private static let t0 = CpBrainFixture.t0

    // MARK: - When it is sent

    @Test(arguments: [CpBrainPlugCheck.Trigger.checkNow, .foreground, .pullToRefresh])
    func aRefreshSendsCheckPlugsOnce(trigger: CpBrainPlugCheck.Trigger) async {
        let calls = Calls()
        let asked = await run(trigger, plugsCheckedAt: nil, lastAsked: nil, calls: calls)
        #expect(asked)
        #expect(calls.events == ["asked", "checkPlugs", "reread", "reload"], "sent, then re-read, then the widget")
    }

    @Test func aSecondRefreshWithin2MinutesDoesNot() async {
        let calls = Calls()
        #expect(await run(.pullToRefresh, plugsCheckedAt: nil, lastAsked: nil, calls: calls))
        let lastAsked = calls.askedAt
        let again = Calls()
        #expect(!(await run(.pullToRefresh, plugsCheckedAt: nil, lastAsked: lastAsked,
                            now: Self.t0.addingTimeInterval(90), calls: again)))
        #expect(again.events.isEmpty)
        #expect(await run(.pullToRefresh, plugsCheckedAt: nil, lastAsked: lastAsked,
                          now: Self.t0.addingTimeInterval(121), calls: Calls()), "after 2 minutes, again")
    }

    @Test func freshCountsAreNotAskedFor() async {
        let calls = Calls()
        #expect(!(await run(.foreground, plugsCheckedAt: Self.t0.addingTimeInterval(-60), lastAsked: nil, calls: calls)))
        #expect(calls.events.isEmpty)
        #expect(await run(.foreground, plugsCheckedAt: Self.t0.addingTimeInterval(-121), lastAsked: nil, calls: Calls()),
                "older than 2 minutes")
    }

    @Test func theTimelineNeverSendsIt() async {
        let calls = Calls()
        #expect(!(await run(.timeline, plugsCheckedAt: nil, lastAsked: nil, calls: calls)))
        #expect(calls.events.isEmpty, "no send, no read, no reload from the widget's own refresh")
    }

    @Test func outsideBrainModeNothingChanges() async {
        for trigger in [CpBrainPlugCheck.Trigger.checkNow, .foreground, .pullToRefresh, .timeline] {
            let calls = Calls()
            #expect(!(await run(trigger, brainMode: false, plugsCheckedAt: nil, lastAsked: nil, calls: calls)))
            #expect(calls.events.isEmpty)
        }
    }

    /// The brain takes `checkPlugs` while watch-only is on: the phone never holds it back.
    @Test func watchOnlyStillSendsIt() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cp-plugs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = F.viewStore(folder)
        let body = try Self.snapshot(F.state(.notQueued), watchOnly: true, plugsCheckedAt: nil)
        _ = await CpBrainRead.read(scope: F.scope, store: store, since: nil, clock: { Self.t0 }, snapshotJson: { body })
        let record = try #require(store.current(scope: F.scope, since: nil))
        #expect(record.plugsCheckedAt == nil)
        let calls = Calls()
        #expect(await run(.checkNow, plugsCheckedAt: record.plugsCheckedAt, lastAsked: nil, calls: calls))
        #expect(calls.events.contains("checkPlugs"))
    }

    @Test func aFailedCheckStillReReadsAndIsNotAskedAgainAtOnce() async {
        let calls = Calls(result: .failed(CpBrainCommandText.timeout))
        #expect(await run(.checkNow, plugsCheckedAt: nil, lastAsked: nil, calls: calls))
        #expect(calls.events == ["asked", "checkPlugs", "reread", "reload"])
    }

    // MARK: - One ask at a time (Simulator QA M2)

    /// A cold launch asked twice at the same moment (app appear and the scene turning active):
    /// both read `cp.brain.plugsAskedAt` before either stamped it, so two `checkPlugs` went out
    /// with two requestIds. Both asks here read before either records; the gate lets one through.
    @Test func twoConcurrentAsksSendOnce() async {
        let gate = CpBrainPlugAskGate()
        let shared = SharedAsk(readers: 2)
        async let first = ask(through: gate, shared: shared)
        async let second = ask(through: gate, shared: shared)
        let results = await [first, second]
        #expect(shared.sends == 1, "one checkPlugs, one requestId")
        #expect(results == [true, true], "the joining ask shares the first one's answer")
    }

    @Test func theGateOpensAgainOnceTheAskIsDone() async {
        let gate = CpBrainPlugAskGate()
        let shared = SharedAsk(readers: 1)
        #expect(await ask(through: gate, shared: shared))
        #expect(!(await ask(through: gate, shared: shared)), "within 2 minutes: not due, nothing sent")
        #expect(await ask(through: gate, shared: shared, now: Self.t0.addingTimeInterval(121)), "after 2 minutes, again")
        #expect(shared.sends == 2)
    }

    // MARK: - What is sent

    @Test func checkPlugsIsTheBrainsReadOnlyWordWithNoTarget() async throws {
        #expect(CpBrainPlugCheck.request.word == "checkPlugs")
        #expect(!CpBrainPlugCheck.request.takesTarget)
        #expect(CpBrainPlugCheck.request.minutes == nil)
        let sent = SentWords()
        let calls = CpBrainCommandCalls(send: { word, _, minutes, target in
            sent.add("\(word) \(minutes.map(String.init) ?? "-") \(target == nil ? "no target" : "target")")
            return .accepted(requestId: "x")
        }, snapshotJson: { Data() })
        _ = await CpBrainPlugCheck.send(calls: calls, window: 0.2)
        #expect(sent.all == ["checkPlugs - no target"])
    }

    @Test(.timeLimit(.minutes(1)))
    func theWaitIsAtMostFiveSeconds() async {
        #expect(CpBrainPlugCheck.ackWindow == 5)
        let cut = Marks()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in
            do { try await Task.sleep(for: .seconds(3600)) } catch { await cut.add("cancelled"); throw error }
            return .accepted(requestId: "x")
        }, snapshotJson: { Data() })
        #expect(await CpBrainPlugCheck.send(calls: calls, window: 0.3) == .failed(CpBrainCommandText.timeout))
        #expect(await cut.all == ["cancelled"], "its window ended the POST, not its answer (ordering, no wall clock)")
    }

    // MARK: - The counts' time from the snapshot

    @Test func theSnapshotsPlugTimeIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cp-plugs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = F.viewStore(folder)
        let checked = Self.t0.addingTimeInterval(-300)
        let body = try Self.snapshot(F.state(.notQueued), watchOnly: false, plugsCheckedAt: checked)
        _ = await CpBrainRead.read(scope: F.scope, store: store, since: nil, clock: { Self.t0 }, snapshotJson: { body })
        #expect(store.current(scope: F.scope, since: nil)?.plugsCheckedAt == checked)
        #expect(CpBrainViewDecoder.plugsCheckedAt(try F.body(F.offered)) == nil, "no location in the body")
    }

    // MARK: - Helpers

    private func run(_ trigger: CpBrainPlugCheck.Trigger, brainMode: Bool = true, plugsCheckedAt: Date?,
                     lastAsked: Date?, now: Date = CpBrainPlugCheckTests.t0, calls: Calls) async -> Bool {
        await CpBrainPlugCheck.run(trigger: trigger, brainMode: brainMode, plugsCheckedAt: plugsCheckedAt,
                                   lastAsked: lastAsked, now: now,
                                   recordAsked: { calls.asked($0) },
                                   send: { calls.add("checkPlugs"); return calls.result },
                                   reread: { calls.add("reread") }, reload: { calls.add("reload") })
    }

    /// The app's ask through `gate`: read the stamp, wait until `shared.readers` asks have read it
    /// (or 300 ms: a gated ask never meets its partner), then run, as two racing threads would.
    private func ask(through gate: CpBrainPlugAskGate, shared: SharedAsk,
                     now: Date = CpBrainPlugCheckTests.t0) async -> Bool {
        await gate.run {
            let lastAsked = shared.lastAsked
            await shared.readAndWait()
            return await CpBrainPlugCheck.run(trigger: .foreground, brainMode: true, plugsCheckedAt: nil,
                                              lastAsked: lastAsked, now: now,
                                              recordAsked: { shared.lastAsked = $0 },
                                              send: { shared.sent(); return .done },
                                              reread: {}, reload: {})
        }
    }

    /// A snapshot body with the phone view for `state`, `watchOnly` and the location's plug time.
    static func snapshot(_ state: CpState, watchOnly: Bool, plugsCheckedAt: Date?) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: try F.body(state)) as? [String: Any] else {
            throw CocoaError(.coderReadCorrupt)
        }
        object["watchOnly"] = watchOnly
        let plugs: Any = plugsCheckedAt.map {
            ["free": 3, "inUse": 10, "offline": 1, "total": 14, "floors": [], "checkedAt": F.brainDate($0)] as [String: Any]
        } ?? NSNull()
        object["location"] = ["name": "MG1", "address": "1 Main St", "chargers": 4, "plugs": plugs] as [String: Any]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    private var stamp: Date?
    let result: CpBrainCommandResult
    init(result: CpBrainCommandResult = .done) { self.result = result }
    func add(_ event: String) { lock.withLock { list.append(event) } }
    func asked(_ date: Date) { lock.withLock { stamp = date; list.append("asked") } }
    var events: [String] { lock.withLock { list } }
    var askedAt: Date? { lock.withLock { stamp } }
}

private final class SentWords: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ word: String) { lock.withLock { list.append(word) } }
    var all: [String] { lock.withLock { list } }
}

/// The App Group stamp both asks read, the sends, and a meeting point for asks that have read it.
private final class SharedAsk: @unchecked Sendable {
    private let lock = NSLock()
    private let readers: Int
    private var stamp: Date?
    private var count = 0
    private var arrived = 0
    init(readers: Int) { self.readers = readers }
    var lastAsked: Date? {
        get { lock.withLock { stamp } }
        set { lock.withLock { stamp = newValue } }
    }
    var sends: Int { lock.withLock { count } }
    func sent() { lock.withLock { count += 1 } }
    func readAndWait() async {
        lock.withLock { arrived += 1 }
        let deadline = Date().addingTimeInterval(0.3)
        while lock.withLock({ arrived < readers }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
