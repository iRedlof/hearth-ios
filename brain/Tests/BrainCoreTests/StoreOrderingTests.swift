import Foundation
import Testing
@testable import BrainCore

/// A secret source whose next call, once armed, waits until released.
private actor SecretGate {
    private var armed = false
    private var waiter: CheckedContinuation<Void, Never>?

    var isHolding: Bool { waiter != nil }

    func arm() { armed = true }

    func secrets() async -> [String] {
        if armed {
            armed = false
            await withCheckedContinuation { waiter = $0 }
        }
        return []
    }

    func release() {
        waiter?.resume()
        waiter = nil
    }
}

@Suite struct StoreOrderingTests {
    /// The first append is stuck in the secret source while the second runs: the store still
    /// applies them in call order, so the finish is not lost.
    @Test func appendsApplyInCallOrderWhileTheSecretSourceSuspends() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let gate = SecretGate()
        let store = try await EventStore(path: dir.dbPath, timeZone: losAngeles, secrets: { await gate.secrets() })
        let id = UUID()
        let start = when("2026-12-08T09:00:00-08:00")

        await gate.arm()
        let received = Task {
            try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: start)
        }
        while !(await gate.isHolding) { await Task.yield() }
        try await store.append(.requestFinished(id: id, outcome: "finished", note: "ok"), at: start + 1)
        await gate.release()
        try await received.value

        let rows = try await store.requests(filter: nil, limit: 10)
        #expect(rows.map(\.outcome) == ["finished"])
        #expect(rows.first?.durationMs == 1000)
        #expect(try await store.totals(day: start) == RequestTotals(requests: 1, finished: 1, failed: 0, dropped: 0))
        let kinds = try dumpEventKinds(path: dir.dbPath)
        #expect(kinds == ["requestReceived", "requestFinished"])
    }

    /// Sign-in order matters too: a logout queued behind a login closes that login's session.
    @Test func signInEventsKeepCallOrder() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let gate = SecretGate()
        let store = try await EventStore(path: dir.dbPath, timeZone: losAngeles, secrets: { await gate.secrets() })
        let start = when("2026-12-08T09:00:00-08:00")

        await gate.arm()
        let login = Task { try await store.append(.login(ok: true, reason: nil), at: start) }
        while !(await gate.isHolding) { await Task.yield() }
        try await store.append(.logout(host: .map, sessionAge: 3600), at: start + 3600)
        await gate.release()
        try await login.value

        #expect(try await store.signInStats(day: start).sessions == [SessionSpanRow(start: start, end: start + 3600,
                                                                                       endReason: .signedOut)])
    }

    /// A bad event is refused to its own caller at once and never blocks the queue.
    @Test func invalidEventIsRejectedToItsOwnCaller() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let gate = SecretGate()
        let store = try await EventStore(path: dir.dbPath, timeZone: losAngeles, secrets: { await gate.secrets() })
        let at = when("2026-12-08T09:00:00-08:00")

        await gate.arm()
        let good = Task { try await store.append(.error("first"), at: at) }
        while !(await gate.isHolding) { await Task.yield() }
        await #expect(throws: EventStoreError.invalidTone("loud")) {
            try await store.append(.requestStep(id: UUID(), label: "x", detail: nil, tone: "loud"), at: at)
        }
        await gate.release()
        try await good.value

        #expect(try dumpEventKinds(path: dir.dbPath) == ["error"])
    }
}

private func dumpEventKinds(path: String) throws -> [String] {
    let kinds = try scalarStrings("SELECT kind FROM events ORDER BY id", path: path)
    return kinds
}
