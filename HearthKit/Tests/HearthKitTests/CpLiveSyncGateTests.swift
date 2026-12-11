import Foundation
import Testing
@testable import HearthKit

/// Simulator QA LA-2: on foreground two syncs ran at the same moment; both saw no activity, both
/// started one, then one was ended as a duplicate. Syncs now run one after another.
@Suite struct CpLiveSyncGateTests {
    @Test func twoConcurrentSyncsStartOnce() async {
        let gate = CpLiveSyncGate()
        let screen = LockScreen(readers: 2)
        async let first: Void = sync(through: gate, screen: screen)
        async let second: Void = sync(through: gate, screen: screen)
        _ = await (first, second)
        #expect(screen.starts == 1, "one Live Activity started, none ended as a duplicate")
    }

    @Test func aSyncThatArrivesDuringAnotherStillRunsAfterIt() async {
        let gate = CpLiveSyncGate()
        let order = Order()
        let (release, go) = AsyncStream<Void>.makeStream()
        let first = Task { await gate.run { order.add("first in"); for await _ in release { break }; order.add("first out") } }
        while order.all.isEmpty { await Task.yield() }
        let second = Task { await gate.run { order.add("second") } }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(order.all == ["first in"], "the second waits")
        go.yield(); go.finish()
        await first.value; await second.value
        #expect(order.all == ["first in", "first out", "second"], "never dropped: its read may be newer")
    }

    /// The app's sync: read what shows, wait until `screen.readers` syncs have read it (or 300 ms:
    /// a serialised sync never meets its partner), then start when nothing showed.
    private func sync(through gate: CpLiveSyncGate, screen: LockScreen) async {
        await gate.run {
            let showing = screen.showing
            await screen.readAndWait()
            if !showing { screen.start() }
        }
    }
}

private final class LockScreen: @unchecked Sendable {
    private let lock = NSLock()
    private let readers: Int
    private var count = 0
    private var arrived = 0
    init(readers: Int) { self.readers = readers }
    var showing: Bool { lock.withLock { count > 0 } }
    var starts: Int { lock.withLock { count } }
    func start() { lock.withLock { count += 1 } }
    func readAndWait() async {
        lock.withLock { arrived += 1 }
        let deadline = Date().addingTimeInterval(0.3)
        while lock.withLock({ arrived < readers }), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ step: String) { lock.withLock { list.append(step) } }
    var all: [String] { lock.withLock { list } }
}
