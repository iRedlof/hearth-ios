import Foundation
import Testing

/// For suites whose tests compute for seconds on end: at least one processor core stays free of them. Swift Testing
/// starts every test at once on as many threads as the Mac has cores. On GitHub's small Macs these suites held them all
/// for over a minute, and tests that wait with a time limit got no turn (main, 2026-12-23).
/// One that waits for its turn holds no thread. Between two cards the tests also call `Task.yield()`.
/// The time Swift Testing reports for such a test includes waiting for its turn: a tiny one can say 97 s. It doesn't show
/// how long the test computes. With `within`, the time from the start of a turn to its end is measured instead, without
/// the time in `stepAside()`: a test whose cases work longer than that together fails and has to be split (main,
/// 2026-12-25). In such a suite call `stepAside()`, not `Task.yield()`: a yield lets the other tests go first, and that
/// time would count as work too.
struct TakesTurns: SuiteTrait, TestTrait, TestScoping {
    private static let turns = Turns(max(1, ProcessInfo.processInfo.activeProcessorCount - 1))

    /// How long a test may last from its start to its end, with every wait, and also how long one turn may last while it
    /// still runs: a test that never comes back is reported by that. 300 s because no healthy run lasts that long: 124 s on
    /// GitHub and 186 s on a Mac with 15 cores, the longest seen so far (chosen before the first run, 2026-12-26). The turns
    /// aren't added up for it: cases that wait side by side would each count the same wait. This is safe only while a full
    /// run stays well below 300 s; near it, a healthy test can fail.
    static let outerLimit: Duration = .seconds(300)

    @TaskLocal private static var turn: Turn?
    /// Whether the running test has a turn: the trait was really applied to it.
    static var held: Bool { turn != nil }

    /// The turns of the running test's cases, where they are measured.
    @TaskLocal private static var times: TurnTimes?
    /// Whether the running test's turns are measured: without it no limit would count.
    static var measured: Bool { times != nil }

    var limit: Duration?
    var line = TakesTurns.turns
    var clock: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    var pause: @Sendable () async -> Void = { await Task.yield() }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    var isRecursive: Bool { true }

    /// Each case of each test takes a turn of its own; a suite takes none, or it would wait for itself. Nor does a test
    /// around its cases: there their turns are only added up.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> TakesTurns? {
        testCase == nil && (limit == nil || test.isSuite) ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await addsUp(test, function) }
        await line.take()
        let turn = Turn(began: clock(), clock: clock, pause: pause), watch = watches(test)
        do { try await Self.$turn.withValue(turn) { try await function() } } catch { await ends(turn, watch); throw error }
        await ends(turn, watch)
    }

    /// Lets the other tests go first, as `Task.yield()` does. The turn is kept, so no more tests compute at once than
    /// before; only its working time stands still. For the test's own task, not for tasks it starts.
    static func stepAside() async {
        guard let turn else { return await Task.yield() }
        await turn.stepsAside()
    }

    private func ends(_ turn: Turn, _ watch: Task<Void, Never>?) async {
        let took = turn.time
        await line.giveBack()
        watch?.cancel()
        await watch?.value
        await Self.times?.add(took)
    }

    /// Reports a turn that isn't over after the outer limit while it still lasts: one that never ends is never added up.
    private func watches(_ test: Test) -> Task<Void, Never>? {
        guard limit != nil else { return nil }
        return Task {
            do { try await sleep(Self.outerLimit) } catch { return }    // cancelled: the turn is over
            Issue.record("still in its turn after \(Self.outerLimit), working or aside: \(test.displayName ?? test.name)")
        }
    }

    private func addsUp(_ test: Test, _ function: @Sendable () async throws -> Void) async throws {
        let times = TurnTimes(), began = clock()
        do { try await Self.$times.withValue(times) { try await function() } } catch { await report(times, since: began, test); throw error }
        await report(times, since: began, test)
    }

    private func report(_ times: TurnTimes, since began: ContinuousClock.Instant, _ test: Test) async {
        let lasted = began.duration(to: clock())
        guard let limit else { return }
        let all = await times.all
        print(TurnTime.line(all, lasted: lasted, test.displayName ?? test.name))
        let working = all.map(\.working).reduce(.zero, +)
        if working > limit { Issue.record("\(working) of work in its own turns, over \(limit): split this test") }
        if lasted > Self.outerLimit { Issue.record("\(lasted) from start to end, over \(Self.outerLimit)") }
    }
}

/// One turn of one case, while it runs.
private final class Turn: @unchecked Sendable {
    private let began: ContinuousClock.Instant, clock: @Sendable () -> ContinuousClock.Instant, pause: @Sendable () async -> Void
    private let lock = NSLock()
    private var aside = Duration.zero

    init(began: ContinuousClock.Instant, clock: @escaping @Sendable () -> ContinuousClock.Instant, pause: @escaping @Sendable () async -> Void) {
        self.began = began
        self.clock = clock
        self.pause = pause
    }

    func stepsAside() async {
        let left = clock()
        await pause()
        let away = left.duration(to: clock())
        lock.withLock { aside += away }
    }

