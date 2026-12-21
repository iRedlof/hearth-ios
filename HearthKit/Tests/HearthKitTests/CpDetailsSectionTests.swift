import Foundation
import Testing
@testable import HearthKit

/// F-107 / QA-114: the ChargePoint details sheet's "Details" section lists, in this order and only
/// when present, the full error text, the vehicle, the run plan, every level, and the in-use and
/// offline counts. The widget opens nothing (F-103), so this is the one place they show.
@Suite("ChargePoint details sheet: the Details section (F-107)")
struct CpDetailsSectionTests {
    typealias F = CpBrainFixture

    static let charging = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 4.2, minutes: 40, canStop: true,
                                     vehicle: "Model Y", charger: "MG-29 P3")

    @Test func everyItemInF107sOrder() {
        let state = F.state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: true),
                            autoOn: true, charging: Self.charging)
        var display = F.iPhoneDisplay(state)
        display.stale = true
        display.sub = "Couldn't check"
        display.statusDescription = "ChargePoint didn't answer. Refresh to retry."
        let rows = cpDetailsSection(display, state: state, run: CpDetailsRun(armed: true, snoozeUsed: false))
        #expect(rows.map(\.name) == ["Source error", "Vehicle", "Run plan", "Level P2", "Level P3", "In use", "Offline"])
        #expect(rows[0].value == "ChargePoint didn't answer. Refresh to retry.", "the whole sentence, not the rail's line")
        #expect(rows[1].value == "Model Y")
        #expect(rows[2].value == "Run completed")
        #expect(rows[3].value == "3 free of 20 plugs")
        #expect(rows[4].value == "9 free of 66 plugs")
        #expect(rows[5].value == "70 plugs")
        #expect(rows[6].value == "4 plugs")
    }

    @Test func onlyThosePresent() {
        // Not charging, Auto off, nothing failed, no levels or counts: an empty section.
        let bare = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: F.location,
                           now: nil, waitlist: .notQueued, charging: nil, autoOn: false)
        #expect(cpDetailsSection(F.iPhoneDisplay(bare), state: bare, run: CpDetailsRun(armed: false)).isEmpty)
        // A blank vehicle name is not a vehicle.
        let blank = CpCharging(sessionId: 7, powerKw: nil, energyKwh: nil, minutes: nil, canStop: true, vehicle: "  ")
        let charging = F.state(.notQueued, charging: blank)
        #expect(!cpDetailsSection(F.iPhoneDisplay(charging), state: charging, run: nil).contains { $0.name == "Vehicle" })
        // No state: the drawn card's levels still list; no counts, no plan.
        let display = F.iPhoneDisplay(F.offered)
        let names = cpDetailsSection(display, state: nil, run: CpDetailsRun(armed: true)).map(\.name)
        #expect(names == display.floors.map { "Level \($0.level)" })
    }

    @Test func aFailedCardWithNoSentenceListsItsLine() {
        var display = F.iPhoneDisplay(F.offered)
        display.stale = true
        display.sub = "Couldn't check · Refresh to retry"
        display.statusDescription = nil
        let rows = cpDetailsSection(display, state: F.offered, run: nil)
        #expect(rows.first == CpDetailRow(name: "Source error", value: "Couldn't check · Refresh to retry"))
    }

    @Test func aStoppedRunSaysWhyAfterTheSourceError() {
        let rows = cpDetailsSection(F.iPhoneDisplay(F.offered), state: F.offered,
                                    run: CpDetailsRun(armed: true, snoozeUsed: false, failure: "Accept failed twice"))
        #expect(rows.first == CpDetailRow(name: "Run failure", value: "Accept failed twice"))
        #expect(rows.map(\.name).firstIndex(of: "Run plan") == 1)
    }

    /// Android's run-plan words (`cpDiscoveryRows`), for each case it has.
    @Test func theRunPlanSentence() {
        let armed = CpDetailsRun(armed: true, snoozeUsed: false)
        let offer = CpWaitlist.inLine(place: 1, state: "ACCEPT_PENDING", stations: 4, offer: F.offer(165), auto: true)
        #expect(cpRunPlanSentence(F.state(.notQueued, signedOut: true), run: armed) == "Run waiting for sign-in")
        #expect(cpRunPlanSentence(F.state(offer, needsReauth: true), run: armed) == "Run waiting for sign-in")
        #expect(cpRunPlanSentence(F.state(.notQueued, location: nil), run: armed) == "Choose location first")
        #expect(cpRunPlanSentence(F.state(offer, charging: Self.charging), run: armed) == "Run completed")
        #expect(cpRunPlanSentence(F.state(offer, snoozesLeft: 1), run: CpDetailsRun(armed: true, snoozeUsed: true))
                == "Snooze used. Next offer is kept")
        #expect(cpRunPlanSentence(F.state(offer), run: armed) == "Accept; check snoozes")
        #expect(cpRunPlanSentence(F.state(offer, snoozesLeft: 0), run: armed) == "Accept; no snoozes")
        #expect(cpRunPlanSentence(F.state(offer, snoozesLeft: 1), run: armed)
                == "Accept, snooze once for 60 min, then keep the next offer")
        #expect(cpRunPlanSentence(nil, run: armed) == nil)
    }

    /// Brain mode doesn't say whether the snooze is spent: a snoozed place (PASS) is read as spent,
    /// anything else as not.
    @Test func brainModeReadsASnoozedPlaceAsTheSnoozeSpent() {
        let brain = CpDetailsRun(armed: true)
        let snoozed = F.state(.inLine(place: nil, state: "PASS", stations: 4, offer: nil, auto: true), snoozesLeft: 0)
        #expect(cpRunPlanSentence(snoozed, run: brain) == "Snooze used. Next offer is kept")
        let waiting = F.state(.inLine(place: 3, state: "WAITING", stations: 4, offer: nil, auto: true), snoozesLeft: 1)
        #expect(cpRunPlanSentence(waiting, run: brain) == "Accept, snooze once for 60 min, then keep the next offer")
    }

    @Test func noRunPlanWhenAutoIsOff() {
        let rows = cpDetailsSection(F.iPhoneDisplay(F.offered), state: F.offered, run: CpDetailsRun(armed: false))
        #expect(!rows.contains { $0.name == "Run plan" })
        #expect(!cpDetailsSection(F.iPhoneDisplay(F.offered), state: F.offered, run: nil).contains { $0.name == "Run plan" })
    }

    /// The items moved to the Details section are listed once: never again in the first group.
    @Test func theFirstGroupNoLongerRepeatsThem() {
        let state = F.state(.notQueued, charging: Self.charging)
        var display = F.iPhoneDisplay(state)
        display.stale = true
        let names = cpDetailRows(display, state: state).map(\.name)
        for moved in ["Source error", "Vehicle", "Level P2", "Level P3", "In use", "Offline"] {
            #expect(!names.contains(moved), "\(moved) is in the Details section")
        }
        #expect(names.contains("Energy added") && names.contains("Power"))
    }

    /// QA-101 DL-DETAILS: with no card kept, brain mode never says ChargePoint isn't set up here.
    @Test func theEmptySheetSaysWhyForTheMode() {
        #expect(cpDetailsEmptyMessage(brainMode: true) == CpBrainText.notReadYet)
        #expect(cpDetailsEmptyMessage(brainMode: false) == "ChargePoint isn't set up on this iPhone yet.")
        #expect(!cpDetailsEmptyMessage(brainMode: true).contains("isn't set up"))
    }
}
