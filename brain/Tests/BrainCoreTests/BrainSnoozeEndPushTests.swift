import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Two follow-ups from the final live test of 0.3.3 (hearth-sim-qa/live-e2e-0.3.3, findings 1–2).
@Suite struct BrainPushKindTests {
    /// Every widget push logged `Could not record a push event: invalidPushKind("widgets")`: the
    /// event store knew only the Live Activity and alert kinds.
    @Test func everyPushKindIsAnEventTheStoreTakes() {
        #expect(StoreVocabulary.pushKinds == Set(PushMessage.allKinds))
        #expect(PushMessage.allKinds.contains("widgets"))
    }

    @Test func aWidgetPushIsRecordedAsAPushEvent() async throws {
        let h = try await BrainPushSendTests.ready(BrainWidgetPushTests.withWidget)
        defer { h.cleanup() }
        await h.center.enqueue(.widgets, for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 1)
        #expect(!h.logs.lines.contains { $0.contains("Could not record a push event") }, "\(h.logs.lines)")
        #expect(h.logs.lines.contains { $0.contains("[INFO]") && $0.hasSuffix("Push widgets to \(PushDevice.label(PushFixtures.deviceA)): sent") })
    }
}

/// The snooze ended at 15:13 and the brain said nothing until the next offer at 15:14:15; the
/// widget showed "Snoozed · — · Time elapsed" for 1.5 min. ChargePoint went on reporting `PASS`
/// past the snooze's end. At the end the brain wakes (no ChargePoint call of its own), draws the
/// account back in line, and pushes the widgets and the Live Activity at once.
@Suite struct BrainSnoozeEndPushTests {
    static let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)

    @Test func aSnoozePastItsEndIsDrawnBackInLine() throws {
        let view = try #require(BrainPhoneViewFixture.snoozedView(endingIn: -1))
        guard case let .inLine(_, state, _, offer, _) = view.state.waitlist else { Issue.record("not in line"); return }
        #expect(state == BrainPhone.backInLineState)
        #expect(offer == nil, "no countdown to an end that has passed")
        #expect(cpLiveContent(view.state)?.phase == .inLine)
        let running = try #require(BrainPhoneViewFixture.snoozedView(endingIn: 60))
        #expect(cpLiveContent(running.state)?.phase == .snoozed, "before its end: still snoozed")
    }

    @Test func theSnoozesEndPushesTheWidgetsAndTheLiveActivityAtOnce() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.phone])
        defer { h.cleanup() }
        await h.runFor(31)
        // Snoozed for 4 min; ChargePoint goes on saying PASS after the end (as it did live).
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: h.clock.now(), secondsLeft: 240)))
        await h.runFor(31)
        let end = try #require(await h.runtime.snoozeEnd())
        #expect(try await h.pushesSent().last { $0.pushType == "liveactivity" }.map { try $0.contentState().phase }
                == .snoozed)
        let widgetsBefore = await BrainWidgetPushTests.widgetPushes(h)

        await h.runFor(end.timeIntervalSince(h.clock.now()) - 1.5)
        #expect(await BrainWidgetPushTests.widgetPushes(h) == widgetsBefore, "not before the end")
        let readsBefore = h.stub.count(.userStatus)
        // At the end (within the loop's 1-s shortest nap): the loop wakes for it, not at the next
        // read 30 s on. 0.3.23: a snooze gets no near-deadline reads, so no read lands on the end.
        await h.runFor(2.6)
        let liveUpdates = await h.pushesSent().filter { $0.token == PushFixtures.activity }
        #expect(try liveUpdates.last?.contentState().phase == .inLine, "back in line, by push")
        #expect(liveUpdates.last?.priority == "10")
        #expect(await BrainWidgetPushTests.widgetPushes(h) == widgetsBefore + 1, "the widgets at the end")
        #expect(h.stub.count(.userStatus) - readsBefore <= 1, "no ChargePoint call beyond the run's own read")
    }

    @Test func theSnoozesEndIsAWake() async throws {
        let h = try await BrainRunPushTests.phoneRun([Self.phone])
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(31)
        let end = try #require(await h.runtime.snoozeEnd())
        #expect(abs(end.timeIntervalSince(h.clock.now()) - (600 - 31)) <= 2)
        // Just before the end, the loop's next wake is the end itself, whatever the read cadence.
        await h.runFor(end.timeIntervalSince(h.clock.now()) - 3)
        let wake = await h.runtime.tick()
        #expect(wake <= end, "woken at the snooze's end (\(wake.timeIntervalSince(end)) s after it)")
    }
}

/// A snoozed phone view, for the mapping test.
enum BrainPhoneViewFixture {
    static func snoozedView(endingIn seconds: Int) -> BrainPhoneView? {
        let now = t0
        let body = StubAutoBodies.snoozed(now: now, secondsLeft: seconds)
        guard let reading = try? BrainPhone.reading(statusJson: body, replies: .init(), location: BrainActionsTests.location,
                                                   at: now) else { return nil }
        return BrainPhone.view(PhoneEvidence(reading: reading, stale: false), signedIn: true, email: "person@example.com",
                               location: BrainActionsTests.location, autoOn: false, now: now,
                               timeZone: losAngeles)
    }
}