    var time: TurnTime {
        let whole = began.duration(to: clock())
        return TurnTime(working: whole - lock.withLock { aside }, whole: whole)
    }
}

/// How long a turn took: the test's own work, and everything from its start to its end.
private struct TurnTime: Sendable {
    var working: Duration, whole: Duration

    static func line(_ all: [TurnTime], lasted: Duration, _ name: String) -> String {
        let working = all.map(\.working), whole = all.map(\.whole)
        return "In its own turns: \(working.reduce(.zero, +)) working, \(whole.reduce(.zero, +)) with the time aside; "
            + "longest \(working.max() ?? .zero) and \(whole.max() ?? .zero), \(all.count) cases, \(lasted) from start to end: \(name)"
    }
}

private actor TurnTimes {
    private(set) var all: [TurnTime] = []
    func add(_ time: TurnTime) { all.append(time) }
}

extension Trait where Self == TakesTurns {
    static var takesTurns: Self { Self() }
    static func takesTurns(within limit: Duration) -> Self { Self(limit: limit) }
}

/// First come, first served.
actor Turns {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = count }

    var queue: Int { waiting.count }

    func take() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func giveBack() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

@Suite("Suites that compute for long take turns")
struct TakesTurnsTests {
    private actor Count {
        private(set) var now = 0, most = 0, done = 0
        func enter() { now += 1; most = max(most, now) }
        func leave() { now -= 1; done += 1 }
    }

