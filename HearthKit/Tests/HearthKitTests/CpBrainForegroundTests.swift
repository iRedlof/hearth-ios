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
