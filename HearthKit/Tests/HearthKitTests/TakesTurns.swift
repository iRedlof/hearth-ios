import Foundation
import Testing

/// For suites whose tests compute for seconds on end: at least one processor core stays free of them. Swift Testing
/// starts every test at once on as many threads as the Mac has cores. On GitHub's small Macs these suites held them all
/// for over a minute, and tests that wait with a time limit got no turn (main, 2026-12-23).
/// One that waits for its turn holds no thread. Between two cards the tests also call `Task.yield()`.
/// The time Swift Testing reports for such a test includes waiting for its turn: a tiny one can say 97 s. It doesn't show
/// how long the test computes. With `within`, the time from the start of a turn to its end is measured instead: a test
/// whose cases need longer than that together fails and has to be split (main, 2026-12-25).
struct TakesTurns: SuiteTrait, TestTrait, TestScoping {
    private static let turns = Turns(max(1, ProcessInfo.processInfo.activeProcessorCount - 1))

    /// Whether the running test has a turn: the trait was really applied to it.
    @TaskLocal static var held = false

    /// The turns of the running test's cases, where they are measured.
    @TaskLocal private static var times: TurnTimes?
    /// Whether the running test's turns are measured: without it no limit would count.
    static var measured: Bool { times != nil }

    var limit: Duration?
    var line = TakesTurns.turns
    var clock: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }

    var isRecursive: Bool { true }

    /// Each case of each test takes a turn of its own; a suite takes none, or it would wait for itself. Nor does a test
    /// around its cases: there their turns are only added up.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> TakesTurns? {
        testCase == nil && (limit == nil || test.isSuite) ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard testCase != nil else { return try await addsUp(test, function) }
        await line.take()
        let began = clock()
        do { try await Self.$held.withValue(true) { try await function() } } catch { await ends(began); throw error }
        await ends(began)
    }

    private func ends(_ began: ContinuousClock.Instant) async {
        let took = began.duration(to: clock())
        await line.giveBack()
        await Self.times?.add(took)
    }

    private func addsUp(_ test: Test, _ function: @Sendable () async throws -> Void) async throws {
        let times = TurnTimes()
        do { try await Self.$times.withValue(times) { try await function() } } catch { await report(times, test); throw error }
        await report(times, test)
    }

    private func report(_ times: TurnTimes, _ test: Test) async {
        guard let limit else { return }
        let all = await times.all, sum = all.reduce(.zero, +)
        print("In its own turns: \(sum) in all, longest \(all.max() ?? .zero), \(all.count) cases: \(test.displayName ?? test.name)")
        if sum > limit { Issue.record("\(sum) in its own turns, over \(limit): split this test") }
    }
}

private actor TurnTimes {
    private(set) var all: [Duration] = []
    func add(_ time: Duration) { all.append(time) }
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
