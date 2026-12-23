import Testing
@testable import HearthCore

/// A key shares the card's bottom row with another key, so its label has to fit half the row on
/// one line. "Open ChargePoint" did not: it wrapped beside "Leave".
@Suite("ChargePoint key labels")
struct CpKeyLabelTests {
    private func keys(_ phase: String, snoozes: Int? = nil) -> [CpKey] {
        cpManualKeys(CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
            location: nil, now: nil,
            waitlist: .inLine(place: nil, state: phase, stations: 2, offer: nil, auto: false),
            charging: nil, autoOn: false, snoozesLeft: snoozes))
    }

    @Test("The key that leaves for the ChargePoint app is short enough for half a row")
    func openKeyIsShort() {
        #expect(cpOpenAppKeyLabel == "Open app")
        #expect(keys("PENDING_PLUG_IN", snoozes: 0).map(\.label) == ["Open app", "Leave"])
        #expect(keys("DIB_PENDING_PLUG_IN", snoozes: 1).map(\.label) == ["Open app", "Snooze"])
        for phase in ["CHARGING", "PENDING_PLUG_OUT", "OVER_STAYED"] {
            #expect(keys(phase).map(\.label) == ["Open app"])
        }
    }

    @Test("VoiceOver still names the app the key opens")
    func openKeySpokenName() {
        #expect(cpOpenAppKeySpokenLabel == "Open the ChargePoint app")
    }

    @Test("No key that shares a row is longer than the longest one that fits")
    func sharedRowLabelsFit() {
        let phases = ["WAITING", "ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS",
                      "CHARGING_FAULT", "DIB_PLUG_OUT"]
        for phase in phases {
            for snoozes in [nil, 0, 1] as [Int?] {
                let row = keys(phase, snoozes: snoozes)
                guard row.count > 1 else { continue }
                for key in row {
                    #expect(key.label.count <= cpSharedRowKeyLabelLimit, "\(phase): \(key.label)")
                }
            }
        }
    }
}
