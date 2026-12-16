import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// 0.3.12 (cp-confirm-live, 2026-12-15): a phone command is done as soon as ChargePoint confirms
/// it. The re-read that follows (user status, then the place in line: about 5 s on the sandbox)
/// comes after the row, and the snapshot names the request while it runs (`readingAfter`), so the
/// phone can say "Joined · finding your place…" instead of a stale card. Every phone command's end
/// pushes the widget, failures too; a widget push that is not a command's result or an offer waits
/// out a short gap after the last one, so WidgetKit's push budget is kept for what the owner waits on.
@Suite struct BrainFastDoneTests {
    static let withWidget = PushFixtures.device(widget: PushFixtures.widget)

    @Test func aJoinsRowIsFinishedBeforeItsReRead() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let seen = SeenAtReRead()
        let before = h.stub.count(.userStatus)
        let store = h.store
        let runtime = h.runtime
        await h.runtime.setAfterFinishHook { id in
            let rows = (try? await store.requests(filter: "all", limit: 500)) ?? []
            seen.keep(outcome: rows.first { $0.id == id }?.outcome, readingAfter: await runtime.readingAfter,
                      statusReads: h.stub.count(.userStatus))
        }
        let row = try await h.command(.join)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(seen.outcome == "finished", "the row is done before the re-read starts")
        #expect(seen.readingAfter == row.id, "and the snapshot says the re-read is still to come")
        #expect(seen.statusReads == before + 1, "only the preflight had read the user status by then")
        #expect(h.stub.count(.userStatus) == before + 2, "the re-read still happens, after the row")
        #expect(await h.runtime.readingAfter == nil, "and once it has, nothing is pending")
        let calls = row.steps.filter { $0.label == "ChargePoint call" }
        #expect(calls.last?.detail?.contains("join") == true, "the row's last call is the join itself")
    }

    @Test func aRefusedCommandHasNoReReadPending() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.runtime.setWatchOnly(true)
        let row = try await h.command(.join)
        #expect(row.outcome == "failed")
        #expect(await h.runtime.readingAfter == nil)
        #expect(h.stub.count(.join) == 0)
    }

    @Test func aPhoneCommandsEndPushesTheWidgetEvenWhenItFails() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.withWidget])
        try await h.runtime.setWatchOnly(true)
        let row = try await h.phoneCommand(.join)
        #expect(row.outcome == "failed")
        let widget = await h.pushesSent().filter { $0.token == PushFixtures.widget }
        #expect(widget.count == 1, "the failure reaches the widget at once")
    }

    @Test func aPhoneJoinPushesTheWidgetAtTheRowAndAgainForThePlace() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        try await h.setUpPushes([Self.withWidget])
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        #expect(try await h.phoneCommand(.join).outcome == "finished")
        let widget = await h.pushesSent().filter { $0.token == PushFixtures.widget }
        #expect(widget.count == 2, "\(widget.count): the result at once, then the place in line after the re-read: neither waits")
    }

    // MARK: - The widget push gap

    @Test func aWidgetChangeSoonAfterAnotherWaitsOutTheGap() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        #expect(await h.center.enqueueWidgets(urgent: false) == 1)
        await h.center.drain()
        #expect(h.apns.sent.count == 1)
        h.clock.advance(PushPolicy.widgetGap / 2)
        await h.center.enqueueWidgets(urgent: false)
        await h.center.drain()
        #expect(h.apns.sent.count == 1, "within the gap it waits")
        #expect(await h.center.queued.count == 1)
        h.clock.advance(PushPolicy.widgetGap / 2 + 1)
        await h.center.drain()
        #expect(h.apns.sent.count == 2, "then goes, once")
    }

    @Test func aBurstOfChangesWithinTheGapSendsOnePush() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        await h.center.enqueueWidgets(urgent: false)
        await h.center.drain()
        for _ in 0..<4 {
            h.clock.advance(1)
            await h.center.enqueueWidgets(urgent: false)
            await h.center.drain()
        }
        h.clock.advance(PushPolicy.widgetGap)
        await h.center.drain()
        #expect(h.apns.sent.count == 2, "the burst became one push")
    }

    @Test func aCommandsResultOrAnOfferNeverWaits() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        await h.center.enqueueWidgets(urgent: false)
        await h.center.drain()
        h.clock.advance(1)
        await h.center.enqueueWidgets(urgent: true)
        await h.center.drain()
        #expect(h.apns.sent.count == 2, "urgent goes inside the gap")
    }

    @Test func anUrgentPushTakesTheWaitingChangeWithIt() async throws {
        let h = try await BrainPushSendTests.ready(Self.withWidget)
        defer { h.cleanup() }
        await h.center.enqueueWidgets(urgent: false)
        await h.center.drain()
        h.clock.advance(1)
        await h.center.enqueueWidgets(urgent: false)
        await h.center.enqueueWidgets(urgent: true)
        await h.center.drain()
        #expect(h.apns.sent.count == 2)
        #expect(await h.center.queued.isEmpty, "the widget reads everything once, so the waiting one is gone")
    }

    @Test func theGapIsShortEnoughForTheWidgetToStayCurrent() {
        #expect(PushPolicy.widgetGap >= 10 && PushPolicy.widgetGap <= 30)
    }
}

/// What the hook saw between a row's end and its re-read.
final class SeenAtReRead: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: (String?, UUID?, Int) = (nil, nil, -1)

    func keep(outcome: String?, readingAfter: UUID?, statusReads: Int) {
        lock.withLock { kept = (outcome, readingAfter, statusReads) }
    }

    var outcome: String? { lock.withLock { kept.0 } }
    var readingAfter: UUID? { lock.withLock { kept.1 } }
    var statusReads: Int { lock.withLock { kept.2 } }
}
