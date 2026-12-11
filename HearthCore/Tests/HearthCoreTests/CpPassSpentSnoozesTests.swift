import Foundation
import Testing
@testable import HearthCore

/// Snoozed (`PASS`), ChargePoint gives no snooze count (its detail is read only for an offer or a
/// hold). Once the run knows its one pass is spent the card says 0, as Android's card does
/// (`cpCardSnoozes`: "once Hearth knows the pass is spent the card offers none"), never "Unknown".
@Suite struct CpPassSpentSnoozesTests {
    static func state(_ phase: String, snoozes: Int? = nil, passSpent: Bool) -> CpState {
        let reading = CpProviderReading(waitlist: .inLine(place: 2, state: phase, stations: 2, offer: nil, auto: false),
                                        snoozesLeft: snoozes)
        return cpViewState(reading: reading, signedIn: true, hasCredential: true, expired: false, joinExpired: false,
                           location: nil, autoOn: false, passSpent: passSpent)
    }

    @Test func aSnoozedRunWhosePassIsSpentHasNoSnoozesLeft() {
        #expect(Self.state("PASS", passSpent: true).snoozesLeft == 0)
    }

    @Test func snoozedWithNoRunThatSpentThePassStaysUnknown() {
        #expect(Self.state("PASS", passSpent: false).snoozesLeft == nil)
    }

    @Test func offersAndHoldsKeepChargePointsOwnCount() {
        #expect(Self.state("PENDING_PLUG_IN", snoozes: 1, passSpent: true).snoozesLeft == 1)
        #expect(Self.state("ACCEPT_PENDING", snoozes: nil, passSpent: true).snoozesLeft == nil)
        #expect(Self.state("WAITING", passSpent: true).snoozesLeft == nil)
    }
}
