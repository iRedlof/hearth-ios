import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The brain's time for the Live Activity's state (`LiveRevision`, `CpLiveContent.updatedAt`) and
/// the ActivityKit `timestamp` it becomes. 2026-12-11, production 0.3.1 on a real iPhone: the
/// `liveUpdate (held)` push was stamped with the moment it was sent; the phone's own update of the
/// older state, made a moment later, carried the phone's now; ActivityKit kept the later stamp and
/// logged the push "Event is obsolete". Reproduced on the Simulator with real development pushes.
@Suite struct LiveRevisionTests {
    static let content = CpLiveContent(phase: .inLine, word: "In line", place: 3, site: "Work", autoOn: false,
                                       checkedAt: t0)

    @Test func theSameStateKeepsItsTime() {
        var revision = LiveRevision()
        let first = revision.stamp(Self.content, at: t0 + 0.7)
        #expect(first == t0, "whole seconds, as APNs' timestamp is")
        #expect(revision.stamp(Self.content, at: t0 + 90) == first)
        // The keys' origin is per phone, and the time is its own: neither is a change.
        var other = Self.content
        other.origin = "hearth-brain-v1:{}"
        other.updatedAt = t0 + 50
        #expect(revision.stamp(other, at: t0 + 120) == first)
    }

    @Test func aChangedStateIsLaterEvenWithinTheSameSecond() {
        var revision = LiveRevision()
        let first = revision.stamp(Self.content, at: t0 + 0.2)
        var autoOn = Self.content
        autoOn.autoOn = true
        let second = revision.stamp(autoOn, at: t0 + 0.6)
        #expect(second == first + 1, "strictly later: ActivityKit keeps the later of two in one second")
        let third = revision.stamp(Self.content, at: t0 + 30.4)
        #expect(third == t0 + 30)
        #expect(revision.stamp(nil, at: t0 + 30.5) == t0 + 31, "nothing shown is a state too")
    }

    /// Review of #146: a bump rounds up and leads by 2 s, so a phone's start in the same second, or a
    /// Home Assistant clock up to a second behind, is still earlier.
    @Test func aBumpRoundsUpLeadsByTwoSecondsAndKeepsTheState() {
        var revision = LiveRevision()
        let first = revision.stamp(Self.content, at: t0)
        #expect(revision.bump(at: t0 + 0.2) == t0 + 3, "ceil(now) + 2")
        #expect(revision.stamp(Self.content, at: t0 + 2) == t0 + 3, "the same state keeps the bumped time")
        #expect(revision.bump(at: t0 + 1) == t0 + 4, "never earlier than the last time + 1")
        #expect(revision.bump(at: t0 + 10) == t0 + 12)
        #expect(first == t0)
    }

    /// The phone's own start, by its clock (sent with its token): the first push is later than it,
    /// even when the phone's clock runs ahead of Home Assistant's.
    @Test func aBumpIsLaterThanThePhonesStart() {
        var revision = LiveRevision()
        _ = revision.stamp(Self.content, at: t0)
        #expect(revision.bump(at: t0, after: t0 + 10.3) == t0 + 13, "ceil(start) + 2")
        #expect(revision.bump(at: t0, after: t0 - 30) == t0 + 14, "an earlier start changes nothing")
    }

    /// Review of #150: the phone stamps its confirm steps on an activity it started in a band from
    /// `start + 1` to `start + 1.49` (`cpLiveLocalWrite`). The brain's first push to that activity is
    /// strictly later than all of it, so it is never obsolete; here the start is 40 s after the state.
    @Test func theFirstPushToAPhoneStartedActivityIsAboveEveryStepThePhoneStamped() {
        var revision = LiveRevision()
        let state = revision.stamp(Self.content, at: t0)
        for fraction in [0.0, 0.01, 0.5, 0.99] {
            var copy = revision
            let start = state + 40 + fraction
            let push = copy.bump(at: state + 41, after: start)
            let lastStep = start + 1 + 0.49
            #expect(push > lastStep, "start + \(40 + fraction): push \(push.timeIntervalSince(state)) > \(lastStep.timeIntervalSince(state))")
        }
    }

