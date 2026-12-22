import Foundation
import Testing
@testable import HearthKit

private final class MemoryStorage: CpBrainModeStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    init(_ data: Data? = nil) { self.data = data }
    func read() throws -> Data? { lock.withLock { data } }
    func update(_ body: (Data?) throws -> Data?) throws {
        try lock.withLock { if let next = try body(data) { data = next } }
    }
    func remove() throws { lock.withLock { data = nil } }
}

/// Home Assistant as a tile's step sees it: counts the calls that left.
private final class FakeCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var sent = 0
    var count: Int { lock.withLock { sent } }
    func send(_ mayLeave: () -> Bool, failing error: Error? = nil) throws {
        // As `HaClient.send`: refused at the boundary, nothing leaves.
        guard mayLeave() else { throw HaError("Configuration changed · Refresh to check") }
        lock.withLock { sent += 1 }
        if let error { throw error }
    }
}

@Suite("One tap on a Quick or Favourites tile sends at most one command (QA-41)")
struct TileRunTests {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)
    private let script = "script.movie", plug = "switch.coffee"

    private func store(_ storage: any CpBrainModeStorage = MemoryStorage(), scope: String = "home") -> TileRunStore {
        TileRunStore(storage: storage, kind: "quick", scope: scope)
    }

    private func token(_ store: TileRunStore, _ id: String, on: Bool? = nil, now: Date) throws -> String {
        tileRunLook(try store.runs()[id], name: "Movie", on: on, now: now).token
    }

    /// One whole tap against `calls`, `readTook` seconds after it.
    private func tap(_ store: TileRunStore, _ id: String, shown: String, calls: FakeCalls, at: Date,
                     readTook: TimeInterval = 0.2, available: Bool = true, readError: Error? = nil,
                     sendError: Error? = nil, inTime: Bool = true, isCurrent: Bool = true) async throws {
        guard let run = try store.tap(id: id, turnOn: true, shown: shown, now: at).run else { return }
        let sendAt = at.addingTimeInterval(readTook)
        let ending = await runTileStep(isCurrent: { isCurrent }, available: {
            if let readError { throw readError }
            return available
        }, claimDispatch: { preflight in
            try store.claimDispatch(run, preflightEnded: preflight, monotonicAge: readTook, now: sendAt)
        }, inTime: { inTime }, send: { try calls.send($0, failing: sendError) }, now: { sendAt })
        try store.finish(run, ending, now: sendAt)
    }

    @Test("A double tap runs a script once, even when the first call already ended")
    func doubleTapAfterEnd() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t)
        try await tap(store, script, shown: "", calls: calls, at: t.addingTimeInterval(0.4))
        #expect(calls.count == 1)
        // The redrawn tile runs again: a deliberate second run.
        try await tap(store, script, shown: try token(store, script, now: t.addingTimeInterval(2)), calls: calls,
                      at: t.addingTimeInterval(2))
        #expect(calls.count == 2)
    }

    @Test("A tap while the first runs sends nothing, whichever drawing it came from")
    func tapWhileRunning() throws {
        let store = self.store()
        #expect(try store.tap(id: script, turnOn: true, shown: "", now: t).decision == .start)
        let later = t.addingTimeInterval(3)
        #expect(try store.tap(id: script, turnOn: true, shown: "", now: later).decision == .used)
        let running = try token(store, script, now: later)
        #expect(try store.tap(id: script, turnOn: true, shown: running, now: later).decision == .used)
        let look = tileRunLook(try store.runs()[script], name: "Movie", on: nil, now: later)
        #expect(look.readings == ["Running…", "Running"])
        #expect(look.spoken == "Movie, running")
    }

    @Test("Two taps at once: the App Group's lock lets one start")
    func simultaneousTaps() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<16 {
                group.addTask { [t, script] in
                    let store = TileRunStore(storage: CpBrainModeFileStorage(directory: folder, name: TileRunStore.recordName,
                        maximumBytes: TileRunStore.maximumBytes), kind: "quick", scope: "home")
                    return try store.tap(id: script, turnOn: true, shown: "", now: t).run != nil
                }
            }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(started == 1)
    }

    @Test("A run's dispatch is claimed once")
    func claimOnce() throws {
        let store = self.store()
        let run = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
        #expect(try store.claimDispatch(run, preflightEnded: t, monotonicAge: 0, now: t) == .claimed)
        #expect(try store.claimDispatch(run, preflightEnded: t, monotonicAge: 0, now: t) == .notCurrent)
    }

    @Test("Past the deadline nothing is sent and the tile says so", arguments: [
        ("script.movie", "Didn't run · Try again"), ("switch.coffee", "Not sent · Try again"),
    ])
    func late(_ id: String, _ words: String) async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, id, shown: "", calls: calls, at: t, readTook: 16)
        #expect(calls.count == 0)
        let now = t.addingTimeInterval(17)
        let look = tileRunLook(try store.runs()[id], name: "Movie", on: false, now: now)
        #expect(look.readings.first == words)
        // Its Try again sends exactly one.
        try await tap(store, id, shown: look.token, calls: calls, at: now)
        #expect(calls.count == 1)
    }

    @Test("Stopped at the dispatch boundary, unavailable, unreadable, changed or refused: known not run")
    func notRun() async throws {
        for number in 0..<5 {
            let store = self.store(), calls = FakeCalls()
            switch number {
            case 0: try await tap(store, script, shown: "", calls: calls, at: t, inTime: false)
            case 1: try await tap(store, script, shown: "", calls: calls, at: t, available: false)
            case 2: try await tap(store, script, shown: "", calls: calls, at: t, readError: URLError(.timedOut))
            case 3: try await tap(store, script, shown: "", calls: calls, at: t, isCurrent: false)
            default: try await tap(store, script, shown: "", calls: calls, at: t, sendError: HaError("no", code: 400))
            }
            #expect(calls.count == (number == 4 ? 1 : 0))
            #expect(try store.runs()[script]?.ending == .notSent, "case \(number)")
        }
    }

    @Test("An unanswered script reads Not confirmed and is never re-sent by itself")
    func unconfirmedScript() async throws {
        for error in [URLError(.networkConnectionLost), HaError("bad", code: 502)] as [Error] {
            let store = self.store(), calls = FakeCalls()
            try await tap(store, script, shown: "", calls: calls, at: t, sendError: error)
            // The stale "Running…" or plain drawing can't run it again.
            try await tap(store, script, shown: "", calls: calls, at: t.addingTimeInterval(11))
            #expect(calls.count == 1)
            let look = tileRunLook(try store.runs()[script], name: "Movie", on: nil, now: t.addingTimeInterval(12))
            #expect(look.readings == ["Not confirmed"])
            #expect(look.spoken == "Movie may have run; not confirmed.")
        }
    }

    @Test("An unanswered switch only checks again, and reads plain once it is as asked for")
    func unconfirmedSwitch() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, plug, shown: "", calls: calls, at: t, sendError: URLError(.timedOut))
        let now = t.addingTimeInterval(12), run = try #require(try store.runs()[plug])
        let settled = tileRunLook(run, name: "Coffee", on: true, now: now)
        #expect(settled.readings.isEmpty)
        #expect(tileTapDecision(shown: settled.token, last: run, now: now) == .start)
        let open = tileRunLook(run, name: "Coffee", on: false, now: now)
        #expect(open.readings.first == "No answer · Check again")
        try await tap(store, plug, shown: open.token, calls: calls, at: now)
        #expect(calls.count == 1)
        #expect(tileRunLook(try store.runs()[plug], name: "Coffee", on: false, now: now).readings.isEmpty)
    }

    @Test("A run iOS ended stops reading as running at its bound, by entries drawn ahead")
    func processEnded() throws {
        let store = self.store()
        _ = try store.tap(id: script, turnOn: true, shown: "", now: t)
        let runs = try store.runs(), run = try #require(runs[script])
        let bound = t.addingTimeInterval(tileRunBound), gone = bound.addingTimeInterval(tileRunEndingShownFor)
        #expect(tileRunRedrawDates(runs, after: t) == [bound, gone])
        #expect(run.phase(now: bound.addingTimeInterval(-0.1)) == .running)
        #expect(run.phase(now: bound) == .unconfirmed)
        #expect(run.phase(now: gone) == .idle)
        #expect(run.phase(now: t.addingTimeInterval(-60)) == .idle)
        #expect(tileRunNextRead(runs, now: t, normal: gone) == t.addingTimeInterval(tileRunReadBackAfter))
        #expect(tileRunNextRead(runs, now: bound, normal: gone) == gone)
        // Resumed after the bound, it still can't send.
        #expect(try store.claimDispatch(run, preflightEnded: bound, monotonicAge: tileRunBound, now: bound) == .late(.hardCap))
    }

    @Test("Another account's runs, and an unreadable record, are not this widget's")
    func scopes() throws {
        let storage = MemoryStorage()
        _ = try store(storage).tap(id: script, turnOn: true, shown: "", now: t)
        #expect(try store(storage, scope: "other").runs().isEmpty)
        let damaged = store(MemoryStorage(Data("nope".utf8)))
        #expect(try damaged.runs().isEmpty)
        #expect(try damaged.tap(id: script, turnOn: true, shown: "old|idle", now: t).decision == .used)
        #expect(try damaged.tap(id: script, turnOn: true, shown: "a|b|c", now: t).decision == .used)
    }

    @Test("Both panels draw the last tap; an unavailable tile stays Unavailable")
    func panels() throws {
        let run = TileRun(id: script, opID: "op", turnOn: true, startedAt: t)
        let quick = quickPanel(QuickSnapshot(keys: [QuickKey(id: script, name: "Movie time")], checkedAt: "9:41 AM")
            .drawing([script: run], at: t))
        #expect(quick.tiles[0].reading == "Running…")
        #expect(quick.tiles[0].tapToken == "op|running")
        #expect(panelShownTiles(quick.tiles)[0].tapToken == "op|running")
        let off = TileRun(id: plug, opID: "op", turnOn: false, startedAt: t)
        let items = [Fav(id: plug, name: "Coffee", on: true), Fav(id: "switch.a", name: "A", on: false)]
        let favourites = favouritesPanel(FavSnapshot(items: items, checkedAt: "").drawing([plug: off], at: t))
        #expect(favourites.tiles.map(\.reading) == ["Turning off…", "Off"])
        let gone = [Fav(id: plug, name: "Coffee", on: false, available: false)]
        #expect(favouritesPanel(FavSnapshot(items: gone, checkedAt: "").drawing([plug: off], at: t)).tiles[0].reading == "Unavailable")
    }

    @Test("A narrow tile falls back to a shorter whole line, its tie-breaker kept")
    func shortLines() {
        func tile(_ tie: String?) -> PanelTile {
            PanelTile(id: script, name: "Movie", reading: "Didn't run · Try again", icon: "", lit: true, live: true, turnOn: true,
                      tieBreaker: tie, shortReadings: ["Didn't run · Retry", "Didn't run"])
        }
        #expect(tile(nil).readingLines == ["Didn't run · Try again", "Didn't run · Retry", "Didn't run"])
        #expect(tile("2").readingLines == ["Didn't run · Try again · 2", "Didn't run · Retry · 2", "Didn't run · 2", "2"])
    }
}
