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

    @Test func prunedTextIsWipedFromDisk() async throws {
        let dir = try StoreDir()
        defer { dir.cleanup() }
        let store = try await dir.open()
        let old = when("2026-09-01T10:00:00-07:00")
        let now = when("2026-12-08T10:00:00-08:00")
        let canary = "pruned-canary-5d4c3b2a"
        let id = UUID()

        try await store.append(.error("old note \(canary)"), at: old)
        try await store.append(.requestReceived(id: id, source: "iphone", command: "signIn"), at: old)
        try await store.append(.requestStep(id: id, label: canary, detail: canary, tone: "plain"), at: old + 1)
        try await store.append(.requestFinished(id: id, outcome: "failed", note: canary), at: old + 2)
        try await store.append(.error("recent"), at: now)
        try await store.checkpoint()
        #expect(dir.rawFiles().contains { $0.text.contains(canary) })

        try await store.prune(olderThan: now - 90 * 86_400)
        try await store.checkpoint()

        for file in dir.rawFiles() {
            #expect(!file.text.contains(canary), "pruned text still on disk in \(file.name)")
        }
    }
}
