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

/// Reads, but its writes fail while `full`.
private final class FullStorage: CpBrainModeStorage, @unchecked Sendable {
    private let memory = MemoryStorage()
    private let lock = NSLock()
    private var isFull = true
    var full: Bool { get { lock.withLock { isFull } } set { lock.withLock { isFull = newValue } } }
    func read() throws -> Data? { try memory.read() }
    func update(_ body: (Data?) throws -> Data?) throws {
        try memory.update { data in
            let next = try body(data)
            if next != nil, full { throw CocoaError(.fileWriteOutOfSpace) }
            return next
        }
    }
    func remove() throws { try memory.remove() }
}

/// Its lock can't be taken while `locked`: `update` throws before it asks anything.
private final class LockedStorage: CpBrainModeStorage, @unchecked Sendable {
    private let memory = MemoryStorage()
    private let lock = NSLock()
    private var isLocked = false
    var locked: Bool { get { lock.withLock { isLocked } } set { lock.withLock { isLocked = newValue } } }
    func read() throws -> Data? { try memory.read() }
    func update(_ body: (Data?) throws -> Data?) throws {
        if locked { throw CocoaError(.fileWriteNoPermission) }
        try memory.update(body)
    }
    func remove() throws { try memory.remove() }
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
        TileRunStore(storage: storage, scope: scope)
    }

    private func token(_ store: TileRunStore, _ id: String, on: Bool? = nil, now: Date) throws -> String {
        tileRunLook(store.runs()[id], on: on, now: now).token
    }

    /// One whole tap against `calls`, `readTook` seconds after it.
    private func tap(_ store: TileRunStore, _ id: String, turnOn: Bool = true, shown: String, calls: FakeCalls, at: Date,
                     readTook: TimeInterval = 0.2, available: Bool = true, readError: Error? = nil,
                     sendError: Error? = nil, inTime: Bool = true, isCurrent: Bool = true) async throws {
        guard let run = try store.tap(id: id, turnOn: turnOn, shown: shown, now: at).run else { return }
        let sendAt = at.addingTimeInterval(readTook)
        let ending = await runTileStep(isCurrent: { isCurrent }, available: {
            if let readError { throw readError }
            return available
        }, claimDispatch: { preflight in
            try store.claimDispatch(run, preflightEnded: preflight, monotonicAge: readTook, now: sendAt)
        }, inTime: { inTime }, send: { try calls.send($0, failing: sendError) }, now: { sendAt })
        try store.finish(run, ending, now: sendAt)
    }

    @Test("A double tap runs a script once, even when the first call ended and the tile was redrawn")
    func doubleTapAfterEnd() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t)
        try await tap(store, script, shown: "", calls: calls, at: t.addingTimeInterval(0.4))
        #expect(calls.count == 1)
        // Redrawn between the taps: still "Running…", and refused.
        let soon = t.addingTimeInterval(2)
        #expect(tileRunLook(store.runs()[script], on: nil, now: soon).readings == ["Running…", "Running"])
        try await tap(store, script, shown: token(store, script, now: soon), calls: calls, at: soon)
        #expect(calls.count == 1)
        // The refused tap did not extend it: from 3 s the plain tile runs again, a deliberate second run.
        #expect(tileRunRedrawDates(store.runs(), after: soon) == [t.addingTimeInterval(3)])
        let later = t.addingTimeInterval(3.1)
        #expect(tileRunLook(store.runs()[script], on: nil, now: later).readings.isEmpty)
        try await tap(store, script, shown: token(store, script, now: later), calls: calls, at: later)
        #expect(calls.count == 2)
    }

    @Test("A finished script is not read again just to end its Running…")
    func finishedScriptNextRead() async throws {
        let store = self.store()
        try await tap(store, script, shown: "", calls: FakeCalls(), at: t)
        let now = t.addingTimeInterval(1), normal = t.addingTimeInterval(3600)
        #expect(store.runs()[script]?.phase(now: now) == .running)
        #expect(tileRunNextRead(store.runs(), now: now, normal: normal) == normal)
    }

    @Test("A script that did not run says so at once and can be tried again at once")
    func failedScriptRetries() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, available: false)
        let now = t.addingTimeInterval(0.5)
        let look = tileRunLook(store.runs()[script], on: nil, now: now)
        #expect(look.readings.first == "Didn't run · Try again")
        try await tap(store, script, shown: look.token, calls: calls, at: now)
        #expect(calls.count == 1)
    }

    @Test("A script that may have run says so at once, but starts again only after the wait")
    func unansweredScriptWaits() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, sendError: URLError(.networkConnectionLost))
        for (after, sent) in [(1.0, 1), (3.1, 2)] {
            let now = t.addingTimeInterval(after)
            let look = tileRunLook(store.runs()[script], on: nil, now: now)
            #expect(look.readings == ["Not confirmed"])
            try await tap(store, script, shown: look.token, calls: calls, at: now)
            #expect(calls.count == sent)
        }
    }

    @Test("A script answered late still rests 1 s after its run ended, on the redrawn tile too (QA-270)", arguments: [2.5, 3, 5, 12])
    func restsAfterALateAnswer(_ took: TimeInterval) async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: took)
        let ended = t.addingTimeInterval(took), again = ended.addingTimeInterval(1)
        for after in [0, 0.3, 0.5, 0.9] {
            let now = ended.addingTimeInterval(after), look = tileRunLook(store.runs()[script], on: nil, now: now)
            #expect(look.readings == ["Running…", "Running"], "\(after) s after its end")
            try await tap(store, script, shown: look.token, calls: calls, at: now)
            #expect(calls.count == 1, "\(after) s after its end")
        }
        // An entry drawn ahead ends the rest, and the tap after it is a deliberate second run.
        #expect(tileRunRedrawDates(store.runs(), after: ended) == [again])
        let look = tileRunLook(store.runs()[script], on: nil, now: again)
        #expect(look.readings.isEmpty)
        try await tap(store, script, shown: look.token, calls: calls, at: again)
        #expect(calls.count == 2)
    }

    @Test("A script that may have run rests 1 s after its late end; one known not run doesn't (QA-270)")
    func restsAfterALateFailure() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5, sendError: URLError(.timedOut))
        for (after, sent) in [(5.5, 1), (6.0, 2)] {
            let now = t.addingTimeInterval(after), look = tileRunLook(store.runs()[script], on: nil, now: now)
            #expect(look.readings == ["Not confirmed"])
            try await tap(store, script, shown: look.token, calls: calls, at: now)
            #expect(calls.count == sent)
        }
        let other = self.store(), none = FakeCalls()
        try await tap(other, script, shown: "", calls: none, at: t, readTook: 5, available: false)
        let now = t.addingTimeInterval(5.1)
        try await tap(other, script, shown: token(other, script, now: now), calls: none, at: now)
        #expect(none.count == 1)
    }

    @Test("A sent script iOS ended rests 1 s after its bound; an end in the future never holds it (QA-270)")
    func restsAfterTheBound() {
        let bound = t.addingTimeInterval(tileRunBound)
        let stopped = TileRun(id: script, opID: "a", turnOn: true, startedAt: t, sentAt: t)
        #expect(stopped.holds(bound.addingTimeInterval(0.9)) && !stopped.holds(bound.addingTimeInterval(1)))
        let neverSent = TileRun(id: script, opID: "b", turnOn: true, startedAt: t)
        #expect(!neverSent.holds(bound.addingTimeInterval(0.5)), "known not run: Try again works at once")
        let clockBack = TileRun(id: script, opID: "c", turnOn: true, startedAt: t, sentAt: t, ending: .done, endedAt: t.addingTimeInterval(3600))
        #expect(!clockBack.holds(t.addingTimeInterval(10)))
        let plugRun = TileRun(id: plug, opID: "d", turnOn: true, startedAt: t, sentAt: t, ending: .done, endedAt: t.addingTimeInterval(5))
        #expect(!plugRun.holds(t.addingTimeInterval(5.1)), "a switch asks for a state: no wait")
    }

    /// What `place` draws of the script at `date`, from a timeline made at `made`.
    private func drawn(_ store: TileRunStore, in place: String? = "quick|1", made: Date, at date: Date) -> TileRunLook {
        tileRunLook(store.runs(of: [script], drawnIn: place, at: made)[script], on: nil, now: date, readAt: made)
    }

    @Test("A script rests 3 s after the first drawing of its run's end, however long the widget read (QA-270)",
          arguments: [0.5, 1.5, 5], [false, true])
    func restsAfterASlowRead(_ read: TimeInterval, unanswered: Bool) async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5, sendError: unanswered ? URLError(.timedOut) : nil)
        let made = t.addingTimeInterval(5 + read), rested = made.addingTimeInterval(3)
        for after in [0, 0.5, 1.5, 2.9] {
            let now = made.addingTimeInterval(after), look = drawn(store, made: made, at: now)
            #expect(look.readings.first == (unanswered ? "Not confirmed" : "Running…"), "\(after) s")
            try await tap(store, script, shown: look.token, calls: calls, at: now)
            #expect(calls.count == 1, "\(after) s after the timeline was made")
        }
        #expect(tileRunRedrawDates(store.runs(of: [script], drawnIn: "quick|1", at: made), after: made).first == rested)
        try await tap(store, script, shown: drawn(store, made: made, at: rested).token, calls: calls, at: rested)
        #expect(calls.count == 2, "a tap after the wait is a deliberate second run")
    }

    @Test("Later drawings of the same end don't start its rest again; each widget and size counts its own (QA-270)")
    func restCountsOnce() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5)
        let made = t.addingTimeInterval(7), rested = made.addingTimeInterval(3)
        let first = drawn(store, made: made, at: made)
        // A refused tap redraws the widget, and so does a tap on another tile.
        let again = made.addingTimeInterval(2)
        try await tap(store, script, shown: first.token, calls: calls, at: again)
        #expect(drawn(store, made: again, at: again).readings.first == "Running…")
        #expect(tileRunRedrawDates(store.runs(of: [script], drawnIn: "quick|1", at: again), after: again) == [rested])
        #expect(drawn(store, made: rested, at: rested).readings.isEmpty)
        #expect(drawn(store, in: "favourites|1", made: rested, at: rested).readings.first == "Running…")
        #expect(drawn(store, in: nil, made: rested, at: rested).readings.first == "Running…", "a snapshot rests")
        #expect(drawn(store, made: rested, at: rested).readings.isEmpty, "and starts nothing")
        #expect(calls.count == 1)
        try await tap(store, script, shown: drawn(store, made: rested, at: rested).token, calls: calls, at: rested)
        #expect(calls.count == 2)
        // The new run counts its own.
        let next = rested.addingTimeInterval(6)
        #expect(drawn(store, made: next, at: next).readings.first == "Running…")
    }

    @Test("\"Not confirmed\" drawn ahead at the bound rests 3 s, whether or not its call had left (QA-270)", arguments: [0.1, 0.5])
    func restsAtTheBoundDrawnAhead(_ made: TimeInterval) async throws {
        let store = self.store(), calls = FakeCalls(), read = t.addingTimeInterval(made)
        let run = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
        if made > 0.3 { _ = try store.claimDispatch(run, preflightEnded: t.addingTimeInterval(0.3), monotonicAge: 0.3, now: t.addingTimeInterval(0.3)) }
        let ahead = store.runs(of: [script], drawnIn: "quick|1", at: read)
        if made < 0.3 { _ = try store.claimDispatch(run, preflightEnded: t.addingTimeInterval(0.3), monotonicAge: 0.3, now: t.addingTimeInterval(0.3)) }
        try store.finish(run, .unconfirmed, now: t.addingTimeInterval(20))
        for (after, sent) in [(25.0, 0), (27.9, 0), (28.0, 1)] {
            let now = t.addingTimeInterval(after), look = tileRunLook(ahead[script], on: nil, now: now, readAt: read)
            #expect(look.readings == ["Not confirmed"])
            try await tap(store, script, shown: look.token, calls: calls, at: now)
            #expect(calls.count == sent, "\(after) s after the tap")
        }
        #expect(tileRunRedrawDates(ahead, after: read).prefix(2) == [t.addingTimeInterval(25), t.addingTimeInterval(28)])
    }

    @Test("An end first drawn late still rests, and a redraw never cuts its rest short (QA-270)", arguments: [27, 119.0])
    func restsWhenFirstDrawnLate(_ late: TimeInterval) async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5)
        let made = t.addingTimeInterval(5 + late), again = made.addingTimeInterval(1.5)
        #expect(drawn(store, made: made, at: made).readings.first == "Running…")
        _ = try store.tap(id: plug, turnOn: true, shown: "", now: again)
        #expect(drawn(store, made: again, at: again).readings.first == "Running…")
        #expect(drawn(store, made: again, at: made.addingTimeInterval(3)).readings.isEmpty)
    }

    @Test("A first drawing that can't be recorded still rests (QA-270)")
    func restsWithoutARecord() async throws {
        let storage = FullStorage(), store = self.store(storage), calls = FakeCalls()
        storage.full = false
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5)
        storage.full = true
        let made = t.addingTimeInterval(7), look = drawn(store, made: made, at: made)
        #expect(look.readings.first == "Running…")
        #expect(try store.tap(id: script, turnOn: true, shown: look.token, now: made).run == nil)
        #expect(drawn(store, made: made, at: made.addingTimeInterval(3)).readings.isEmpty)
    }

    @Test("A blank tap beside a resting script, a shared read and a read after a change keep its one rest (QA-94, QA-270)")
    func restsInAKeptTimeline() async throws {
        struct Entry { let date: Date, look: TileRunLook }
        let store = self.store(), calls = FakeCalls(), kept = WidgetKeptTimelines(), key = "quick|systemMedium"
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5)
        func read(at made: Date) -> [Entry] {
            let runs = store.runs(of: [script], drawnIn: "quick|1", at: made)
            return ([made] + tileRunRedrawDates(runs, after: made)).map { Entry(date: $0, look: tileRunLook(runs[script], on: nil, now: $0, readAt: made)) }
        }
        /// What WidgetKit shows of a timeline at `date`: its last entry that is due.
        func shown(_ entries: [Entry]?, at date: Date) -> TileRunLook? { entries?.last { $0.date <= date }?.look }
        let made = t.addingTimeInterval(7), rested = made.addingTimeInterval(3)
        #expect(kept.admit(key, now: made, stamp: "ended", as: Entry.self) { _ in } == .read)
        _ = kept.finish(read(at: made), nextReload: made.addingTimeInterval(3600), for: key, at: made, stamp: "ended")
        // A blank tap beside the resting tile draws the kept timeline. (A tap on the tile is refused, stamped and read again.)
        let blank = kept.kept(key, unchangedAt: "ended", as: Entry.self)?.entries
        #expect(kept.admit(key, now: made.addingTimeInterval(2), stamp: "ended", as: Entry.self) { _ in } == .recent)
        for (after, resting) in [(0, true), (2.0, true), (2.9, true), (3, false), (60, false)] {
            #expect((shown(blank, at: made.addingTimeInterval(after))?.readings.first == "Running…") == resting, "\(after) s after it was made")
        }
        // Something else on the widget changes: it is read again, and the rest still ends when it was going to.
        #expect(kept.kept(key, unchangedAt: "changed", as: Entry.self) == nil)
        let again = read(at: made.addingTimeInterval(2))
        #expect(shown(again, at: made.addingTimeInterval(2.9))?.readings.first == "Running…")
        #expect(shown(again, at: rested)?.readings.isEmpty == true)
        // The tap after the rest, from the kept timeline, is one deliberate run.
        try await tap(store, script, shown: try #require(shown(blank, at: rested)).token, calls: calls, at: rested)
        #expect(calls.count == 2)
    }

    @Test("Only a script's end just drawn rests: not a run known not sent, a switch, or an old end (QA-270)")
    func whatNeverRests() {
        func run(_ id: String, _ ending: TileRun.Ending?) -> TileRun {
            TileRun(id: id, opID: "a", turnOn: true, startedAt: t, sentAt: t, ending: ending, endedAt: ending == nil ? nil : t.addingTimeInterval(5))
        }
        let soon = t.addingTimeInterval(7)
        #expect(run(script, .done).endIsNews(soon) && run(script, .unconfirmed).endIsNews(soon))
        for other in [run(script, .notSent), run(script, nil), run(plug, .done), run(plug, .unconfirmed)] { #expect(!other.endIsNews(soon)) }
        #expect(!run(script, .done).endIsNews(t.addingTimeInterval(5 + 120)), "opened later: live at once")
        #expect(!run(script, .done).endIsNews(t.addingTimeInterval(-60)), "a clock moved back")
        var back = run(script, .done)
        back.restsUntil = t.addingTimeInterval(3600)
        #expect(!back.rests(soon), "a clock moved back never holds it")
    }

    @Test("A drawing's rest isn't stored, and first drawings leave the record once old (QA-270)")
    func firstDrawingsArePruned() async throws {
        let storage = MemoryStorage(), store = self.store(storage), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5)
        _ = store.runs(of: [script], drawnIn: "quick|1", at: t.addingTimeInterval(7))
        #expect(store.runs()[script]?.endDrawn == ["quick|1": t.addingTimeInterval(7)])
        #expect(store.runs()[script]?.restsUntil == nil)
        _ = try store.tap(id: plug, turnOn: true, shown: "", now: t.addingTimeInterval(180))
        #expect(store.runs()[script]?.ending == .done)
        #expect(store.runs()[script]?.endDrawn == nil)
    }

    @Test("Quick and Favourites count a script's rest from their own drawing, after their reads (QA-270)",
          arguments: [("QuickProvider", "quickKind", ""), ("FavouritesProvider", "favouritesKind", ", showing: snap.shownOn")])
    func widgetsSayWhereTheyDraw(_ provider: String, kind: String, shows: String) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("HearthWidgets/HearthWidgetBundle.swift"), encoding: .utf8)
        let start = try #require(text.range(of: "struct \(provider): TimelineProvider"))
        let rest = text[start.upperBound...], body = rest[..<(rest.range(of: "\nstruct ")?.lowerBound ?? rest.endIndex)]
        let timeline = try #require(body.range(of: "func getTimeline(in context: Context"))
        for (part, family) in [(body[..<timeline.lowerBound], "nil"), (body[timeline.upperBound...], "family" + shows)] {
            let read = try #require(part.range(of: ".fetch()")), now = try #require(part.range(of: "let now = Date()"))
            let runs = try #require(part.range(of: "kind: TileRunRuntime.\(kind), family: \(family), at: now)"))
            #expect(read.upperBound < now.lowerBound && now.upperBound < runs.lowerBound)
        }
    }

    /// Main's decision of 2026-12-26 (QA-535), as on the Lights card; until then a redrawn switch could be tapped at once.
    @Test("A double tap on a switch sends one command, though its tile was redrawn; 1.5 s after the first tap it works again")
    func switchDoubleTap() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, plug, shown: "", calls: calls, at: t)
        let now = t.addingTimeInterval(1)
        #expect(tileRunLook(store.runs()[plug], on: true, now: now).readings.isEmpty)
        try await tap(store, plug, turnOn: false, shown: token(store, plug, on: true, now: now), calls: calls, at: now)
        #expect(calls.count == 1)
        let later = t.addingTimeInterval(1.6)
        try await tap(store, plug, turnOn: false, shown: token(store, plug, on: true, now: later), calls: calls, at: later)
        #expect(calls.count == 2)
        #expect(store.runs()[plug]?.turnOn == false)
    }

    @Test("One script on Quick and on Favourites: a tap on each runs it once")
    func oneScriptTwoWidgets() async throws {
        let storage = MemoryStorage(), calls = FakeCalls()
        let quick = store(storage), favourites = store(storage)
        let items = [Fav(id: script, name: "Movie", on: false)]
        func favourite(_ now: Date) -> PanelTile {
            favouritesPanel(FavSnapshot(items: items, checkedAt: "").drawing(favourites.runs(), at: now)).tiles[0]
        }
        let before = favourite(t).tapToken
        try await tap(quick, script, shown: "", calls: calls, at: t)
        let now = t.addingTimeInterval(1)
        // Drawn before the tap on Quick, then redrawn after it.
        try await tap(favourites, script, shown: before, calls: calls, at: now)
        #expect(favourite(now).reading == "Running…")
        try await tap(favourites, script, shown: favourite(now).tapToken, calls: calls, at: now)
        #expect(calls.count == 1)
    }

    /// The Favourites tile for `plug`, read `on`.
    private func plugTile(_ store: TileRunStore, on: Bool, now: Date) -> PanelTile {
        favouritesPanel(FavSnapshot(items: [Fav(id: plug, name: "Coffee", on: on)], checkedAt: "")
            .drawing(store.runs(), at: now)).tiles[0]
    }

    @Test("A failed switch that reads as asked is drawn plain, and its tap is an ordinary one", arguments: [true, false])
    func failedSwitchAsAsked(_ asked: Bool) async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, plug, turnOn: asked, shown: "", calls: calls, at: t, readTook: 16)
        let now = t.addingTimeInterval(17), tile = plugTile(store, on: asked, now: now)
        #expect(tile.reading == (asked ? "On" : "Off"))
        #expect(tile.turnOn == !asked)
        try await tap(store, plug, turnOn: tile.turnOn, shown: tile.tapToken, calls: calls, at: now)
        #expect(calls.count == 1)
        #expect(store.runs()[plug]?.turnOn == !asked)
    }

    @Test("Try again asks for what the failed tap asked for", arguments: [true, false])
    func tryAgainKeepsDirection(_ asked: Bool) async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, plug, turnOn: asked, shown: "", calls: calls, at: t, readTook: 16)
        let run = store.runs()[plug], now = t.addingTimeInterval(17), tile = plugTile(store, on: !asked, now: now)
        #expect(tile.reading == "Not sent · Try again")
        #expect(tile.turnOn == asked)
        // The words and the direction come from one place, whatever the tile's own reading says.
        let look = tileRunLook(run, on: nil, now: now)
        let opposite = PanelTile(id: plug, name: "Coffee", reading: "", icon: "", lit: false, live: true, turnOn: !asked)
        #expect(opposite.with(look).turnOn == asked)
        try await tap(store, plug, turnOn: tile.turnOn, shown: tile.tapToken, calls: calls, at: now)
        #expect(calls.count == 1)
        #expect(store.runs()[plug]?.turnOn == asked)
    }

    @Test("The switch changes after the tile was drawn: the tap still asks for what the tile said")
    func readingChangesBeforeTap() async throws {
        // Drawn "Not sent · Try again" (off), then someone turns it on: the tap asks for on, never off.
        let store = self.store(), calls = FakeCalls()
        try await tap(store, plug, shown: "", calls: calls, at: t, readTook: 16)
        let now = t.addingTimeInterval(17), drawnOff = plugTile(store, on: false, now: now)
        #expect(plugTile(store, on: true, now: now).turnOn == false)
        try await tap(store, plug, turnOn: drawnOff.turnOn, shown: drawnOff.tapToken, calls: calls, at: now)
        #expect(store.runs()[plug]?.turnOn == true)
        // Drawn plain (on), then someone turns it off: the tap asks for off.
        let other = self.store()
        try await tap(other, plug, shown: "", calls: calls, at: t, readTook: 16)
        let drawnOn = plugTile(other, on: true, now: now)
        try await tap(other, plug, turnOn: drawnOn.turnOn, shown: drawnOn.tapToken, calls: calls, at: now)
        #expect(other.runs()[plug]?.turnOn == false)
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
        let look = tileRunLook(store.runs()[script], on: nil, now: later)
        #expect(look.readings == ["Running…", "Running"])
        #expect(look.spoken == ", running")
    }

    @Test("Two taps at once: the App Group's lock lets one start")
    func simultaneousTaps() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let started = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<16 {
                group.addTask { [t, script] in
                    let store = TileRunStore(storage: CpBrainModeFileStorage(directory: folder, name: TileRunStore.recordName,
                        maximumBytes: TileRunStore.maximumBytes), scope: "home")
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
        let look = tileRunLook(store.runs()[id], on: false, now: now)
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
            #expect(store.runs()[script]?.ending == .notSent, "case \(number)")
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
            let look = tileRunLook(store.runs()[script], on: nil, now: t.addingTimeInterval(12))
            #expect(look.readings == ["Not confirmed"])
            #expect(look.spoken == " may have run; not confirmed.")
        }
    }

    @Test("An unanswered switch only checks again, and reads plain once it is as asked for")
    func unconfirmedSwitch() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, plug, shown: "", calls: calls, at: t, sendError: URLError(.timedOut))
        let now = t.addingTimeInterval(12), run = try #require(store.runs()[plug])
        let settled = tileRunLook(run, on: true, now: now)
        #expect(settled.readings.isEmpty)
        #expect(tileTapDecision(shown: settled.token, last: run, now: now) == .start)
        let open = tileRunLook(run, on: false, now: now)
        #expect(open.readings.first == "No answer · Check again")
        try await tap(store, plug, shown: open.token, calls: calls, at: now)
        #expect(calls.count == 1)
        #expect(tileRunLook(store.runs()[plug], on: false, now: now).readings.isEmpty)
    }

    @Test("A run iOS ended stops reading as running at its bound, by entries drawn ahead")
    func processEnded() throws {
        let store = self.store()
        let begun = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
        let bound = t.addingTimeInterval(tileRunBound), gone = bound.addingTimeInterval(tileRunEndingShownFor)
        #expect(tileRunRedrawDates(store.runs(), after: t) == [bound, bound.addingTimeInterval(3), gone])
        #expect(tileRunNextRead(store.runs(), now: t, normal: gone) == t.addingTimeInterval(tileRunReadBackAfter))
        #expect(tileRunNextRead(store.runs(), now: bound, normal: gone) == gone)
        // Never claimed, read once it can't be: not sent. Drawn ahead while it still could be: not known.
        let deadline = t.addingTimeInterval(widgetDispatchHardCap)
        #expect(begun.phase(now: deadline) == .running)
        #expect(begun.phase(now: deadline.addingTimeInterval(0.1)) == .notSent)
        #expect(begun.phase(now: bound) == .notSent)
        #expect(begun.phase(now: bound.addingTimeInterval(-0.1), readAt: deadline) == .running)
        #expect(begun.phase(now: bound, readAt: t) == .unconfirmed)
        // Resumed after the bound, it still can't send.
        #expect(try store.claimDispatch(begun, preflightEnded: bound, monotonicAge: tileRunBound, now: bound) == .late(.hardCap))
        #expect(try store.claimDispatch(begun, preflightEnded: t, monotonicAge: 1, now: t.addingTimeInterval(1)) == .claimed)
        let claimed = try #require(store.runs()[script])
        #expect(claimed.phase(now: bound.addingTimeInterval(-0.1)) == .running)
        #expect(claimed.phase(now: bound) == .unconfirmed)
        for run in [begun, claimed] {
            #expect(run.phase(now: gone) == .idle)
            #expect(run.phase(now: t.addingTimeInterval(-60)) == .idle)
        }
    }

    @Test("A tile drawn ahead as not confirmed, tapped once the run is known not sent")
    func drawnAheadThenKnown() throws {
        let early = t.addingTimeInterval(tileRunBound + 1), now = t.addingTimeInterval(tileRunBound + 3)
        for (id, decision) in [(script, TileTapDecision.start), (plug, .used)] {
            let store = self.store()
            _ = try store.tap(id: id, turnOn: true, shown: "", now: t)
            let ahead = tileRunLook(store.runs()[id], on: false, now: now, readAt: t)
            #expect(ahead.readings == (id == script ? ["Not confirmed"] : ["No answer · Check again", "No answer · Check", "No answer"]))
            // The script's key rests 3 s from the bound (QA-270); drawn as not sent, it can be tried again at once.
            let resting = tileRunLook(store.runs()[id], on: false, now: early, readAt: t).token
            #expect(try store.tap(id: id, turnOn: true, shown: resting, now: early).decision == .used)
            #expect(tileTapDecision(shown: try token(store, id, on: false, now: early), last: store.runs()[id], now: early) == .start)
            // The switch's key only checks: the redraw says "Not sent".
            #expect(try store.tap(id: id, turnOn: true, shown: ahead.token, now: now).decision == decision)
        }
        let quick = QuickSnapshot(keys: [QuickKey(id: script, name: "Movie")], checkedAt: "")
        let run = [script: TileRun(id: script, opID: "op", turnOn: true, startedAt: t)]
        #expect(quickPanel(quick.drawing(run, at: now, readAt: t)).tiles[0].reading == "Not confirmed")
        #expect(quickPanel(quick.drawing(run, at: now)).tiles[0].reading == "Didn't run · Try again")
    }

    @Test("The claim keeps every deadline: 5 s after the read, 15 s after the tap, a clock moved back")
    func claimDeadlines() throws {
        let cases: [(read: Double, now: Double, awake: Double, claim: WidgetDispatchClaim)] = [
            (4, 9, 9, .claimed), (4, 9.1, 9.1, .late(.afterPreflight)), (15, 15.1, 1, .late(.hardCap)),
            (1, 1, 15.1, .late(.hardCap)), (-2, -2, 1, .late(.clockSkew)), (-0.5, -0.5, 1, .claimed),
        ]
        for one in cases {
            let store = self.store()
            let run = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
            #expect(try store.claimDispatch(run, preflightEnded: t.addingTimeInterval(one.read), monotonicAge: one.awake,
                                            now: t.addingTimeInterval(one.now)) == one.claim, "\(one)")
            #expect((store.runs()[script]?.sentAt != nil) == (one.claim == .claimed))
        }
    }

    @Test("Cancelled before the claim: nothing is sent, and no claim is used")
    func cancelled() async throws {
        let store = self.store(), calls = FakeCalls(), t = t
        let run = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
        let step = Task {
            await runTileStep(isCurrent: { true }, available: {
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }, claimDispatch: { try store.claimDispatch(run, preflightEnded: $0, monotonicAge: 0, now: t) },
               inTime: { true }, send: { try calls.send($0) }, now: { t })
        }
        #expect(await step.value == .notSent)
        #expect(calls.count == 0)
        #expect(store.runs()[script]?.sentAt == nil)
    }

    @Test("Cancelled once the call left: it may have run")
    func cancelledAfterSend() async throws {
        let store = self.store(), calls = FakeCalls()
        try await tap(store, script, shown: "", calls: calls, at: t, sendError: URLError(.cancelled))
        #expect(store.runs()[script]?.ending == .unconfirmed)
    }

    @Test("A replaced run can neither claim a call nor end the run that replaced it")
    func replacedRun() throws {
        let store = self.store()
        let first = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
        let now = t.addingTimeInterval(tileRunBound + 1)
        let second = try #require(try store.tap(id: script, turnOn: true, shown: token(store, script, now: now), now: now).run)
        #expect(try store.claimDispatch(first, preflightEnded: now, monotonicAge: 0, now: now) == .notCurrent)
        try store.finish(first, .done, now: now)
        #expect(store.runs()[script] == second)
        #expect(try store.claimDispatch(second, preflightEnded: now, monotonicAge: 0, now: now) == .claimed)
    }

    @Test("The record keeps the newest 200 runs, and they fit its size limit")
    func recordLimit() throws {
        let storage = MemoryStorage(), store = self.store(storage)
        for number in 0...TileRunStore.keepAtMost {
            _ = try store.tap(id: "script.a_long_script_name_\(number)", turnOn: true, shown: "", now: t.addingTimeInterval(Double(number)))
        }
        let ids = Set(store.runs().keys)
        #expect(ids.count == TileRunStore.keepAtMost)
        #expect(!ids.contains("script.a_long_script_name_0"))
        #expect(ids.contains("script.a_long_script_name_\(TileRunStore.keepAtMost)"))
        #expect(try #require(try storage.read()).count < TileRunStore.maximumBytes)
    }

    @Test("A tap that can't be recorded sends nothing and says so; it works once the record can be written")
    func unwrittenTap() async throws {
        let storage = FullStorage(), memory = TileRunMemory(), calls = FakeCalls()
        let store = TileRunStore(storage: storage, scope: "home", unwritten: memory)
        await #expect(throws: CocoaError.self) { try await tap(store, plug, shown: "", calls: calls, at: t) }
        #expect(calls.count == 0)
        let now = t.addingTimeInterval(1), tile = plugTile(store, on: false, now: now)
        #expect(tile.reading == "Not sent · Try again")
        #expect(TileRunStore(storage: storage, scope: "other", unwritten: memory).runs().isEmpty)
        storage.full = false
        try await tap(store, plug, turnOn: tile.turnOn, shown: tile.tapToken, calls: calls, at: now)
        #expect(calls.count == 1)
        #expect(store.runs()[plug]?.ending == .done)
        try await tap(store, plug, turnOn: tile.turnOn, shown: tile.tapToken, calls: calls, at: now)
        #expect(calls.count == 1)
    }

    @Test("A second tap that can't be recorded never hides the first run, or lets the script start again")
    func unwrittenDoubleTap() async throws {
        let storage = MemoryStorage(), memory = TileRunMemory(), calls = FakeCalls()
        let store = TileRunStore(storage: storage, scope: "home", unwritten: memory)
        try await tap(store, script, shown: "", calls: calls, at: t)
        let now = t.addingTimeInterval(1)
        memory.keep(TileRun(id: script, opID: "lost", turnOn: true, startedAt: now, ending: .notSent, endedAt: now), for: "home|\(script)")
        #expect(tileRunLook(store.runs()[script], on: nil, now: now).readings.first == "Running…")
        try await tap(store, script, shown: "lost|notSent", calls: calls, at: now)
        #expect(calls.count == 1)
    }

    @Test("An end that can't be recorded is still drawn")
    func unwrittenEnd() throws {
        let storage = FullStorage(); storage.full = false
        let store = self.store(storage)
        let run = try #require(try store.tap(id: script, turnOn: true, shown: "", now: t).run)
        storage.full = true
        let now = t.addingTimeInterval(1)
        #expect(throws: CocoaError.self) { try store.finish(run, .notSent, now: now) }
        #expect(tileRunLook(store.runs()[script], on: nil, now: now).readings.first == "Didn't run · Try again")
    }

    @Test("Check again works after an end that couldn't be recorded: the record that is written wins")
    func recheckAfterUnwrittenEnd() throws {
        let storage = FullStorage(); storage.full = false
        let store = self.store(storage)
        let run = try #require(try store.tap(id: plug, turnOn: true, shown: "", now: t).run)
        storage.full = true
        #expect(throws: CocoaError.self) { try store.finish(run, .unconfirmed, now: t) }
        storage.full = false
        let now = t.addingTimeInterval(1), tile = plugTile(store, on: false, now: now)
        #expect(tile.reading == "No answer · Check again")
        #expect(try store.tap(id: plug, turnOn: true, shown: tile.tapToken, now: now).decision == .recheck)
        #expect(plugTile(store, on: false, now: now).reading == "Off")
    }

    @Test("Check again that can't be recorded stays Check again: it never becomes a key that sends", arguments: [true, false])
    func unwrittenRecheck(_ failsBeforeDeciding: Bool) throws {
        let locked = LockedStorage(), full = FullStorage(); full.full = false
        let store = self.store(failsBeforeDeciding ? locked : full)
        let run = try #require(try store.tap(id: plug, turnOn: true, shown: "", now: t).run)
        try store.finish(run, .unconfirmed, now: t)
        let now = t.addingTimeInterval(1), tile = plugTile(store, on: false, now: now)
        #expect(tile.reading == "No answer · Check again")
        locked.locked = true; full.full = true
        #expect(throws: CocoaError.self) { try store.tap(id: plug, turnOn: true, shown: tile.tapToken, now: now) }
        #expect(plugTile(store, on: false, now: now).reading == "No answer · Check again")
    }

    @Test("A tap on a resting script that can't be recorded never says it didn't run (QA-270)")
    func unwrittenTapOnARestingTile() async throws {
        let storage = LockedStorage(), store = self.store(storage), calls = FakeCalls()
        storage.locked = false
        try await tap(store, script, shown: "", calls: calls, at: t, readTook: 5)
        let made = t.addingTimeInterval(7), now = made.addingTimeInterval(1.5), look = drawn(store, made: made, at: now)
        #expect(look.readings.first == "Running…")
        storage.locked = true
        #expect(throws: (any Error).self) { try store.tap(id: script, turnOn: true, shown: look.token, now: now) }
        storage.locked = false
        let after = drawn(store, made: now, at: now)
        #expect(after.readings.first == "Running…")
        #expect(try store.tap(id: script, turnOn: true, shown: after.token, now: now).run == nil)
        #expect(calls.count == 1)
    }

    @Test("A script's tap whose lock can't be taken says it didn't run")
    func unwrittenScriptTap() throws {
        let storage = LockedStorage(), store = self.store(storage)
        storage.locked = true
        #expect(throws: CocoaError.self) { try store.tap(id: script, turnOn: true, shown: "", now: t) }
        #expect(tileRunLook(store.runs()[script], on: nil, now: t).readings.first == "Didn't run · Try again")
    }

    @Test("VoiceOver keeps the tie-breaker while a script runs or is not confirmed")
    func spokenTieBreaker() {
        let keys = [QuickKey(id: script, name: "Movie"), QuickKey(id: "script.movie_2", name: "Movie")]
        func labels(_ ending: TileRun.Ending?) -> [String] {
            let run = TileRun(id: script, opID: "op", turnOn: true, startedAt: t, ending: ending, endedAt: ending == nil ? nil : t)
            return panelShownTiles(quickPanel(QuickSnapshot(keys: keys, checkedAt: "").drawing([script: run], at: t)).tiles)
                .map(\.accessibilityLabel)
        }
        let tie = quickPanel(QuickSnapshot(keys: keys, checkedAt: "")).tiles[0].tieBreaker ?? ""
        #expect(!tie.isEmpty)
        #expect(labels(nil)[0] == "Movie, \(tie), running")
        #expect(labels(.unconfirmed)[0] == "Movie, \(tie) may have run; not confirmed.")
        #expect(labels(.notSent)[0] == "Movie, Didn't run · Try again, \(tie)")
        let alone = quickPanel(QuickSnapshot(keys: [keys[0]], checkedAt: "")
            .drawing([script: TileRun(id: script, opID: "op", turnOn: true, startedAt: t)], at: t))
        #expect(alone.tiles[0].accessibilityLabel == "Movie, running")
    }

    @Test("Another account's runs, and an unreadable record, are not this widget's")
    func scopes() throws {
        let storage = MemoryStorage()
        _ = try store(storage).tap(id: script, turnOn: true, shown: "", now: t)
        #expect(store(storage, scope: "other").runs().isEmpty)
        let damaged = store(MemoryStorage(Data("nope".utf8)))
        #expect(damaged.runs().isEmpty)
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
                      tieBreaker: tie, shortReadings: ["Didn't run · Retry", "Didn't run"], showsTap: true)
        }
        #expect(tile(nil).readingLines == ["Didn't run · Try again", "Didn't run · Retry", "Didn't run"])
        #expect(tile("2").readingLines == ["Didn't run · Try again · 2", "Didn't run · Retry · 2", "Didn't run · 2", "Didn't run"],
                "the message is never given up for the tie-breaker (F-108e)")
    }
}