    @Test("Never more at once than there are turns, and every one gets its turn", arguments: [1, 2])
    func neverMoreThanTheTurns(_ turns: Int) async {
        let line = Turns(turns), count = Count()
        for _ in 0..<20 {
            Task {
                await line.take()
                await count.enter()
                for _ in 0..<5 { await Task.yield() }
                await count.leave()
                await line.giveBack()
            }
        }
        // Not awaited: a task that never gets its turn can't be cancelled either, and would hang the run instead of failing here.
        let end = ContinuousClock.now + .seconds(60)
        while await count.done < 20, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await count.most <= turns)
        #expect(await count.done == 20, "a turn was lost")
    }

    /// Moved on by hand.
    private final class HandClock: @unchecked Sendable {
        private let lock = NSLock(), start = ContinuousClock.now
        private var passed = Duration.zero
        var now: ContinuousClock.Instant { lock.withLock { start + passed } }
        func add(_ seconds: Int) { lock.withLock { passed += .seconds(seconds) } }
    }

    @Test("Within 30 s: only a test's own turns count, all its cases together, never the waiting", arguments: [
        ([1], false), ([30], false), ([31], true), ([15, 15], false), ([16, 16], true),
    ] as [([Int], Bool)])
    func ownTurnsCount(_ cases: [Int], tooLong: Bool) async throws {
        let test = try #require(Test.current), one = try #require(Test.Case.current)
        let line = Turns(1), clock = HandClock()
        let trait = TakesTurns(limit: .seconds(30), line: line, clock: { clock.now })
        @Sendable func run() async throws {
            try await trait.provideScope(for: test, testCase: nil) {
                for seconds in cases {
                    await line.take()       // someone else's turn, while this one waits 100 s
                    async let turn: Void = trait.provideScope(for: test, testCase: one) { clock.add(seconds) }
                    while await line.queue == 0 { await Task.yield() }
                    clock.add(100)
                    await line.giveBack()
                    try await turn
                }
            }
        }
        if tooLong { try await withKnownIssue { try await run() } } else { try await run() }
    }

    /// One case per list; after each piece of work it steps aside, and someone else computes for 40 s.
    @Test("Within 30 s: work before, between and after steps aside counts together, the time aside never", arguments: [
        ([[15, 15]], false), ([[16, 15]], true), ([[7, 8], [7, 8]], false), ([[8, 8], [8, 7]], true),
    ] as [([[Int]], Bool)])
    func timeAsideIsNoWork(_ cases: [[Int]], tooLong: Bool) async throws {
        let test = try #require(Test.current), one = try #require(Test.Case.current), clock = HandClock()
        let trait = TakesTurns(limit: .seconds(30), line: Turns(1), clock: { clock.now }, pause: { clock.add(40) })
        @Sendable func run() async throws {
            try await trait.provideScope(for: test, testCase: nil) {
                for pieces in cases {
                    try await trait.provideScope(for: test, testCase: one) {
                        for seconds in pieces {
                            clock.add(seconds)
                            await TakesTurns.stepAside()
                        }
                    }
                }
            }
        }
        if tooLong { try await withKnownIssue { try await run() } } else { try await run() }
    }

    @Test("A test that steps aside keeps its turn: nobody else computes in its place")
    func asideKeepsTheTurn() async throws {
        let test = try #require(Test.current), one = try #require(Test.Case.current)
        let line = Turns(1), kept = Flag()
        let trait = TakesTurns(limit: .seconds(30), line: line, pause: { if await line.queue == 1 { kept.set() } })
        await line.take()       // so that the case gets in line first, and `next` behind it
        async let turn: Void = trait.provideScope(for: test, testCase: one) {
            while await line.queue == 0 { await Task.yield() }
            await TakesTurns.stepAside()
        }
        while await line.queue == 0 { await Task.yield() }
        let next = Task { await line.take(); await line.giveBack() }
        while await line.queue < 2 { await Task.yield() }
        await line.giveBack()
        try await turn
        await next.value
        #expect(kept.isSet, "the next one was still waiting while this one was aside")
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        /// Whether it was set before.
        @discardableResult func set() -> Bool { lock.withLock { defer { value = true }; return value } }
        /// At most 60 s, so that a break here fails instead of hanging.
        func wait() async {
            let end = ContinuousClock.now + .seconds(60)
            while !isSet, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    @Test("A test that steps aside and never comes back fails while it is still away")
    func neverComesBack() async throws {
        let test = try #require(Test.current), one = try #require(Test.Case.current)
        let aside = Flag(), told = Flag(), toldInTime = Flag(), clock = HandClock()
        let trait = TakesTurns(limit: .seconds(30), line: Turns(1), clock: { clock.now },
                               pause: { aside.set(); await told.wait(); if told.isSet { toldInTime.set() } },
                               sleep: { _ in await aside.wait() })
        try await withKnownIssue {
            try await trait.provideScope(for: test, testCase: one) { await TakesTurns.stepAside() }
        } matching: { _ in told.set(); return true }
        #expect(toldInTime.isSet, "reported before it came back")
    }

    @Test("Over 5 minutes from start to end fails also if it comes back, and the watch ends with the turn", arguments: [(299, false), (300, true)])
    func outerLimit(_ aside: Int, tooLong: Bool) async throws {
        let test = try #require(Test.current), one = try #require(Test.Case.current), clock = HandClock(), stopped = Flag()
        let trait = TakesTurns(limit: .seconds(30), line: Turns(1), clock: { clock.now }, pause: { clock.add(aside) },
                               sleep: { limit in
            if limit != .seconds(300) { Issue.record("5 minutes were chosen, not \(limit)") }
            do { try await Task.sleep(for: .seconds(60)) } catch { stopped.set(); throw error }
        })
        @Sendable func run() async throws {
            try await trait.provideScope(for: test, testCase: nil) {
                try await trait.provideScope(for: test, testCase: one) {
                    clock.add(1)
                    await TakesTurns.stepAside()
                }
            }
        }
        if tooLong { try await withKnownIssue { try await run() } } else { try await run() }
        #expect(stopped.isSet, "no watch is left behind")
    }

    @Test("Cases side by side share a wait: over 5 minutes added up, under it from start to end, and that passes")
    func sharedWaitCountsOnce() async throws {
        let test = try #require(Test.current), one = try #require(Test.Case.current), clock = HandClock()
        let first = Flag(), both = Flag()
        // 200 s pass once, while both cases are aside: 400 s added up.
        let trait = TakesTurns(limit: .seconds(30), line: Turns(2), clock: { clock.now }, pause: {
            if first.set() { clock.add(200); both.set() } else { await both.wait() }
        })
        try await trait.provideScope(for: test, testCase: nil) {
            async let left: Void = trait.provideScope(for: test, testCase: one) { await TakesTurns.stepAside() }
            async let right: Void = trait.provideScope(for: test, testCase: one) { await TakesTurns.stepAside() }
            _ = try await (left, right)
        }
        #expect(both.isSet, "both were aside at once")
    }

    @Test("The log names every time: working, with the time aside, and from start to end")
    func theLogNamesBoth() {
        let times = [TurnTime(working: .seconds(2), whole: .seconds(9)), TurnTime(working: .seconds(3), whole: .seconds(4))]
        #expect(TurnTime.line(times, lasted: .seconds(10), "a test") == "In its own turns: 5.0 seconds working, 13.0 seconds with the time aside; "
            + "longest 3.0 seconds and 9.0 seconds, 2 cases, 10.0 seconds from start to end: a test")
    }

    @Test("A suite with a time limit never only yields: a yield would count as work")
    func limitedSuitesStepAside() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "TakesTurns.swift" }
        let limited = try files.map { try String(contentsOf: $0, encoding: .utf8) }.filter { $0.contains(".takesTurns(within:") }
        #expect(!limited.isEmpty)
        for text in limited { #expect(!text.contains("Task.yield()")) }
    }

    /// Forgotten on one of them, its tests hold every core of a small Mac again, and others fail by their time limit.
    @Test("Every suite that plans thousands of cards takes turns", arguments: [
        "PanelTilePlanTests", "PanelTilePlacesTests", "PanelTileCardTests", "PanelTilePlanCoreTextTests", "PanelTileDrawingTests",
        "PanelTileNamesApartTests",
    ])
    func theHeavySuitesTakeTurns(_ suite: String) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(suite + ".swift")
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        let at = try #require(lines.firstIndex { $0.hasPrefix("struct \(suite) ") })
        let line = at > 0 ? lines[at - 1] : ""
        #expect(line.hasPrefix("@Suite("), "\(suite)")
        #expect(line.hasSuffix(", .takesTurns)"), "\(suite)")
    }
}
