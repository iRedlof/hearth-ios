#if DEBUG
import Foundation
import HearthKit

/// SCRATCH (render-only). One stage of the ChargePoint journey: the ChargePoint state the brain
/// reads, plus the brain's extras (the speed line, an excluded offer, charging numbers it can't
/// get) and what the owner just did on the Live Activity. Every surface is drawn from this:
/// the Live Activity, the Home Screen widget and (in the #243 worktree) the Lock Screen widgets.
/// Every name is made up. Shared by both scratch targets, so it uses only API both commits have.
struct CpCardStageInput {
    enum LiveStep { case none, ask(String), tapAgain, working, failed, noAnswer }
    enum Feedback { case none, running, failed, timeout }

    let id: String
    let title: String
    let caption: String
    /// What the widgets show here when it is not this stage's own picture ("Same as stage 4").
    var widgetNote: String? = nil
    let state: CpState
    var portNote: CpPortNote? = nil
    var excluded = false
    /// The brain's charging extras (`phone.charging`, `chargingNumbersUnavailable`).
    var chargingKw: Double? = nil
    var moveBy: Date? = nil
    var numbersUnavailable = false
    var liveStep: LiveStep = .none
    /// The brain command running on the card (an Accept sent from the Live Activity).
    var feedback: Feedback = .none
    /// The last check failed and the card shows kept data (the widget header's amber dot, QA-73 PR 5).
    var checkFailed = false
}

enum CpCardStageInputs {
    static let site = "Harbor Garage"
    static let charger = "HBR7 - 14 P2"
    static let chargerNoLevel = "HBR7-14"
    static let email = "alex@example.com"
    static let account = "alex"
    static let portKw = 6.6
    static let scope = "render-fixture"
    /// The brain read ChargePoint this long before the drawing.
    static let readAge: TimeInterval = 120

    // MARK: States

