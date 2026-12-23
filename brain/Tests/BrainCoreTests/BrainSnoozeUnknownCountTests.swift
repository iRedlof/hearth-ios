import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// QA-104 (F-105 Q5, brain 0.3.42): the card's second key on an offer or hold whose snooze count
/// ChargePoint left out is Snooze, so the brain's fresh-read check (`cpPermits` after the
/// preflight's own snooze-detail read) lets that snooze go: an unknown count snoozes, only an
/// explicit 0 refuses (the 0.2.11 rule). ChargePoint has the last word, and a snooze it refuses is
/// a plain refusal: the row fails with ChargePoint's note, nothing is retried, and the view is
/// read again.
@Suite struct BrainSnoozeUnknownCountTests {
    enum Phase: String, CaseIterable, Sendable { case offer, held }

    private static func status(_ phase: Phase, _ h: RuntimeHarness) -> String {
        switch phase {
        case .offer: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)
        case .held: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)
        }
    }

    private func ownerSnooze(_ phase: Phase, detail: String, snooze: StubChargePoint.Reply? = nil)
        async throws -> (RuntimeHarness, RequestRow) {
        let h = try await RuntimeHarness.auto(run: false)
        h.stub.setDefault(.snoozeDetail, .http(200, body: detail))
        if let snooze { h.stub.setDefault(.snooze, snooze) }
        h.stub.setDefault(.userStatus, .http(200, body: Self.status(phase, h)))
        return (h, try await h.command(.snooze, minutes: 15))
    }

    @Test(arguments: Phase.allCases)
    func theOwnersSnoozeOnAnUnknownCountIsSent(phase: Phase) async throws {
        let (h, row) = try await ownerSnooze(phase, detail: BrainHoldSnoozeCountTests.noCount)
        defer { h.cleanup() }
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.snooze) == 1)
        let made = h.stub.requests.map(\.kind)
        let snoozeAt = try #require(made.firstIndex(of: .snooze))
        #expect(made[snoozeAt - 1] == .snoozeDetail, "the count is read fresh right before the snooze")
    }

    @Test(arguments: Phase.allCases)
    func aSnoozeChargePointRefusesOnAnUnknownCountFailsGracefully(phase: Phase) async throws {
        let (h, row) = try await ownerSnooze(phase, detail: BrainHoldSnoozeCountTests.noCount,
                                             snooze: .http(200, body: StubActionBodies.declined))
        defer { h.cleanup() }
        #expect(row.outcome == "failed")
        #expect(row.note == CP_REFUSED, "ChargePoint's refusal, never an unknown outcome")
        #expect(h.stub.count(.snooze) == 1, "sent once, never retried")
        let made = h.stub.requests.map(\.kind)
        let snoozeAt = try #require(made.firstIndex(of: .snooze))
        #expect(made[(snoozeAt + 1)...].contains(.userStatus), "the view is read again after the refusal")
    }

    @Test(arguments: Phase.allCases)
    func anExplicitZeroIsStillRefusedBeforeAnythingIsSent(phase: Phase) async throws {
        let (h, row) = try await ownerSnooze(phase, detail: StubActionBodies.snoozeDetail(left: 0))
        defer { h.cleanup() }
        #expect(row.outcome == "failed")
        #expect(row.note == "The offer was no longer open, or no snoozes are left")
        #expect(h.stub.count(.snooze) == 0)
    }

    /// Auto's own snooze of a hold whose replies never say the count goes the same way (one rule):
    /// sent at the deadline − 2 min; refused by ChargePoint, the hold is the owner's: Drive now, once.
    @Test func autosSnoozeOfAnUncountedHoldThatChargePointRefusesSaysDriveNowOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun(auto: true)
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: BrainHoldSnoozeCountTests.noCount))
        h.stub.setDefault(.snooze, .http(200, body: StubActionBodies.declined))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(700)

        #expect(h.stub.count(.snooze) == 1, "tried once, never again")
        let titles = await h.pushesSent().compactMap { ($0.aps["alert"] as? [String: Any])?["title"] as? String }
        #expect(titles.filter { $0.contains("Drive now") }.count == 1, "Drive now, once: \(titles)")
        #expect(!titles.contains("Couldn't do it — your turn"), "\(titles)")
    }
}
