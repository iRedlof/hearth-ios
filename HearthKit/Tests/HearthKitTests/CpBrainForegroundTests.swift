import Foundation
import Testing
@testable import HearthKit

/// Simulator QA F13: a warm foreground inside the 2-minute plug window sent no checkPlugs, so
/// nothing bumped Home and nothing synced the Live Activity: opening Hearth from an offer alert
/// could show a stale "In line #3" card with no Accept. Every foreground in brain mode now reads
/// the brain once and redraws (Home, the widget, the activity); only checkPlugs keeps its gate.
@Suite struct CpBrainForegroundTests {
    @Test func notDueStillReadsTheBrainOnceAndRedraws() async {
        let log = Events()
        #expect(await run(log, brainMode: true, plugsDue: false))
        #expect(log.all == ["ask", "read", "redraw"], "one brain read, then Home bumped and the activity synced")
    }

    @Test func dueAsksWhoseRereadIsTheOneRead() async {
        let log = Events()
        #expect(await run(log, brainMode: true, plugsDue: true))
        #expect(log.all == ["ask", "reread", "redraw"], "the ask's own re-read is this foreground's read")
    }

    @Test func outsideBrainModeNothingChanges() async {
        let log = Events()
        #expect(!(await run(log, brainMode: false, plugsDue: true)))
        #expect(log.all.isEmpty)
    }

    /// The coalescing stays: two foregrounds at once do one read.
    @Test func twoForegroundsAtOnceReadOnce() async {
        let log = Events()
        let gate = CpBrainPlugAskGate()
        let (release, go) = AsyncStream<Void>.makeStream()
        let once = OnceStream(release)
        let first = Task { await gate.run { await run(log, brainMode: true, plugsDue: false, hold: once) } }
        let deadline = Date().addingTimeInterval(2)
        while !log.all.contains("read"), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        let second = Task { await gate.run { await run(log, brainMode: true, plugsDue: false) } }
        try? await Task.sleep(for: .milliseconds(50))
        go.yield(); go.finish()
        _ = await (first.value, second.value)
        #expect(log.all.filter { $0 == "read" }.count == 1)
    }

