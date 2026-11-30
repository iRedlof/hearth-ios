import Testing
@testable import HearthKit

@Suite("Check ChargePoint now: what it says")
struct CpCheckNowSummaryTests {
    private func snapshot(big: String, unit: String = "", sub: String = "", described: String? = nil) -> CpSnapshot {
        var value = CpSnapshot(site: "Main garage", account: "driver", bigAnswer: big, unit: unit, sub: sub,
                               plugsFree: nil, autoOn: true, actionLabel: "Open")
        value.statusDescription = described
        return value
    }

    @Test("It says the answer and its unit, then the detail, as sentences")
    func answerAndDetail() {
        #expect(cpCheckNowSummary(snapshot(big: "77", unit: "plugs free")) == "77 plugs free.")
        #expect(cpCheckNowSummary(snapshot(big: "#3", unit: "in line", sub: "43 chargers")) == "#3 in line. 43 chargers.")
        #expect(cpCheckNowSummary(snapshot(big: "Sign in", sub: "Session expired")) == "Sign in. Session expired.")
    }

    @Test("A detail on two lines is read as one")
    func twoLineDetail() {
        #expect(cpCheckNowSummary(snapshot(big: "Your turn", sub: "Time\nelapsed")) == "Your turn. Time elapsed.")
    }

    @Test("A spoken description, when the card has one, is used as it is")
    func spokenDescription() {
        #expect(cpCheckNowSummary(snapshot(big: "24:34", unit: "to accept", described: "Offer for P3, 24 minutes left"))
                == "Offer for P3, 24 minutes left.")
        #expect(cpCheckNowSummary(snapshot(big: "x", described: "Held for you.")) == "Held for you.")
    }

    @Test("Nothing to say is still a sentence")
    func empty() {
        #expect(cpCheckNowSummary(snapshot(big: "", described: "  ")) == "ChargePoint has nothing to report.")
    }
}
