import Foundation
import Testing
@testable import BrainCore

@Suite struct StoreRetentionTests {
    @Test func lastSignInSurvivesPrune() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let now = when("2026-12-08T10:00:00-08:00")

        try await store.append(.login(ok: true, reason: nil), at: old)
        try await store.append(.login(ok: false, reason: "timed out"), at: old + 60)
        try await store.prune(olderThan: now - 90 * 86_400)

        #expect(try scalar("SELECT COUNT(*) FROM events", path: dir.dbPath) == 0)
        #expect(try await store.signInStats(day: now).lastSignIn == old)
        // Still "on or before that day": a day before the sign-in has none.
        #expect(try await store.signInStats(day: old - 86_400).lastSignIn == nil)
    }

    @Test func pruneRemovesStepsThroughTheForeignKeyCascade() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let id = UUID()

        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: old)
        try await store.append(.requestStep(id: id, label: "Started", detail: nil, tone: "plain"), at: old + 1)
        #expect(try scalar("SELECT COUNT(*) FROM request_steps", path: dir.dbPath) == 1)

        try await store.prune(olderThan: old + 86_400)

        #expect(try scalar("SELECT COUNT(*) FROM requests", path: dir.dbPath) == 0)
        #expect(try scalar("SELECT COUNT(*) FROM request_steps", path: dir.dbPath) == 0)
    }

    /// Appends rows holding `canary`, all older than the prune cutoff, plus one recent row.
    private func appendCanaryRows(_ store: EventStore, canary: String, old: Date, now: Date) async throws {
        let id = UUID()
        try await store.append(.error("old note \(canary)"), at: old)
        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: old)
        try await store.append(.requestStep(id: id, label: canary, detail: canary, tone: "plain"), at: old + 1)
        try await store.append(.requestFinished(id: id, outcome: "failed", note: canary), at: old + 2)
        try await store.append(.error("recent"), at: now)
    }

    /// The caller never checkpoints: prune does it for itself.
    @Test func prunedTextIsWipedFromDisk() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let now = when("2026-12-08T10:00:00-08:00")
        let canary = "pruned-canary-5d4c3b2a"

        try await appendCanaryRows(store, canary: canary, old: old, now: now)
        #expect(!dir.rawFiles().filter { $0.text.contains(canary) }.isEmpty)

        try await store.prune(olderThan: now - 90 * 86_400)

        let stillThere = dir.rawFiles().filter { $0.text.contains(canary) }.map(\.name)
        #expect(stillThere.isEmpty, "pruned text still on disk in \(stillThere)")
        #expect(try await store.requests(filter: nil, limit: 10).isEmpty)
    }

    /// Text already checkpointed into the main file is overwritten too (`secure_delete`).
    @Test func prunedTextIsWipedFromTheMainFile() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let now = when("2026-12-08T10:00:00-08:00")
        let canary = "pruned-canary-9e8f7a6b"

        try await appendCanaryRows(store, canary: canary, old: old, now: now)
        try await store.checkpoint()
        #expect(dir.rawFiles().filter { $0.text.contains(canary) }.map(\.name).contains("brain.sqlite"))

        try await store.prune(olderThan: now - 90 * 86_400)

        let stillThere = dir.rawFiles().filter { $0.text.contains(canary) }.map(\.name)
        #expect(stillThere.isEmpty, "pruned text still on disk in \(stillThere)")
    }
}