    /// An alert tapped with Hearth already open (#292 review): one read, no plug ask, then the redraw.
    @Test func anAlertTappedWithHearthOpenReadsOnceAndRedraws() async {
        let alert = Date(timeIntervalSince1970: 1_800_000_000), tap = alert.addingTimeInterval(4)
        func reads(active: Bool = true, lastRead: TimeInterval?) -> Bool {
            CpBrainForeground.alertTapReads(active: active, alertAt: alert,
                                            lastRead: lastRead.map { alert.addingTimeInterval($0) }, now: tap)
        }
        #expect(reads(lastRead: nil))
        #expect(reads(lastRead: -1), "read just before the alert: it can't show the offer")
        #expect(!reads(lastRead: 2), "read since the alert, seconds ago")
        #expect(!reads(active: false, lastRead: nil), "coming to the foreground reads by itself")
        #expect(CpBrainForeground.alertTapReads(active: true, alertAt: alert, lastRead: alert.addingTimeInterval(1),
                                                now: alert.addingTimeInterval(600)), "read since the alert, but long ago")
        let log = Events()
        #expect(await run(log, brainMode: true, plugsDue: false))
        #expect(log.all.filter { $0 == "read" }.count == 1 && log.all.last == "redraw")
    }

    /// The tap joins a running read. One that began before the alert may miss it, so one more follows;
    /// one that began after it is enough.
    @Test(arguments: [(-3.0, 2), (3, 1)]) func aJoinedReadFromBeforeTheAlertIsFollowedByOne(began: TimeInterval, reads: Int) async {
        let alert = Date(timeIntervalSince1970: 1_800_000_000)
        let log = Events()
        let gate = CpBrainPlugAskGate(now: { alert.addingTimeInterval(began) })
        let (release, go) = AsyncStream<Void>.makeStream()
        let once = OnceStream(release)
        let first = Task { await gate.run { await run(log, brainMode: true, plugsDue: false, hold: once) } }
        let deadline = Date().addingTimeInterval(2)
        while !log.all.contains("read"), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        let tap = Task { await CpBrainForeground.readForAlert(at: alert, gate: gate) { await run(log, brainMode: true, plugsDue: false) } }
        try? await Task.sleep(for: .milliseconds(50))
        go.yield(); go.finish()
        _ = await (first.value, tap.value)
        #expect(log.all.filter { $0 == "read" }.count == reads)
        #expect(log.all.last == "redraw")
        // Nothing running: its own read, once.
        let alone = Events()
        await CpBrainForeground.readForAlert(at: alert, gate: gate) { await run(alone, brainMode: true, plugsDue: false) }
        #expect(alone.all.filter { $0 == "read" }.count == 1)
    }

    /// Asking again right after joining an ask starts a new one, never the finished one. Which waiter
    /// wakes first varies, so many rounds.
    @Test func askingAgainAfterJoiningIsANewAsk() async {
        for round in 0..<300 {
            let gate = CpBrainPlugAskGate()
            let (held, go) = AsyncStream<Void>.makeStream()
            let first = Task { await gate.run { for await _ in held { break }; return true } }
            while await gate.began == nil { await Task.yield() }
            let again = Events()
            let second = Task {
                _ = await gate.run { true }
                _ = await gate.run { again.add("asked"); return true }
            }
            await Task.yield()
            go.yield(); go.finish()
            _ = await (first.value, second.value)
            #expect(again.all == ["asked"], "round \(round)")
        }
    }

    /// When that read fails, the sheet's card stays as saved, with its old "Checked at".
    @Test func aFailedReadLeavesTheSavedCard() async throws {
        typealias F = CpBrainFixture
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alert-tap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = F.viewStore(folder)
        let body = try F.body(F.offered)
        _ = await CpBrainRead.read(scope: F.scope, store: store, since: nil, clock: { F.t0 }, snapshotJson: { body })
        let saved = try #require(store.current(scope: F.scope, since: nil))
        _ = await F.failing(HaError("Test failure", code: 503), store: store, at: F.t0.addingTimeInterval(600))
        let kept = try #require(store.current(scope: F.scope, since: nil))
        #expect(kept.display == saved.display)
        #expect(kept.display.checkedAt == saved.display.checkedAt && kept.display.checkedAt != "—")
    }

    @Test func theAlertTapIsWired() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let center = try String(contentsOf: root.appendingPathComponent("Hearth/CpPushCenter.swift"), encoding: .utf8)
        #expect(center.contains("Task { await CpBrainPlugRefresh.alertTapped(at: alertAt, active: active) }"))
        let plugs = try String(contentsOf: root.appendingPathComponent("Shared/CpBrainPlugRefresh.swift"), encoding: .utf8)
        let from = try #require(plugs.range(of: "static func alertTapped("))
        let to = try #require(plugs.range(of: "\n    }\n", range: from.upperBound..<plugs.endIndex))
        let tapped = plugs[from.upperBound..<to.lowerBound]
        #expect(tapped.contains("CpBrainForeground.readForAlert(at: alertAt) {"), "a read already running is joined")
        #expect(tapped.contains("lastRead: CpBrainViewCache.lastReadBegan"))
        let cache = try String(contentsOf: root.appendingPathComponent("Shared/CpBrainViewCache.swift"), encoding: .utf8)
        #expect(cache.contains("let began = Date()\n        let result = await session.read("))
        #expect(cache.contains("lastBegan.withLock { $0 = began }"))
        #expect(tapped.contains("askPlugs: { false }"))
        #expect(tapped.contains("redraw: redrawAfterRead"))
        #expect(!tapped.contains("askNow"))
    }

    private func run(_ log: Events, brainMode: Bool, plugsDue: Bool, hold: OnceStream? = nil) async -> Bool {
        await CpBrainForeground.run(brainMode: brainMode, askPlugs: {
            log.add("ask")
            if plugsDue { log.add("reread") }
            return plugsDue
        }, read: {
            log.add("read")
            await hold?.wait()
        }, redraw: { log.add("redraw") })
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ event: String) { lock.withLock { list.append(event) } }
    var all: [String] { lock.withLock { list } }
}

/// Holds the first read until the test lets it go.
private final class OnceStream: @unchecked Sendable {
    private let stream: AsyncStream<Void>
    init(_ stream: AsyncStream<Void>) { self.stream = stream }
    func wait() async { for await _ in stream { break } }
}