    /// After a restart the next time is later than the one kept in run.json, even one ahead of the clock.
    @Test func aRestoredTimeIsNeverReused() {
        var revision = LiveRevision()
        revision.restore(t0 + 50)
        #expect(revision.stamp(Self.content, at: t0 + 10) == t0 + 51)
        var fresh = LiveRevision()
        fresh.restore(nil)
        #expect(fresh.stamp(Self.content, at: t0 + 10) == t0 + 10)
    }
}

@Suite struct BrainLiveOrderTests {
    static func liveUpdates(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.token == PushFixtures.activity && $0.pushType == "liveactivity" }
    }

    static func timestamp(_ push: SentPush?) -> Int? { push?.aps["timestamp"] as? Int }

    /// The push's `timestamp` is the brain's time for the state, the snapshot's `phone.updatedAt`
    /// of that state: the phone's update from that answer carries the same time, never a later one.
    /// (A later reading moves the "Checked" time, which the activity draws: a later time then.)
    @Test func thePushAndTheSnapshotOfOneStateCarryOneTime() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.clock.advance(20)
        let push = try #require(await Self.liveUpdates(h).last)
        let pushed = try push.contentState()
        let updatedAt = try #require(pushed.updatedAt)
        #expect(Self.timestamp(push) == Int(updatedAt.timeIntervalSince1970))

        let snapshot = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        let body = try #require(try JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        let phone = try #require(body["phone"] as? [String: Any])
        let text = try #require(phone["updatedAt"] as? String)
        let answered = try #require(ISO8601DateFormatter().date(from: text))
        #expect(answered == updatedAt, "the same state, the same time, 20 s later")
        #expect(phone["version"] as? Int == 1, "an addition: older apps read the view as before")
    }

    /// Auto turned off changes what the activity draws without a new reading: a later time, and
    /// priority 10 (the owner sees it), so it is never ordered behind the phone's older answer.
    @Test func aChangeWithoutANewReadingIsLaterAndUrgent() async throws {
        let h = try await BrainRunPushTests.phoneRun(auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        let before = try #require(await Self.liveUpdates(h).last)
        #expect(try before.contentState().autoOn)
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        let after = try #require(await Self.liveUpdates(h).last)
        #expect(!(try after.contentState().autoOn))
        #expect(try #require(Self.timestamp(after)) > (try #require(Self.timestamp(before))))
        #expect(after.priority == "10")
    }

    /// Only the "Checked" time moving is the one update that can wait for the device (priority 5);
    /// it still carries a later time.
    @Test func aCheckedOnlyRefreshIsLowPriorityAndLater() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let first = try #require(await Self.liveUpdates(h).last)
        await h.runFor(10 * 60 + 40)
        let refresh = try #require(await Self.liveUpdates(h).last)
        #expect(refresh.priority == "5")
        #expect(try #require(Self.timestamp(refresh)) > (try #require(Self.timestamp(first))))
    }

    /// The end is later than every update before it, so ActivityKit never drops it as obsolete.
    @Test func theEndIsLaterThanTheLastUpdate() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let update = try #require(await Self.liveUpdates(h).last)
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.phoneCommand(.leave).outcome == "finished")
        let end = try #require(await Self.liveUpdates(h).last(where: { $0.event == "end" }))
        #expect(try #require(Self.timestamp(end)) > (try #require(Self.timestamp(update))))
    }

    /// A new activity was stamped by ActivityKit with the phone's clock when it started: the state
    /// it is sent first has a new brain time, later than that start, even when nothing changed.
    @Test func aNewActivityGetsANewTime() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let first = try #require(await h.pushesSent().last)
        h.clock.advance(5)
        try await h.runtime.pushes.register(PushFixtures.device(activities: [PushFixtures.otherActivity]))
        await h.runFor(31)
        let resent = try #require(await h.pushesSent().last)
        #expect(resent.token == PushFixtures.otherActivity)
        #expect(try #require(Self.timestamp(resent)) > (try #require(Self.timestamp(first))))
        #expect(try resent.contentState().updatedAt.map { Int($0.timeIntervalSince1970) } == Self.timestamp(resent))
    }

    /// The bumped time leads the push's own reading by 2 s at least (`ceil(now) + 2`).
    static func isBumped(_ push: SentPush) throws -> Bool {
        let reading = try #require(try push.contentState().checkedAt)
        return try #require(timestamp(push)) >= Int(reading.timeIntervalSince1970) + 2
    }

    /// The phone started its activity with its clock 40 s ahead of Home Assistant's, and said so
    /// with the token: the first push is later than that start.
    @Test func theFirstPushIsLaterThanThePhonesStart() async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device()])
        defer { h.cleanup() }
        let started = h.clock.now() + 40.4
        try await h.runtime.pushes.register(PushDevice(
            deviceId: PushFixtures.deviceA, environment: .production, scope: PushFixtures.scope,
            alertToken: PushFixtures.alert, pushToStartToken: PushFixtures.start, activityTokens: [PushFixtures.activity],
            registeredAt: t0, activityStartedAt: started))
        await h.runFor(31)
        let first = try #require(await Self.liveUpdates(h).first)
        #expect(try #require(Self.timestamp(first)) >= Int(started.timeIntervalSince1970.rounded(.up)) + 1)
    }

    /// The first push to an activity did not reach it (APNs 503 three times): the retry at the next
    /// reading is again a first push, with a new time (`shownTokens` is cleared with `shown`).
    @Test func aFailedFirstPushIsRetriedWithANewTime() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.apns.reply(.status(503, reason: nil), .status(503, reason: nil), .status(503, reason: nil))
        await h.runFor(31)
        let tries = await Self.liveUpdates(h).count
        #expect(tries == 3, "three tries, none taken")
        await h.runFor(31)
        let updates = await Self.liveUpdates(h)
        #expect(updates.count > tries, "tried again at the next reading")
        let retried = try #require(updates.last)
        #expect(try Self.isBumped(retried))
    }

    /// A push carrying an offer alert always has a new time: never equal to the phone's own update
    /// of the same offer, which ActivityKit could keep, swallowing the alert.
    @Test func anAlertPushHasANewTime() async throws {
        let h = try await BrainRunPushTests.phoneRun(auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let offer = try #require(await Self.liveUpdates(h).last { $0.aps["alert"] != nil })
        #expect(try Self.isBumped(offer))
    }

    /// A time ahead of the clock is kept in run.json, and a restarted brain starts after it.
    @Test func aRestartStartsAfterTheKeptTime() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let first = try #require(await Self.liveUpdates(h).first)
        let kept = try #require(await h.runtime.runRecord?.liveStampedAt)
        #expect(Int(kept.timeIntervalSince1970) == Self.timestamp(first), "the bumped first push's time")
        let again = try await h.restarted()
        await again.runtime.loadSettingsAndRun(at: again.clock.now())   // the boot's first step
        let restored = await again.runtime.liveRevision.at
        #expect(restored == kept, "restored \(String(describing: restored)), kept \(kept)")
    }
}

/// What one Live Activity push carries for content with a brain time.
@Suite struct BrainLiveTimestampSendTests {
    @Test func theTimestampIsTheStatesTimeNotTheSendTime() async throws {
        let h = try await BrainPushSendTests.ready(BrainPushSendTests.phone)
        defer { h.cleanup() }
        var content = BrainPushSendTests.inLine
        content.updatedAt = t0 - 40
        await h.center.enqueue(.liveUpdate(content, alert: nil, urgent: true), for: PushFixtures.deviceA)
        await h.center.drain()
        await h.center.enqueue(.liveEnd(content, dismissNow: true), for: PushFixtures.deviceA)
        await h.center.drain()
        let sent = h.apns.sent
        #expect(sent.count == 2)
        for push in sent {
            #expect(push.aps["timestamp"] as? Int == Int(t0.timeIntervalSince1970) - 40, "\(push.event ?? "")")
        }
        // The phone's own stale date for the same state: 30 minutes after the brain's time.
        #expect(sent[0].aps["stale-date"] as? Int == Int(t0.timeIntervalSince1970) - 40 + 30 * 60)
        #expect(try sent[0].contentState().updatedAt == t0 - 40, "the phone reads the time back from the content")
    }
}
