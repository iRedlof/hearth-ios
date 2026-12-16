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

    @Test func aRetryIsDueSoonAndGivesUpWhenThePhoneDoes() {
        #expect(ReReadRetry.every <= 10)
        #expect(ReReadRetry.giveUpAfter == CP_REREAD_RETRY_SECONDS, "one shared cap with the phone's step")
    }

    static let withWidget = PushFixtures.device(widget: PushFixtures.widget)

    /// Leaves the account in line, then a phone leave whose re-read is `reRead`.
    static func leave(_ h: RuntimeHarness, reRead: StubChargePoint.Reply) async throws -> RequestRow {
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        _ = try await h.phoneCommand(.join)
        _ = await h.pushesSent()
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting), reRead])
        return try await h.phoneCommand(.leave)
    }

    @Test func noWidgetPushCarriesTheViewFromBeforeTheCommand() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.withWidget])
        let before = await h.pushesSent().count
        h.stub.setDefault(.userStatus, .offline(.timedOut))
        _ = try await Self.leave(h, reRead: .offline(.timedOut))
        let widget = await h.pushesSent().dropFirst(before).filter { $0.token == PushFixtures.widget }
        #expect(await h.runtime.reReadRetry != nil)
        #expect(widget.isEmpty, "no push of the stale view while the re-read is owed")
        let afterJoin = await h.pushesSent().filter { $0.token == PushFixtures.widget }.count
        h.clock.advance(1)
        await h.runtime.pushWidgetsIfChanged(urgent: true)
        #expect(await h.pushesSent().filter { $0.token == PushFixtures.widget }.count == afterJoin,
                "the command's own pushes wait for the retry")
    }

    @Test func givingUpTellsTheOwnerAndPushesThat() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .offline(.timedOut))
        let row = try await Self.leave(h, reRead: .offline(.timedOut))
        await h.runFor(CP_REREAD_RETRY_SECONDS + 10)
        #expect(await h.runtime.readingAfter == nil)
        #expect(await h.runtime.correction?.requestId == row.id)
        #expect(await h.runtime.correction?.note == ReReadRetry.couldNotConfirm)
        #expect(await h.runtime.actionAlert == ReReadRetry.couldNotConfirm)
    }

    @Test func aRetryThatReadsStillChecksTheCommandTook() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        // The retry reads, and still shows the place: the leave didn't take.
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        let row = try await Self.leave(h, reRead: .offline(.timedOut))
        await h.runFor(ReReadRetry.every + 2)
        #expect(await h.runtime.readingAfter == nil)
        #expect(await h.runtime.correction?.requestId == row.id)
        #expect(await h.runtime.correction?.note == ActionNotes.didntTake(.leave))
    }

    @Test func aRefusedReReadIsNotRetried() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        let row = try await Self.leave(h, reRead: .http(429, body: "{}"))
        #expect(await h.runtime.reReadRetry == nil, "a refusal is not retried every 5 s")
        #expect(await h.runtime.readingAfter == nil)
        #expect(await h.runtime.correction?.requestId == row.id)
        #expect(await h.runtime.correction?.note == ReReadRetry.couldNotConfirm)
    }
}
