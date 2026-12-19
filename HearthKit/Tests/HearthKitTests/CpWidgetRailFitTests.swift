import Foundation
import XCTest
@testable import HearthKit

/// QA-65 (F-86): the ChargePoint medium widget never cuts a line with "…", and an elapsed offer,
/// hold or snooze says so in its body instead of leaving it empty.
final class CpWidgetRailFitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Short whole forms (QA-34 / F-82 pattern)

    func testADotSeparatedLineDropsItsTrailingParts() {
        XCTAssertEqual(cpRailLineForms(cpExcludedOfferLine), ["Excluded charger · letting it lapse", "Excluded charger"])
        XCTAssertEqual(cpRailLineForms("A · B · C"), ["A · B · C", "A · B", "A"])
    }

    func testADashLineKeepsItsAction() {
        XCTAssertEqual(cpRailLineForms(CpBrainCommandText.notDone),
                       [CpBrainCommandText.notDone, "Check the ChargePoint app"])
        XCTAssertEqual(cpRailLineForms(CpBrainCommandText.timeout),
                       [CpBrainCommandText.timeout, "Check the ChargePoint app"])
    }

    func testAPlainLineIsItsOnlyForm() {
        XCTAssertEqual(cpRailLineForms("1 snooze left"), ["1 snooze left"])
    }

    func testTheFirstFormThatFitsIsDrawn() {
        let fits = { (form: String) in form.count <= 16 }
        XCTAssertEqual(cpRailLineFit(cpExcludedOfferLine, fits: fits), "Excluded charger")
        XCTAssertEqual(cpRailLineFit("1 snooze left", fits: fits), "1 snooze left")
        XCTAssertEqual(cpRailLineFit(cpExcludedOfferLine, fits: { _ in true }), cpExcludedOfferLine)
    }

    func testWhenNoFormFitsTheLeadingWholeWordsShowNeverAnEllipsis() {
        let fits = { (form: String) in form.count <= 12 }
        // "Check the ChargePoint app" doesn't fit: its leading whole words do.
        XCTAssertEqual(cpRailLineFit(CpBrainCommandText.notDone, fits: fits), "Check the")
        // The first word always shows.
        XCTAssertEqual(cpRailLineFit("Unbelievably long", fits: { _ in false }), "Unbelievably")
        XCTAssertFalse(cpRailLineFit(CpBrainCommandText.timeout, fits: fits).contains("…"))
    }

    // MARK: The elapsed body (stage 18)

    private func state(_ status: String, untilIn: TimeInterval) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "HBR7 - 14 P2",
                            untilMs: Int64(now.addingTimeInterval(untilIn).timeIntervalSince1970 * 1000))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil, waitlist: .inLine(place: 1, state: status, stations: 43, offer: offer, auto: true),
                       charging: nil, autoOn: true, snoozesLeft: 1)
    }

    func testAnElapsedOfferHoldOrSnoozeSaysWhatRanOut() {
        XCTAssertEqual(cpElapsedBodyTitle(state("ACCEPT_PENDING", untilIn: -30), now: now), "Offer time ran\u{00A0}out")
        XCTAssertEqual(cpElapsedBodyTitle(state("PENDING_PLUG_IN", untilIn: -30), now: now), "Hold time ran\u{00A0}out")
        XCTAssertEqual(cpElapsedBodyTitle(state("DIB_PENDING_PLUG_IN", untilIn: -30), now: now), "Hold time ran\u{00A0}out")
        XCTAssertEqual(cpElapsedBodyTitle(state("PASS", untilIn: -30), now: now), "Snooze\u{00A0}ended")
        XCTAssertEqual(cpElapsedBodyLine, "Refresh to\u{00A0}check")
    }

    func testOnlyAnElapsedTimedQueueStateGetsOne() {
        XCTAssertNil(cpElapsedBodyTitle(state("ACCEPT_PENDING", untilIn: 600), now: now), "the clock still runs")
        // Overdue and done keep their own body (F-86: the brain lane's 0.3.36).
        XCTAssertNil(cpElapsedBodyTitle(state("OVER_STAYED", untilIn: -60), now: now))
        XCTAssertNil(cpElapsedBodyTitle(state("PENDING_PLUG_OUT", untilIn: -60), now: now))
        XCTAssertNil(cpElapsedBodyTitle(state("WAITING", untilIn: -30), now: now))
    }

    func testTheTitleTakesTheEmptyBodyOnly() {
        var empty = cpSnapshot(state("ACCEPT_PENDING", untilIn: -30), email: "a@b.c", checkedAt: "1:00 PM", now: now)
        empty.goTo = nil
        let titled = cpApplyElapsedBody(empty, state: state("ACCEPT_PENDING", untilIn: -30), now: now)
        XCTAssertEqual(titled.goToLabel, "Offer time ran\u{00A0}out")
        XCTAssertTrue(titled.goToLabelIsStatus)
        // A body that still names where to go keeps it.
        var named = empty
        named.goTo = "HBR7 - 14 P2"
        XCTAssertEqual(cpApplyElapsedBody(named, state: state("ACCEPT_PENDING", untilIn: -30), now: now), named)
    }

    // MARK: A line that needs two lines (stages 14, 15)

    func testTheActionTakesTwoLinesBeforeItIsCutToLeadingWords() {
        // "Check the ChargePoint app" doesn't fit one line but fits two: drawn whole on two.
        let layout = cpRailLineLayout(CpBrainCommandText.notDone, fitsOne: { $0.count <= 12 }, fitsTwo: { $0.count <= 26 })
        XCTAssertEqual(layout.text, "Check the ChargePoint app")
        XCTAssertEqual(layout.lines, 2)
        // A form that fits one line stays on one.
        let one = cpRailLineLayout(cpExcludedOfferLine, fitsOne: { $0.count <= 16 }, fitsTwo: { _ in true })
        XCTAssertEqual(one.text, "Excluded charger")
        XCTAssertEqual(one.lines, 1)
        // Nothing fits two lines either: the leading whole words on one.
        let none = cpRailLineLayout(CpBrainCommandText.notDone, fitsOne: { $0.count <= 12 }, fitsTwo: { _ in false })
        XCTAssertEqual(none.text, "Check the")
        XCTAssertEqual(none.lines, 1)
    }

    // MARK: Keys' short whole forms (Android's `short`)

    func testAKeyStepsDownToItsShortWholeForm() {
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep charging"), ["Keep charging", "Keep on"])
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accept now"), ["Accept now", "Accept"])
        XCTAssertEqual(cpKeyLabelForms(command: "signin", label: "Sign in to ChargePoint"), ["Sign in to ChargePoint", "Sign in"])
        XCTAssertEqual(cpKeyLabelForms(command: "leave", label: "Leave"), ["Leave"])
        XCTAssertEqual(cpKeyLabel(command: "still", label: "Keep charging", fits: { $0.count <= 8 }), "Keep on")
        XCTAssertEqual(cpKeyLabel(command: "still", label: "Keep charging", fits: { _ in true }), "Keep charging")
        // Nothing fits: the shortest, which the key shrinks rather than cuts.
        XCTAssertEqual(cpKeyLabel(command: "still", label: "Keep charging", fits: { _ in false }), "Keep on")
    }

    // MARK: The body's detail line (the speed line, "Charging numbers unavailable …")

    func testTheBodysDetailLineTakesTheLinesItNeeds() {
        XCTAssertEqual(cpBodyNoteLayout(textWidth: 150, iconWidth: 14, width: 200).lines, 1)
        XCTAssertEqual(cpBodyNoteLayout(textWidth: 150, iconWidth: 14, width: 200).shrink, 1)
        let shrunk = cpBodyNoteLayout(textWidth: 200, iconWidth: 14, width: 190)
        XCTAssertEqual(shrunk.lines, 1)
        XCTAssertEqual(shrunk.shrink, CP_BODY_NOTE_SHRINK)
        XCTAssertEqual(cpBodyNoteLayout(textWidth: 300, iconWidth: 14, width: 190).lines, 2)
        XCTAssertEqual(cpBodyNoteLayout(textWidth: 900, iconWidth: 14, width: 190).lines, CP_BODY_NOTE_MOST_LINES)
    }
}
