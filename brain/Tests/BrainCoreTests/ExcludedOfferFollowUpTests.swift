import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Follow-ups for 0.3.7 from the Android review of the charger exclusion (0.3.6, #165): an
/// excluded offer gets its one note and nothing that invites Accept, and its note is told once
/// per offer and charger whatever its deadline does.
@Suite struct ExcludedOfferFollowUpTests {
    static let excluded: Int64 = 16_235_001

    static func excludedRun() async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto()
        var settings = await h.runtime.settings
        settings.excludedChargers = [Self.excluded]
        try await h.runtime.saveSettings(settings)
        return h
    }

    static func titles(_ h: RuntimeHarness) -> [String] {
        h.logs.lines.filter { $0.contains("Auto alert:") }
    }

    /// (1) The excluded offer lapses into a pass: only its "not accepted" note, never also
    /// "Offer missed … uses your one snooze" (`trackLine`'s `.missed`).
    @Test func anExcludedOfferThatLapsesIsNotAlsoAMissedOffer() async throws {
        let h = try await Self.excludedRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 60,
                                                                             deviceId: Self.excluded)))
        await h.runFor(90)
        // ChargePoint's own timeout pass, begun after the offer ran out: a miss for any other offer.
        h.stub.setDefault(.userStatus, .http(200, body: BrainLineTrackTests.pass(now: h.clock.now(), lengthS: 1800)))
        await h.runFor(60)
        #expect(h.logs.lines.contains { $0.contains("MissedOffer: deadline passed unanswered") }, "the lapse was seen")
        let alerts = Self.titles(h)
        #expect(alerts.filter { $0.contains("(excluded): not accepted") }.count == 1, "\(alerts)")
        #expect(!alerts.contains { $0.contains("Offer missed") }, "\(alerts)")
    }

    // An offer that was not excluded and ran out is still told: BrainLineTrackTests'
    // `anOfferMissedBetweenReadingsIsToldOnce`, unchanged.

    /// (3) ChargePoint moves the deadline of the same offer: still one note.
    @Test func theNoteIsOncePerOfferAndChargerWhateverItsDeadline() async throws {
        let h = try await Self.excludedRun()
        defer { h.cleanup() }
        let now = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: now, secondsLeft: 600,
                                                                             deviceId: Self.excluded)))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: now, secondsLeft: 900,
                                                                             deviceId: Self.excluded)))
        await h.runFor(61)
        #expect(h.logs.lines.contains { $0.contains("Run waitlist: ACCEPT_PENDING") })
        #expect(Self.titles(h).filter { $0.contains("(excluded): not accepted") }.count == 1, "\(Self.titles(h))")
    }

    /// (2) The phone view, the Live Activity and the alert's phone view never invite Accept for an
    /// excluded offer: `offerExcluded`, "Excluded charger · letting it lapse", no Accept key.
    @Test func anExcludedOfferIsDrawnLettingItLapse() async throws {
        let phone = PushFixtures.device(activities: [PushFixtures.activity])
        let h = try await BrainRunPushTests.phoneRun([phone], auto: true)
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.excludedChargers = [Self.excluded]
        try await h.runtime.saveSettings(settings)
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: Self.excluded)))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 0)

        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.offerExcluded)
        #expect(!view.display.keys.contains { $0.command == "accept" })
        #expect(view.display.statusLine == cpExcludedOfferLine)
        #expect(view.display.offerExcluded == true)

        let snapshot = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        let body = try #require(try JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        let phoneJSON = try #require(body["phone"] as? [String: Any])
        #expect(phoneJSON["offerExcluded"] as? Bool == true)

        let live = try #require(await h.pushesSent().last { $0.pushType == "liveactivity" })
        let content = try live.contentState()
        #expect(content.phase == .offer)
        #expect(content.offerExcluded == true)
        #expect(content.word == CP_LIVE_EXCLUDED_WORD)
        #expect(!content.keys.contains { $0.command == "accept" })
        #expect(content.unitLine == cpExcludedLapseUnit)
    }

    /// An offer at a charger that is not excluded is drawn as before, with no flag on the wire.
    @Test func anOrdinaryOfferCarriesNoFlag() async throws {
        let h = try await BrainRunPushTests.phoneRun(auto: true)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(!view.offerExcluded)
        let snapshot = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        let body = try #require(try JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
        #expect((body["phone"] as? [String: Any])?["offerExcluded"] == nil)
    }
}
