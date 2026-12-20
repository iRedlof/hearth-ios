import Foundation
import Testing
@testable import HearthKit

/// QA-73 / F-97: the one ChargePoint card's rules, the same for the Live Activity and the widget.
/// Ported from the prototype (`proto/qa73-unified-card` @487835e), with brain 0.3.40's structured
/// fields (`floors`, `sessionKw`, `sessionMinutes`, `doneKind`, and F-98's `lineKind`, `signInLapsed`)
/// in place of its fakes and word reads.
@Suite("ChargePoint unified card")
struct CpCardModelTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func state(_ status: String?, until: TimeInterval = 1687, auto: Bool = true, snoozes: Int? = 1,
                      charger: String = "HBR7 - 14 P2", charging: CpCharging? = nil,
                      floors: [CpFloor] = [CpFloor(level: "P1", free: 0, total: 12), CpFloor(level: "P2", free: 1, total: 11)])
        -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: charger,
                            untilMs: Int64(now.addingTimeInterval(until).timeIntervalSince1970 * 1000))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1, 2],
                                            bounds: cpBounds(lat: 0, lon: 0)),
                       now: nil, waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) }
                           ?? .notQueued,
                       charging: charging, autoOn: auto, floors: floors, snoozesLeft: snoozes)
    }

    static func content(_ s: CpState, origin: String = "fixture") -> CpLiveContent {
        cpLiveContent(s, origin: origin, checkedAt: now)!
    }

    static func live(_ s: CpState, origin: String = "fixture") -> CpCardModel {
        CpCardModel.live(content(s, origin: origin), account: "alex", now: now)
    }

    static let session = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 65, canStop: true)

    // MARK: Ported from the prototype

    @Test("Accept reads Accept now when Auto would accept later, else Accept (F-91)")
    func acceptWords() {
        #expect(Self.live(Self.state("ACCEPT_PENDING")).keys.map(\.title) == ["Accept now", "Snooze"])
        #expect(Self.live(Self.state("ACCEPT_PENDING", auto: false)).keys.map(\.title) == ["Accept", "Snooze"])
    }

    @Test("One hero: the level, else the charger")
    func hero() {
        #expect(Self.live(Self.state("ACCEPT_PENDING")).body.kind == .hero("P2", detail: "HBR7-14"))
        #expect(Self.live(Self.state("ACCEPT_PENDING", charger: "HBR7-14")).body.kind == .hero("HBR7-14", detail: nil))
    }

    @Test("QA-111: not charging and unplugged ask for an answer on Plug in until the deadline, then the hourglass",
          arguments: ["CHARGING_FAULT", "DIB_PLUG_OUT"])
    func heldNeedsAnswerThenExpires(status: String) {
        #expect(Self.live(Self.state(status)).tracker == CpTrackerState(current: .plugIn, marker: .attention))
        #expect(Self.live(Self.state(status, until: -30)).tracker == CpTrackerState(current: .plugIn, marker: .expired))
        #expect(Self.live(Self.state(status, until: -30)).tracker?.spoken == "Step 3 of 5, Plug in, time ran out")
    }

    @Test("QA-111: at the deadline itself (deadline == now) not charging and unplugged show the hourglass",
          arguments: ["CHARGING_FAULT", "DIB_PLUG_OUT"])
    func heldExpiresAtTheDeadline(status: String) {
        let card = Self.live(Self.state(status, until: 0))
        #expect(card.deadline == Self.now)
        #expect(card.tracker == CpTrackerState(current: .plugIn, marker: .expired))
    }

    @Test("The tracker: snoozed sits on In line with a clock (F-92a); overdue is Done, marked")
    func tracker() {
        #expect(Self.live(Self.state("WAITING")).tracker == CpTrackerState(current: .inLine, marker: nil))
        #expect(Self.live(Self.state("PASS", until: 600)).tracker == CpTrackerState(current: .inLine, marker: .snoozed))
        #expect(Self.live(Self.state("CHARGING_FAULT")).tracker == CpTrackerState(current: .plugIn, marker: .attention))
        #expect(Self.live(Self.state("OVER_STAYED", until: -60)).tracker == CpTrackerState(current: .done, marker: .overdue))
        #expect(Self.live(Self.state("ACCEPT_PENDING", until: -30)).tracker == CpTrackerState(current: .yourTurn, marker: .expired))
    }

    @Test("Past the offer's time: the phase word over the no-number dash, what ran out, Open app and Leave (F-86, F-89)")
    func elapsedOffer() {
        let card = Self.live(Self.state("ACCEPT_PENDING", until: -30))
        #expect(card.rail.hero == .noNumber)
        #expect(card.rail.strong.isEmpty)
        #expect(card.body.kind == .status(title: CpElapsedKind.offer.title, line: cpElapsedBodyLine))
        #expect(card.keys.map(\.title) == ["Open app", "Leave"])
    }

    @Test("Overdue: Now, to move, Past move-by, Open app only (F-86b/c)")
    func overdue() {
        let card = Self.live(Self.state("OVER_STAYED", until: -60))
        #expect(card.rail.hero == .text("Now"))
        #expect(card.rail.strong == ["to move"])
        #expect(card.rail.note == "Past move-by")
        #expect(card.keys.map(\.title) == ["Open app"])
    }

    @Test("Not charging asks: Keep charging / I'm done, to answer (F-85, F-88)")
    func notCharging() {
        let card = Self.live(Self.state("CHARGING_FAULT"))
        #expect(card.keys.map(\.title) == ["Keep charging", "I'm done"])
        #expect(card.rail.strong.first == "to answer")
        #expect(card.rail.note == "Still need to charge?")
    }

    @Test("One confirm pattern: the card stays, the row asks with Not yet first")
    func confirm() {
        let shown = Self.content(Self.state("ACCEPT_PENDING"))
        let asked = cpLiveStepContent(shown: shown, stored: nil, step: CpLiveStep(kind: "accept", token: "t"),
                                      origin: "fixture", until: Self.now.addingTimeInterval(20))
        let card = CpCardModel.live(asked, account: nil, now: Self.now)
        #expect(card.caption?.text == "Tap Accept now again to confirm")
        #expect(card.keys.map(\.title) == ["Not yet", "Accept now"])
        #expect(card.body.kind == .hero("P2", detail: "HBR7-14"))
    }

    @Test("One working pattern: the working key alone, the rail keeps its facts")
    func working() {
        let shown = Self.content(Self.state("ACCEPT_PENDING"))
        let running = cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "fixture",
                                           token: "t", until: Self.now.addingTimeInterval(20))!
        let card = CpCardModel.live(running, account: nil, now: Self.now)
        #expect(card.working?.title == "Accepting…")
        #expect(card.keys.isEmpty)
        #expect(card.rail.note == "1 snooze left")
    }

    @Test("The Lock Screen words keep AM/PM (F-94) and the snoozed marker")
    func lockCopy() {
        let snoozed = CpLockAccessoryCopy(card: Self.live(Self.state("PASS", until: 600)), now: Self.now)
        #expect(snoozed.title == "IN LINE")
        #expect(snoozed.markerSymbol == "clock")
        #expect(snoozed.body.first?.hasSuffix("M") == true)
        let overdue = CpLockAccessoryCopy(card: Self.live(Self.state("OVER_STAYED", until: -60)), now: Self.now)
        #expect(overdue.markerSymbol == "exclamationmark")
    }

    // MARK: Brain 0.3.40's structured fields (no word reads)

    /// What an accessory draws (VoiceOver's sentence reads the card's words, by design).
    static func drawn(_ copy: CpLockAccessoryCopy) -> [String] {
        [copy.title, copy.markerSymbol ?? "", copy.centre, String(copy.centreIsSymbol), copy.unit]
            + copy.body + copy.sub + copy.inline
    }

    @Test("In line with levels: the floors body, from the content's own floors")
    func floorsFromContent() {
        let card = Self.live(Self.state("WAITING"))
        #expect(card.body.kind == .floors([CpFloor(level: "P1", free: 0, total: 12), CpFloor(level: "P2", free: 1, total: 11)]))
    }

    @Test("Charging: the session's kW and length from sessionKw / sessionMinutes")
    func chargingFromSession() {
        let card = Self.live(Self.state("CHARGING", charging: Self.session))
        #expect(card.rail.sessionKw == 6.6)
        #expect(card.rail.kwhAdded == 3.2)
        #expect(card.rail.note == "6.6 kW now")
        #expect(card.body.kind == .hero("P2", detail: "HBR7-14 · 1h 05m"))
    }

    @Test("The Lock Screen's charging words come from the structured kW, never the rail's words")
    func lockChargingIsStructured() {
        var card = Self.live(Self.state("CHARGING", charging: Self.session))
        let copy = CpLockAccessoryCopy(card: card, now: Self.now)
        #expect(copy.body.first == "6.6 kW")
        #expect(copy.centre == "3.2")
        #expect(copy.unit == "kWh")
        card.rail.note = "something else entirely"
        #expect(Self.drawn(CpLockAccessoryCopy(card: card, now: Self.now)) == Self.drawn(copy),
                "the rail's words decide nothing")
    }

    @Test("The Lock Screen's place comes from the structured place, never the hero's words")
    func lockPlaceIsStructured() {
        var card = Self.live(Self.state("WAITING"))
        #expect(card.rail.place == 3)
        let copy = CpLockAccessoryCopy(card: card, now: Self.now)
        #expect(copy.centre == "#3")
        #expect(copy.centreIsSymbol == false)
        card.rail.hero = .text("not a place")
        #expect(Self.drawn(CpLockAccessoryCopy(card: card, now: Self.now)) == Self.drawn(copy),
                "the hero's words decide nothing")
    }

    @Test("Overdue is read through the typed done kind, not the status word")
    func doneKindTyped() {
        var c = Self.content(Self.state("PENDING_PLUG_OUT", until: 600))
        c.doneKind = "overdue"
        #expect(CpCardModel.live(c, account: nil, now: Self.now).tracker?.marker == .overdue)
        c.doneKind = "complete"
        #expect(CpCardModel.live(c, account: nil, now: Self.now).tracker?.marker == nil)
        c.doneKind = "somethingNew"
        #expect(CpCardModel.live(c, account: nil, now: Self.now).tracker?.marker == nil, "an unknown kind is complete")
    }

    // MARK: An older brain: the fields absent

    @Test("No floors: the chargers hero")
    func noFloorsFallsBack() {
        var c = Self.content(Self.state("WAITING"))
        c.floors = nil
        #expect(CpCardModel.live(c, account: nil, now: Self.now).body.kind == .hero("43", detail: "chargers"))
    }

    @Test("No kW: Reading pending; no minutes: the charger alone")
    func noKwFallsBack() {
        var c = Self.content(Self.state("CHARGING", charging: Self.session))
        c.sessionKw = nil
        c.sessionMinutes = nil
        let card = CpCardModel.live(c, account: nil, now: Self.now)
        #expect(card.rail.note == cpLiveReadingPendingLine)
        #expect(card.rail.sessionKw == nil)
        #expect(card.body.kind == .hero("P2", detail: "HBR7-14"))
    }

    @Test("No done kind (an older brain's push), at a realistic past move-by: no marker it can't know, no past countdown")
    func noDoneKindFallsBack() {
        var c = Self.content(Self.state("OVER_STAYED", until: -60))
        c.doneKind = nil
        let card = CpCardModel.live(c, account: nil, now: Self.now)
        #expect(card.tracker == CpTrackerState(current: .done, marker: nil), "never overdue nor complete from absence")
        #expect(card.rail.hero == .text("Now"))
        #expect(card.rail.note == "Past move-by")
    }

    // MARK: F-98: the tracker for every state iOS can produce (the same on Android)

    @Test("Waitlist pending: every circle hollow", arguments: [true, false])
    func pendingIsHollow(widget: Bool) {
        let card = Self.card(Self.state("PENDING"), widget: widget)
        #expect(card?.tracker == CpTrackerState(current: nil, marker: nil))
        #expect(card?.tracker?.spoken == "Not started")
    }

    @Test("Not joined: every circle hollow")
    func notJoinedIsHollow() {
        // No card draws not-joined yet (idle is CpBeaconView's); its tracker, when one is drawn, is hollow.
        #expect(cpTrackerNotJoined == CpTrackerState(current: nil, marker: nil))
    }

    @Test("UNKNOWN: no tracker", arguments: [true, false])
    func unknownHasNoTracker(widget: Bool) throws {
        let card = try #require(Self.card(Self.state("UNKNOWN"), widget: widget))
        #expect(card.tracker == nil)
        #expect(!card.spoken.contains("Step "))
    }

    @Test("BLOCKED: In line with the warning badge", arguments: [true, false])
    func blockedWarns(widget: Bool) {
        let card = Self.card(Self.state("BLOCKED"), widget: widget)
        #expect(card?.tracker == CpTrackerState(current: .inLine, marker: .warning))
        #expect(card?.tracker?.spoken.hasSuffix(", needs attention") == true)
    }

    @Test("Charging with the sign-in lapsed: Charging with the warning badge")
    func chargingSignInLapsedWarns() {
        var c = Self.content(Self.state("CHARGING", charging: Self.session))
        c.signInLapsed = true
        #expect(CpCardModel.live(c, account: nil, now: Self.now).tracker == CpTrackerState(current: .charging, marker: .warning))
        c.signInLapsed = nil
        #expect(CpCardModel.live(c, account: nil, now: Self.now).tracker == CpTrackerState(current: .charging, marker: nil))
    }

    @Test("The widget: charging with the sign-in lapsed shows Charging with the warning badge")
    func widgetLapsedWarns() throws {
        let s = CpCardSurfaceParityTests.state("CHARGING", charging: Self.session, signedOut: true)
        let card = try #require(Self.card(s, widget: true))
        #expect(card.tracker == CpTrackerState(current: .charging, marker: .warning))
    }

    @Test("The line kind is typed: absent or unknown is plain In line")
    func lineKindTyped() {
        var c = Self.content(Self.state("WAITING"))
        #expect(c.lineKind == nil)
        c.lineKind = "somethingNew"
        #expect(CpCardModel.live(c, account: nil, now: Self.now).tracker == CpTrackerState(current: .inLine, marker: nil))
    }

    static func card(_ s: CpState, widget: Bool) -> CpCardModel? {
        guard widget else { return cpLiveContent(s, origin: "fixture", checkedAt: now).map {
            CpCardModel.live($0, account: nil, now: now) } }
        let snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: now)
        return CpCardModel.widget(snap, state: s, sessionKw: nil, autoSnoozeFailed: false, keyOrigin: "", brainMode: true, now: now)
    }

    // MARK: Structure, not words

    @Test("A step with no answer is told by its kind, not its title")
    func noAnswerIsStructured() throws {
        let shown = Self.content(Self.state("ACCEPT_PENDING"))
        var unanswered = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept",
                                                           origin: "fixture", token: "t",
                                                           until: Self.now.addingTimeInterval(20)))
        unanswered.pendingStep = cpLiveNoAnswerStep(try #require(unanswered.pendingStep))
        let card = CpCardModel.live(unanswered, account: nil, now: Self.now)
        #expect(card.caption?.text == cpCardNoAnswerCaption)
        #expect(card.keys.first?.title == cpCardNotYet)
    }

    @Test("Charging before a reading: the no-number dash, and VoiceOver skips it")
    func chargingDash() {
        let card = Self.live(Self.state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: nil, energyKwh: nil,
                                                                         minutes: nil, canStop: true)))
        #expect(card.rail.hero == .noNumber)
        #expect(!card.spoken.contains("—"))
    }
}
