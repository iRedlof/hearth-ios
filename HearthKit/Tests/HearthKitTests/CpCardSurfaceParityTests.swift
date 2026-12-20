import Foundation
import Testing
@testable import HearthKit

/// QA-73, #274 review (F-99): the Live Activity's card and the widget's, each built from its OWN
/// inputs (the Live Activity from its content, the widget from its snapshot and state), are the
/// same card for every state; their keys come from one function over structured state.
@Suite("ChargePoint unified card: one card on both surfaces")
struct CpCardSurfaceParityTests {
    static let now = CpCardModelTests.now

    static func state(_ status: String?, until: TimeInterval = 600, auto: Bool = true, snoozes: Int? = 1,
                      charging: CpCharging? = nil, signedOut: Bool = false, unknownDeadline: Bool = false) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "HBR7 - 14 P2",
                            untilMs: unknownDeadline ? 0 : Int64(now.addingTimeInterval(until).timeIntervalSince1970 * 1000))
        return CpState(signedOut: signedOut, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1, 2],
                                            bounds: cpBounds(lat: 0, lon: 0)),
                       now: nil, waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) }
                           ?? .notQueued,
                       charging: charging, autoOn: auto,
                       floors: [CpFloor(level: "P1", free: 0, total: 12), CpFloor(level: "P2", free: 1, total: 11)],
                       snoozesLeft: snoozes)
    }

    static let session = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 65, canStop: true)

    static let cantStop = "charging, can't stop here"

    /// The Live Activity's card, from its content alone.
    static func live(_ s: CpState, sessionKw: Double? = nil, autoSnoozeFailed: Bool = false) -> CpCardModel? {
        cpLiveContent(s, origin: "fixture", checkedAt: now, sessionKw: sessionKw, autoSnoozeFailed: autoSnoozeFailed).map {
            CpCardModel.live($0, account: "alex", now: now)
        }
    }

    /// The widget's card, from its snapshot and the state it was drawn from.
    static func widget(_ s: CpState, sessionKw: Double? = nil, autoSnoozeFailed: Bool = false) -> CpCardModel? {
        let snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: now)
        return CpCardModel.widget(snap, state: s, sessionKw: sessionKw, autoSnoozeFailed: autoSnoozeFailed,
                                  keyOrigin: "o", brainMode: true, now: now)
    }

    /// Everything a card shows, but for what is each surface's own (its key actions, its "Checked"
    /// time, the surface itself and the account's source).
    struct Face: Equatable {
        let rail: CpCardRail, body: CpCardBody, caption: CpCardCaption?, keys: [String], working: CpCardWorking?
        let tracker: CpTrackerState?, phase: CpLivePhase, elapsed: CpElapsedKind?, deadline: Date?, site: String
        let offerExcluded: Bool

        init(_ card: CpCardModel) {
            var rail = card.rail
            rail.account = nil
            self.rail = rail; body = card.body; caption = card.caption; working = card.working
            keys = card.keys.map { "\($0.title)|\($0.command)|\($0.style)" }
            tracker = card.tracker; phase = card.phase; elapsed = card.elapsed; deadline = card.deadline; site = card.site
            offerExcluded = card.offerExcluded
        }
    }

    static let stages: [(name: String, state: CpState, sessionKw: Double?, autoSnoozeFailed: Bool)] = [
        ("hold, Auto's snooze failed", state("PENDING_PLUG_IN"), nil, true),
        ("offer, Auto's snooze failed", state("ACCEPT_PENDING"), nil, true),
        ("in line", state("WAITING"), nil, false),
        ("pending", state("PENDING"), nil, false),
        ("blocked", state("BLOCKED"), nil, false),
        ("unknown", state("UNKNOWN"), nil, false),
        ("offer", state("ACCEPT_PENDING"), nil, false),
        ("offer, Auto off", state("ACCEPT_PENDING", auto: false), nil, false),
        ("offer, no snoozes", state("ACCEPT_PENDING", snoozes: 0), nil, false),
        ("offer, time ran out", state("ACCEPT_PENDING", until: -30), nil, false),
        ("offer, deadline unknown", state("ACCEPT_PENDING", unknownDeadline: true), nil, false),
        ("hold", state("PENDING_PLUG_IN"), nil, false),
        ("hold again", state("DIB_PENDING_PLUG_IN"), nil, false),
        ("hold, time ran out", state("PENDING_PLUG_IN", until: -30), nil, false),
        ("snoozed", state("PASS"), nil, false),
        ("snooze, time ran out", state("PASS", until: -30), nil, false),
        ("not charging", state("CHARGING_FAULT"), nil, false),
        ("not charging, time ran out", state("CHARGING_FAULT", until: -30), nil, false),
        ("unplugged", state("DIB_PLUG_OUT"), nil, false),
        ("unplugged, time ran out", state("DIB_PLUG_OUT", until: -30), nil, false),
        ("charging", state("CHARGING", charging: session), nil, false),
        (cantStop,
         state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 65, canStop: false)), nil,
         false),
        ("charging, kW only", state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: nil, energyKwh: nil, minutes: nil,
                                                                     canStop: true)), 7.2, false),
        ("charging, sign-in lapsed", state("CHARGING", charging: session, signedOut: true), nil, false),
        ("complete", state("PENDING_PLUG_OUT"), nil, false),
        ("complete, past move-by", state("PENDING_PLUG_OUT", until: -60), nil, false),
        ("overdue", state("OVER_STAYED", until: -60), nil, false),
    ]

    @Test("Each state: the widget's card is the Live Activity's, from independent inputs",
          arguments: stages.indices)
    func parity(index: Int) throws {
        let stage = Self.stages[index]
        let live = try #require(Self.live(stage.state, sessionKw: stage.sessionKw, autoSnoozeFailed: stage.autoSnoozeFailed),
                                "\(stage.name): no Live Activity card")
        let widget = try #require(Self.widget(stage.state, sessionKw: stage.sessionKw, autoSnoozeFailed: stage.autoSnoozeFailed),
                                  "\(stage.name): no widget card")
        #expect(Face(widget) == Face(live), "\(stage.name)")
    }

    // MARK: One key function (F-99)

    static func keys(_ s: CpState, sessionKw: Double? = nil) -> (live: [String], widget: [String]) {
        (Self.live(s, sessionKw: sessionKw)?.keys.map(\.title) ?? [], Self.widget(s, sessionKw: sessionKw)?.keys.map(\.title) ?? [])
    }

    @Test("Charging with the sign-in lapsed: Sign in and Open app, never Stop, on both")
    func lapsedKeys() {
        let keys = Self.keys(Self.state("CHARGING", charging: Self.session, signedOut: true))
        #expect(keys.live == ["Sign in", cpOpenAppKeyLabel])
        #expect(keys.widget == ["Sign in", cpOpenAppKeyLabel])
    }

    @Test("A session that can't be stopped here: Open app")
    func cantStopKeys() {
        let keys = Self.keys(Self.state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2,
                                                                         minutes: 65, canStop: false)))
        #expect(keys.widget == [cpOpenAppKeyLabel])
        #expect(keys.live == [cpOpenAppKeyLabel])
    }

    @Test("An offer whose deadline is unknown: Check again and Leave, on both")
    func unknownDeadlineKeys() {
        let keys = Self.keys(Self.state("ACCEPT_PENDING", unknownDeadline: true))
        #expect(keys.live == ["Check again", "Leave"])
        #expect(keys.widget == ["Check again", "Leave"])
    }

    @Test("Past its time, a fault or plug-out prompt and the move states: Open app only (F-86c)",
          arguments: [("CHARGING_FAULT", -30.0), ("DIB_PLUG_OUT", -30.0), ("PENDING_PLUG_OUT", -60.0), ("OVER_STAYED", -60.0)])
    func openAppOnly(status: String, until: TimeInterval) {
        let keys = Self.keys(Self.state(status, until: until))
        #expect(keys.live == [cpOpenAppKeyLabel], "\(status)")
        #expect(keys.widget == [cpOpenAppKeyLabel], "\(status)")
    }

    @Test("Auto's snooze failed: Snooze now leads, then Open app, on both (cpSnoozeNowFirst's order)")
    func snoozeNowFirst() {
        let hold = Self.state("PENDING_PLUG_IN")
        #expect(Self.live(hold, autoSnoozeFailed: true)?.keys.map(\.title) == ["Snooze now", cpOpenAppKeyLabel])
        #expect(Self.widget(hold, autoSnoozeFailed: true)?.keys.map(\.title) == ["Snooze now", cpOpenAppKeyLabel])
        #expect(Self.live(hold)?.keys.map(\.title) == [cpOpenAppKeyLabel, "Snooze"], "not failed: as before")
        let offer = Self.state("ACCEPT_PENDING")
        #expect(Self.live(offer, autoSnoozeFailed: true)?.keys.map(\.title) == ["Snooze now", "Accept now"])
        #expect(Self.widget(offer, autoSnoozeFailed: true)?.keys.map(\.title) == ["Snooze now", "Accept now"])
        // No snooze left: the keys stay as they are (cpSnoozeNowFirst leaves keys without a Snooze).
        let spent = Self.state("PENDING_PLUG_IN", snoozes: 0)
        #expect(Self.live(spent, autoSnoozeFailed: true)?.keys.map(\.title) == [cpOpenAppKeyLabel, "Leave"])
        #expect(Self.widget(spent, autoSnoozeFailed: true)?.keys.map(\.title) == [cpOpenAppKeyLabel, "Leave"])
        // The same order HearthCore's card gives the snapshot's keys.
        let ordered = cpSnoozeNowFirst(cpManualKeys(hold)).map(\.label)
        #expect(Self.widget(hold, autoSnoozeFailed: true)?.keys.map(\.title) == ordered)
    }

    @Test("A key's words come from the vocabulary only: an unknown command draws no key")
    func vocabularyOnly() {
        #expect(cpCardKeyTitle("frobnicate", autoOn: false) == nil)
        #expect(cpCardKeyTitle("accept", autoOn: true) == "Accept now")
        #expect(cpCardKeys(["accept", "frobnicate"], autoOn: false) { _ in .inert }.map(\.title) == ["Accept"])
    }

    // MARK: The session's power (F-99, F-98b)

    @Test("A kW-only reading: 7.2 kW now on both, from ChargePoint's reading or the brain's own")
    func kwOnly() {
        let brainRead = Self.state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: nil, energyKwh: nil, minutes: nil,
                                                                    canStop: true))
        #expect(Self.live(brainRead, sessionKw: 7.2)?.rail.note == "7.2 kW now")
        #expect(Self.widget(brainRead, sessionKw: 7.2)?.rail.note == "7.2 kW now")
        let reading = Self.state("CHARGING", charging: CpCharging(sessionId: 7, powerKw: 7.2, energyKwh: nil, minutes: nil,
                                                                  canStop: true))
        #expect(Self.live(reading)?.rail.note == "7.2 kW now")
        #expect(Self.widget(reading)?.rail.note == "7.2 kW now")
        let card = try? #require(Self.live(reading))
        #expect(card.map { CpLockAccessoryCopy(card: $0, now: Self.now).body.first } == "7.2 kW", "the Lock Screen too")
    }

    // MARK: A move state past its time (F-86b)

    @Test("Past its move-by: no clock and no By line, Now / to move / Past move-by; the Lock Screen says Complete or Overdue, never 0 min",
          arguments: ["PENDING_PLUG_OUT", "OVER_STAYED"])
    func movePastItsTime(status: String) throws {
        for card in [Self.live(Self.state(status, until: -60)), Self.widget(Self.state(status, until: -60))] {
            let card = try #require(card)
            #expect(card.rail.hero == .text("Now"), "\(status): no clock")
            #expect(card.rail.strong == ["to move"], "\(status): no By line")
            #expect(card.rail.note == "Past move-by")
            #expect(card.tracker?.marker == (status == "OVER_STAYED" ? .overdue : nil))
            let copy = CpLockAccessoryCopy(card: card, now: Self.now)
            #expect(copy.body.first == (status == "OVER_STAYED" ? "Overdue · Now" : "Complete · Now"))
            #expect(copy.sub == ["Past move-by"])
            #expect(!(copy.body + copy.sub + copy.inline + [copy.centre]).contains { $0.contains("min") || $0 == "0" })
        }
    }

    @Test("An older brain's push without doneKind, past its move-by: no past countdown, Past move-by, its own word")
    func olderBrainPastMoveBy() throws {
        var c = try #require(cpLiveContent(Self.state("OVER_STAYED", until: -60), origin: "fixture", checkedAt: Self.now))
        c.doneKind = nil
        let card = CpCardModel.live(c, account: nil, now: Self.now)
        #expect(card.rail.hero == .text("Now"))
        #expect(card.rail.note == "Past move-by")
        #expect(CpLockAccessoryCopy(card: card, now: Self.now).body.first == "\(c.word) · Now")
    }

    @Test("The widget's done kind comes from the status code (one table with HearthCore)")
    func widgetDoneKindFromStatus() throws {
        let card = try #require(Self.widget(Self.state("OVER_STAYED", until: -60)))
        #expect(card.tracker == CpTrackerState(current: .done, marker: .overdue))
        #expect(CpLiveDoneKind.of(status: "OVER_STAYED") == .overdue)
        #expect(CpLiveDoneKind.of(status: "PENDING_PLUG_OUT") == .complete)
    }

    // MARK: The Lock Screen on an older brain (no 0.3.40 fields)

    @Test("The Lock Screen's words on an older brain's content")
    func lockOnOlderBrain() throws {
        func older(_ s: CpState) throws -> CpCardModel {
            var c = try #require(cpLiveContent(s, origin: "fixture", checkedAt: Self.now))
            c.floors = nil; c.sessionKw = nil; c.sessionMinutes = nil; c.doneKind = nil; c.lineKind = nil
            c.signInLapsed = nil
            return CpCardModel.live(c, account: nil, now: Self.now)
        }
        let line = CpLockAccessoryCopy(card: try older(Self.state("WAITING")), now: Self.now)
        #expect(line.centre == "#3")
        let charging = CpLockAccessoryCopy(card: try older(Self.state("CHARGING", charging: CpCharging(
            sessionId: 7, powerKw: nil, energyKwh: 3.2, minutes: nil, canStop: true))), now: Self.now)
        #expect(charging.body == ["Charging"])
        #expect(charging.sub.first == cpLiveReadingPendingLine)
        let done = CpLockAccessoryCopy(card: try older(Self.state("PENDING_PLUG_OUT")), now: Self.now)
        #expect(done.body.first?.hasPrefix("Move by ") == true)
        #expect(done.body.first?.hasSuffix("M") == true, "AM/PM kept (F-94)")
    }

    // MARK: An excluded offer, by its flag

    @Test("An excluded offer is told by its flag, not by the warning's words")
    func excludedIsStructured() throws {
        var c = try #require(cpLiveContent(Self.state("ACCEPT_PENDING"), origin: "fixture", checkedAt: Self.now,
                                           offerExcluded: true))
        c.offerExcluded = true
        var card = CpCardModel.live(c, account: nil, now: Self.now)
        #expect(card.offerExcluded)
        card.body.warning = nil
        #expect(CpLockAccessoryCopy(card: card, now: Self.now).body == ["Letting it lapse"])
    }
}
