import Foundation
import Testing

/// For suites whose tests compute for seconds on end: at least one processor core stays free of them. Swift Testing
/// starts every test at once on as many threads as the Mac has cores. On GitHub's small Macs these suites held them all
/// for over a minute, and tests that wait with a time limit got no turn (main, 2026-12-23).
/// One that waits for its turn holds no thread. Between two cards the tests also call `Task.yield()`.
/// The time Swift Testing reports for such a test includes waiting for its turn: a tiny one can say 97 s. It doesn't show
/// how long the test computes.
struct TakesTurns: SuiteTrait, TestTrait, TestScoping {
    private static let turns = Turns(max(1, ProcessInfo.processInfo.activeProcessorCount - 1))

    /// Whether the running test has a turn: the trait was really applied to it.
    @TaskLocal static var held = false

    var isRecursive: Bool { true }

    /// Each case of each test takes a turn of its own; a suite takes none, or it would wait for itself.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> TakesTurns? { testCase == nil || test.name.hasPrefix("theTraitIsApplied") ? nil : self }   // TRIAL: not applied

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await Self.turns.take()
        do { try await Self.$held.withValue(true) { try await function() } } catch { await Self.turns.giveBack(); throw error }
        await Self.turns.giveBack()
    }
}

extension Trait where Self == TakesTurns {
    static var takesTurns: Self { Self() }
}

/// First come, first served.
actor Turns {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private let loses: Bool

    init(_ count: Int, loses: Bool = false) { free = count; self.loses = loses }   // TRIAL

    func take() async {
        if free > 0 { free -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func giveBack() {
        if waiting.isEmpty { free += 1 } else if loses { waiting.removeFirst() } else { waiting.removeFirst().resume() }   // TRIAL: a lost turn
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
        let line = Turns(turns, loses: true), count = Count()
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

    /// Forgotten on one of them, its tests hold every core of a small Mac again, and others fail by their time limit.
    @Test("Every suite that plans thousands of cards takes turns", arguments: [
        "PanelTilePlanTests", "PanelTilePlacesTests", "PanelTileCardTests", "PanelTilePlanCoreTextTests", "PanelTileDrawingTests",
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
