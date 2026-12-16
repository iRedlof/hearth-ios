import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// 0.3.14 (Android found it live, 2026-12-16): ChargePoint confirmed a leave, its re-read timed
/// out, and the card closed onto the STALE "In line" view. The brain now keeps naming the request
/// (`readingAfter`) while the re-read is owed, retries it from its loop, and only then lets the view
/// and the widget go back to normal, so no phone ever closes onto the state from before the command.
@Suite struct BrainReReadRetryTests {
    @Test func aFailedReReadKeepsTheRequestNamedAndIsRetried() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        _ = try await h.command(.join)
        // The leave's preflight sees the place; its re-read fails (a timeout).
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting), .offline(.timedOut)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let row = try await h.command(.leave)
        #expect(row.outcome == "finished")
        #expect(await h.runtime.readingAfter == row.id, "the re-read is still owed: the phone keeps the step")
        await h.runFor(31)
        #expect(await h.runtime.readingAfter == nil, "the loop's retry read it")
        #expect(await h.runtime.spot == nil, "out of line, as the leave left it")
    }

    @Test func aRetryIsDueSoon() {
        #expect(ReReadRetry.every <= 10)
        #expect(ReReadRetry.giveUpAfter >= 60)
    }
}
