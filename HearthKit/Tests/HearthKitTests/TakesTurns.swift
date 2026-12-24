import Foundation
import Testing

/// For suites whose tests compute for seconds on end: at least one processor core stays free of them. Swift Testing
/// starts every test at once on as many threads as the Mac has cores. On GitHub's small Macs these suites held them all
/// for over a minute, and tests that wait with a time limit got no turn (main, 2026-12-23).
/// One that waits for its turn holds no thread. Between two cards the tests also call `Task.yield()`.
struct TakesTurns: SuiteTrait, TestTrait, TestScoping {
    private static let turns = Turns(max(1, ProcessInfo.processInfo.activeProcessorCount - 1))

    var isRecursive: Bool { true }

    /// Each case of each test takes a turn of its own; a suite takes none, or it would wait for itself.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> TakesTurns? { testCase == nil ? nil : self }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        await Self.turns.take()
        do { try await function() } catch { await Self.turns.giveBack(); throw error }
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

    init(_ count: Int) { free = count }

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
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    await line.take()
                    await count.enter()
                    for _ in 0..<5 { await Task.yield() }
                    await count.leave()
                    await line.giveBack()
                }
            }
        }
        #expect(await count.most <= turns)
        #expect(await count.done == 20)
    }
}