    static func state(_ status: String?, place: Int? = 3, stations: Int = 43, untilIn: TimeInterval? = 1687,
                      charger: String = charger, charging: CpCharging? = nil, auto: Bool = true,
                      snoozes: Int? = 1, now: Date) -> CpState {
        let waitlist: CpWaitlist
        if let status {
            let offer = untilIn.map {
                CpOffer(deviceId: 1, port: 1, charger: charger,
                        untilMs: Int64(now.addingTimeInterval($0).timeIntervalSince1970 * 1000),
                        startMs: Int64(now.addingTimeInterval($0 - 1800).timeIntervalSince1970 * 1000))
            }
            waitlist = .inLine(place: place, state: status, stations: stations, offer: offer, auto: auto)
        } else {
            waitlist = .notQueued
        }
        let floors = [CpFloor(level: "P1", free: 0, total: 12), CpFloor(level: "P2", free: 0, total: 11),
                      CpFloor(level: "P3", free: 1, total: 10), CpFloor(level: "P4", free: 0, total: 10)]
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: site, address: "", deviceIds: Array(1...43).map(Int64.init),
                                            bounds: cpBounds(lat: 0, lon: 0)),
                       now: CpNow(free: 1, inUse: 40, offline: 2, stations: 43), waitlist: waitlist,
                       charging: charging, autoOn: auto, floors: floors, snoozesLeft: snoozes)
    }

    static func session(kwh: Double?, kw: Double?, minutes: Int? = 65) -> CpCharging {
        CpCharging(sessionId: 9, powerKw: kw, energyKwh: kwh, minutes: minutes, canStop: true,
                   miles: kwh == nil ? nil : 24, vehicle: "Model Y", charger: charger)
    }

    /// Hearth Brain's "Charging numbers unavailable" line (brain StaleNumbersPolicy.unavailableNote,
    /// BrainCore is not linked into the app, so its words are repeated here exactly).
    static func unavailableNote(moveBy: String?) -> CpPortNote {
        let nbsp = "\u{00A0}"
        var text = "Charging numbers unavailable from ChargePoint"
        if let moveBy { text += " · move\(nbsp)by\(nbsp)\(moveBy.replacingOccurrences(of: " ", with: nbsp))" }
        return CpPortNote(text, slowed: false)
    }

    // MARK: The stages, in journey order

    static func all(now: Date) -> [CpCardStageInput] {
        let offerFree = cpOfferPortNote(shared: true, otherPort: .available, portKw: portKw)
        let moveAt = now.addingTimeInterval(3 * 3600)
        let moveBy = HearthTimeFormatter.shortTime(moveAt)
        let offer = state("ACCEPT_PENDING", now: now)
        let ownStep = "Widget: its own question screen, drawn in place of the card, for the same tap made on the widget."
        return [
            CpCardStageInput(id: "01-joined-no-place", title: "Joined, no place yet",
                         caption: "Right after you join, before ChargePoint gives you a number. Next: your place in line.",
                         state: state("WAITING", place: nil, untilIn: nil, now: now)),
            CpCardStageInput(id: "02-in-line", title: "In line",
                         caption: "Your place and how many chargers the line covers. Next: a charger is offered to you.",
                         state: state("WAITING", untilIn: nil, now: now)),
            CpCardStageInput(id: "03-in-line-auto-off", title: "In line, Auto off",
                         caption: "Same, with Auto off: the dot is grey and you accept offers yourself.",
                         state: state("WAITING", untilIn: nil, auto: false, now: now)),
            CpCardStageInput(id: "04-offer", title: "Your turn: a charger is offered",
                         caption: "A clock counts down to accept. Tap Accept or Snooze. Next: on hold, or snoozed.",
                         state: offer, portNote: offerFree),
            CpCardStageInput(id: "05-offer-auto-off", title: "Your turn, Auto off",
                         caption: "The same offer when Auto is off: only your tap accepts it.",
                         state: state("ACCEPT_PENDING", auto: false, now: now)),
            CpCardStageInput(id: "06-offer-shared-busy", title: "Your turn, shared charger busy",
                         caption: "The other port is in use, so this charger would run at about half speed.",
                         state: offer, portNote: cpOfferPortNote(shared: true, otherPort: .inUse, portKw: portKw)),
            CpCardStageInput(id: "07-offer-no-snoozes", title: "Your turn, no snoozes left",
                         caption: "Snooze is used up, so the second key is Leave.",
                         state: state("ACCEPT_PENDING", snoozes: 0, now: now)),
            CpCardStageInput(id: "08-offer-snoozes-unknown", title: "Your turn, snoozes not known",
                         caption: "ChargePoint hasn't said how many snoozes are left, so it says “Check snoozes”.",
                         state: state("ACCEPT_PENDING", snoozes: nil, now: now)),
            CpCardStageInput(id: "09-offer-no-level", title: "Your turn, charger without a level",
                         caption: "When the charger name has no parking level, it shows the charger instead.",
                         state: state("ACCEPT_PENDING", charger: chargerNoLevel, now: now)),
            CpCardStageInput(id: "10-offer-excluded", title: "Offer for an excluded charger",
                         caption: "A charger you excluded: Auto lets it lapse, so there is no Accept.",
                         state: offer, excluded: true),
            CpCardStageInput(id: "11-accept-asks", title: "Accept tapped: it asks first",
                         caption: "The first tap opens a quick check in the card. Tap Accept again to send it.",
                         widgetNote: ownStep, state: offer, portNote: offerFree, liveStep: .ask("accept")),
            CpCardStageInput(id: "12-accept-tap-again", title: "Accept tapped too soon",
                         caption: "A second tap that came too fast: it asks you to tap again.",
                         widgetNote: ownStep, state: offer, portNote: offerFree, liveStep: .tapAgain),
            CpCardStageInput(id: "13-accepting", title: "Accepting…",
                         caption: "Your answer is on its way. Nothing to tap. Next: on hold, or a failure.",
                         widgetNote: ownStep,
                         state: offer, portNote: offerFree, liveStep: .working),
            CpCardStageInput(id: "14-accept-failed", title: "Couldn't accept",
                         caption: "The accept didn't go through. Try again or Cancel.",
                         widgetNote: ownStep,
                         state: offer, portNote: offerFree, liveStep: .failed),
            CpCardStageInput(id: "15-no-answer", title: "No answer",
                         caption: "No reply came in time. Try again or Cancel; the keys never quietly come back.",
                         widgetNote: ownStep,
                         state: offer, portNote: offerFree, liveStep: .noAnswer),
            CpCardStageInput(id: "16-snooze-asks", title: "Snooze tapped: pick a time",
                         caption: "Choose how long to snooze, or Cancel. Next: snoozed.",
                         widgetNote: ownStep, state: offer, portNote: offerFree, liveStep: .ask("snooze")),
            CpCardStageInput(id: "17-leave-asks", title: "Leave tapped: it asks first",
                         caption: "Leaving gives up your place, so it asks once more. Next: the card goes away.",
                         widgetNote: ownStep,
                         state: state("ACCEPT_PENDING", snoozes: 0, now: now), liveStep: .ask("leave")),
            CpCardStageInput(id: "18-offer-time-up", title: "Offer time ran out",
                         caption: "The clock reached 0:00 before ChargePoint moved on. Next: back in line or gone.",
                         state: state("ACCEPT_PENDING", untilIn: -30, now: now)),
            CpCardStageInput(id: "19-snoozed", title: "Snoozed",
                         caption: "Your place is kept until the time shown. Next: the offer comes back.",
                         state: state("PASS", untilIn: 600, snoozes: 0, now: now)),
            CpCardStageInput(id: "20-on-hold", title: "On hold: go plug in",
                         caption: "You accepted. Go to the level and plug in before the clock ends. Next: charging.",
                         state: state("PENDING_PLUG_IN", now: now)),
            CpCardStageInput(id: "21-not-charging", title: "Plugged in, not charging",
                         caption: "The charger reports a fault. Check the cable or open the app.",
                         state: state("CHARGING_FAULT", now: now)),
            CpCardStageInput(id: "22-unplugged", title: "Unplugged",
                         caption: "The cable came out while on hold. Plug back in before the clock ends.",
                         state: state("DIB_PLUG_OUT", now: now)),
            CpCardStageInput(id: "23-charging", title: "Charging",
                         caption: "Energy added so far, the charger, its speed and when to move. Next: complete.",
                         state: state(nil, charging: session(kwh: 7.4, kw: portKw), now: now),
                         portNote: cpChargingPortNote(kw: portKw, moveBy: moveBy, slowed: false, otherPortInUse: false),
                         chargingKw: portKw, moveBy: moveAt),
            CpCardStageInput(id: "24-charging-slowed", title: "Charging, slowed",
                         caption: "The other port started charging, so this one dropped to about half.",
                         state: state(nil, charging: session(kwh: 7.4, kw: 3.3), now: now),
                         portNote: cpChargingPortNote(kw: 3.3, moveBy: nil, slowed: true, otherPortInUse: true),
                         chargingKw: 3.3),
            CpCardStageInput(id: "25-charging-no-numbers", title: "Charging, numbers not in yet",
                         caption: "Charging has started but ChargePoint hasn't sent the energy yet.",
                         state: state(nil, charging: session(kwh: nil, kw: nil, minutes: nil), now: now)),
            CpCardStageInput(id: "26-charging-numbers-unavailable", title: "Charging, numbers unavailable",
                         caption: "Hearth Brain asked again and ChargePoint still gives no numbers, so it says so.",
                         state: state(nil, charging: session(kwh: nil, kw: nil, minutes: nil), now: now),
                         portNote: unavailableNote(moveBy: moveBy), moveBy: moveAt, numbersUnavailable: true),
            CpCardStageInput(id: "27-complete", title: "Complete: move your car",
                         caption: "Charging finished. Move the car before the clock ends. The card goes away when you do.",
                         state: state("PENDING_PLUG_OUT", now: now)),
            CpCardStageInput(id: "28-overdue", title: "Overdue",
                         caption: "Still parked after the move time. Same card, the word says Overdue.",
                         state: state("OVER_STAYED", untilIn: -60, now: now)),
        ]
    }

    // MARK: The Home Screen widget's card, as its timeline gets it in brain mode

    /// The brain's phone view (`BrainPhoneView.view`: `cpSnapshot`, then `cpApplyReadingOverlays`,
    /// Auto kept, then its excluded-offer and speed-line extras), read by the phone
    /// (`CpBrainNotice.card`) and drawn with the running command (`CpBrainCard.actionable`).
    static func homeCard(_ input: CpCardStageInput, now: Date) -> CpSnapshot {
        let checked = now.addingTimeInterval(-readAge)
        let s = input.state
        let view = brainView(input, now: now)
        let read = CpBrainReadResult(display: CpBrainNotice.card(for: view, checkedAt: checked), probe: .present,
                                     state: s, failure: nil, canStop: s.charging != nil)
        var card = CpBrainCard.actionable(read, scope: scope, feedback: feedback(input.feedback, now: now), now: now)
        if input.checkFailed { card.stale = true }
        return card
    }

    /// The brain's phone view for a stage, exactly as `homeCard` reads it: what a brain (or the
    /// tap matrix's loopback stub, `-tapMatrixExport`) sends in its snapshot's `phone`.
    static func brainView(_ input: CpCardStageInput, now: Date) -> CpBrainPhoneView {
        let checked = now.addingTimeInterval(-readAge)
        let s = input.state
        var display = cpSnapshot(s, email: email, checkedAt: HearthTimeFormatter.shortTime(checked), now: now)
        let reading = CpStoredReading(CpProviderReading(waitlist: s.waitlist, charging: s.charging, availability: s.now,
                                                        floors: s.floors, snoozesLeft: s.snoozesLeft), observedAt: checked)
        display = cpApplyReadingOverlays(display, reading: reading, failure: nil, providerActionable: true,
                                         operationPending: false, autoArmed: s.autoOn, signedIn: true, now: now)
        if s.autoOn { display.autoOn = true; display.autoControl = .stop }
        if input.excluded {
            display.keys.removeAll { $0.command == "accept" }
            display.statusLine = cpExcludedOfferLine
            display.offerExcluded = true
        }
        if let note = input.portNote { display.portNote = note }
        return CpBrainPhoneView(state: s, display: display, observedAt: checked,
                                offerExcluded: input.excluded ? true : nil)
    }

    /// The App Group record of an Accept sent from the Live Activity (`CpBrainCommandFeedbackStore`).
    static func feedback(_ kind: CpCardStageInput.Feedback, now: Date) -> CpBrainCommandFeedback? {
        let started: Date, ended: Date?, failure: String?
        switch kind {
        case .none: return nil
        case .running: started = now.addingTimeInterval(-3); ended = nil; failure = nil
        case .failed: started = now.addingTimeInterval(-12); ended = now.addingTimeInterval(-2)
            failure = CpBrainCommandText.notDone
        case .timeout: started = now.addingTimeInterval(-(CpBrainCommandFeedback.pendingFor + 10)); ended = nil; failure = nil
        }
        var json: [String: Any] = ["scope": scope, "command": "accept", "requestId": UUID().uuidString,
                                   "startedAt": started.timeIntervalSinceReferenceDate, "done": false]
        if let ended { json["endedAt"] = ended.timeIntervalSinceReferenceDate }
        if let failure { json["failure"] = failure }
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: data) else {
            fatalError("feedback record does not decode")
        }
        return record
    }
}
#endif
