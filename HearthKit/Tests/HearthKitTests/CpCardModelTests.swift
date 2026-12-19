import Foundation
import Testing
@testable import HearthKit

/// QA-73 prototype: the one ChargePoint card's rules, the same for the Live Activity and the widget.
@Suite("ChargePoint unified card")
struct CpCardModelTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func state(_ status: String?, until: TimeInterval = 1687, auto: Bool = true, snoozes: Int? = 1,
                      charger: String = "HBR7 - 14 P2", charging: CpCharging? = nil) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: charger,
                            untilMs: Int64(now.addingTimeInterval(until).timeIntervalSince1970 * 1000))
        let floors = [CpFloor(level: "P1", free: 0, total: 12), CpFloor(level: "P2", free: 1, total: 11)]
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1, 2],
                                            bounds: cpBounds(lat: 0, lon: 0)),
                       now: nil, waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) }
                           ?? .notQueued,
                       charging: charging, autoOn: auto, floors: floors, snoozesLeft: snoozes)
    }

    static func live(_ s: CpState, origin: String = "fixture") -> CpCardModel {
        CpCardModel.live(cpLiveContent(s, origin: origin, checkedAt: now)!, account: "alex", now: now)
    }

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

    @Test("The tracker: snoozed sits on In line with a clock (F-92a); overdue is Done, marked")
    func tracker() {
        #expect(Self.live(Self.state("WAITING")).tracker == CpTrackerState(current: .inLine, marker: nil))
        #expect(Self.live(Self.state("PASS", until: 600)).tracker == CpTrackerState(current: .inLine, marker: .snoozed))
        #expect(Self.live(Self.state("CHARGING_FAULT")).tracker == CpTrackerState(current: .plugIn, marker: .attention))
        #expect(Self.live(Self.state("OVER_STAYED", until: -60)).tracker == CpTrackerState(current: .done, marker: .overdue))
        #expect(Self.live(Self.state("ACCEPT_PENDING", until: -30)).tracker == CpTrackerState(current: .yourTurn, marker: .expired))
    }

    @Test("Past the offer's time: the phase word over —, what ran out, Open app and Leave (F-86, F-89)")
    func elapsedOffer() {
        let card = Self.live(Self.state("ACCEPT_PENDING", until: -30))
        #expect(card.rail.hero == .text("—"))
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
        let shown = cpLiveContent(Self.state("ACCEPT_PENDING"), origin: "fixture", checkedAt: Self.now)!
        let asked = cpLiveStepContent(shown: shown, stored: nil, step: CpLiveStep(kind: "accept", token: "t"),
                                      origin: "fixture", until: Self.now.addingTimeInterval(20))
        let card = CpCardModel.live(asked, account: nil, now: Self.now)
        #expect(card.caption?.text == "Tap Accept now again to confirm")
        #expect(card.keys.map(\.title) == ["Not yet", "Accept now"])
        #expect(card.body.kind == .hero("P2", detail: "HBR7-14"))
    }

    @Test("One working pattern: the working key alone, the rail keeps its facts")
    func working() {
        let shown = cpLiveContent(Self.state("ACCEPT_PENDING"), origin: "fixture", checkedAt: Self.now)!
        let running = cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "fixture",
                                           token: "t", until: Self.now.addingTimeInterval(20))!
        let card = CpCardModel.live(running, account: nil, now: Self.now)
        #expect(card.working?.title == "Accepting…")
        #expect(card.keys.isEmpty)
        #expect(card.rail.note == "1 snooze left")
    }

    @Test("The widget maps into the same card as the Live Activity for the same state")
    func widgetMatchesLive() {
        let s = Self.state("ACCEPT_PENDING")
        let snap = cpSnapshot(s, email: "alex@example.com", checkedAt: "7:39 AM", now: Self.now)
        let widget = CpCardModel.widget(snap, state: s, keyOrigin: "", brainMode: true, now: Self.now)!
        let live = Self.live(s)
        #expect(widget.rail.word == live.rail.word)
        #expect(widget.body == live.body)
        #expect(widget.keys.map(\.title) == live.keys.map(\.title))
        #expect(widget.tracker == live.tracker)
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
}
