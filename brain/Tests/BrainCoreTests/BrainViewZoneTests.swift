import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-90: the card the brain words for a phone names its times in the account's zone (the add-on's
/// `time_zone`), as its alerts do, whatever zone the machine is in.
@Suite struct BrainViewZoneTests {
    static let tokyo = TimeZone(identifier: "Asia/Tokyo")!

    /// t0 is 9:00 AM in Los Angeles, 2:00 AM the next day in Tokyo.
    @Test func theCardsTimesAreInTheZoneGiven() throws {
        let body = StubAutoBodies.offer(now: t0, secondsLeft: 900)
        let reading = try BrainPhone.reading(statusJson: body, replies: .init(), location: BrainActionsTests.location, at: t0)
        for (zone, checked, by) in [(losAngeles, "9:00 AM", "By 9:15 AM"), (Self.tokyo, "2:00 AM", "By 2:15 AM")] {
            let view = BrainPhone.view(PhoneEvidence(reading: reading, stale: false), signedIn: true, email: nil,
                                       location: BrainActionsTests.location, autoOn: false, now: t0, timeZone: zone)
            #expect(view.display.checkedAt == checked)
            #expect(view.display.sub == by)
        }
        #expect(HearthTimeFormatter.zone == nil, "only around the brain's own words")
    }

    @Test func theAccountsCardIsInItsZone() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.sub == "By 9:15 AM" && view.display.checkedAt == "9:00 AM", "\(view.display.sub)")
    }
}
