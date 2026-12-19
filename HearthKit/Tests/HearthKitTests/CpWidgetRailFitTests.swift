import CoreGraphics
import Foundation
import XCTest
@testable import HearthKit

/// QA-65 (F-86, F-88, F-89): the ChargePoint medium widget never cuts a line with "…", never
/// leaves a fragment that ends on a function word, and an elapsed offer, hold, snooze or prompt
/// says so in its body (from ChargePoint's own state, never the words drawn).
final class CpWidgetRailFitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A stand-in measure: one point per character at full size, scaled.
    private func wrap(width: CGFloat) -> (String, Double, Int) -> [String]? {
        { text, scale, lines in
            panelWrappedLines(text, width: width, lines: lines) { CGFloat(Double($0.count) * scale) }
        }
    }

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

    // MARK: Leading whole words (F-89 item 6)

    func testALeadingWordCutNeverEndsOnAFunctionWord() {
        XCTAssertEqual(cpLeadingWordCuts("Check the ChargePoint app"), ["Check the ChargePoint", "Check"])
        XCTAssertEqual(cpLeadingWordCuts("Sign in to ChargePoint"), ["Sign in", "Sign"])
        XCTAssertEqual(cpLeadingWordCuts("Harbor Garage"), ["Harbor"])
        XCTAssertEqual(cpLeadingWordCuts("Back in line at 5:01 PM"), ["Back in line at 5:01", "Back in line", "Back in", "Back"])
        // A separator is no place to end either.
        XCTAssertEqual(cpLeadingWordCuts("Time elapsed · Refresh"), ["Time elapsed", "Time"])
        XCTAssertEqual(cpLeadingWordCuts("Unbelievably"), [])
        // A kept phrase (no-break spaces) is one word.
        XCTAssertEqual(cpLeadingWordCuts("Refresh to\u{00A0}check now"), ["Refresh to\u{00A0}check", "Refresh"])
        for cut in cpLeadingWordCuts("Hearth Brain couldn’t do that — check the ChargePoint app") {
            let last = cut.split(separator: " ").last.map(String.init)?.lowercased() ?? ""
            XCTAssertFalse(cpFragmentEndWords.contains(last), cut)
        }
    }

    // MARK: Fitting a line (F-89 items 2, 4, 6)

    func testALineIsItsFirstWholeFormThatFitsOneLine() {
        let rule = CpLineRule(scales: [1, 0.5], wrapLines: 1)
        // "Excluded charger · letting it lapse" is 35: at half size it fits 20 points.
        XCTAssertEqual(cpFitLine(cpExcludedOfferLine, rule: rule, wrap: wrap(width: 20)),
                       CpFittedLine(lines: [cpExcludedOfferLine], scale: 0.5))
        XCTAssertEqual(cpFitLine(cpExcludedOfferLine, rule: CpLineRule(scales: [1], wrapLines: 1), wrap: wrap(width: 16)),
                       CpFittedLine(lines: ["Excluded charger"], scale: 1))
    }

    func testTheShortestFormWrapsWholeBeforeItIsCut() {
        let rule = CpLineRule(scales: [1], wrapLines: 2)
        // "Check the ChargePoint app" (25) doesn't fit 16 on one line; on two it does.
        XCTAssertEqual(cpFitLine(CpBrainCommandText.notDone, rule: rule, wrap: wrap(width: 16)),
                       CpFittedLine(lines: ["Check the", "ChargePoint app"], scale: 1))
    }

    func testACutKeepsWholeWordsAndNeverEndsOnAFunctionWord() {
        let rule = CpLineRule(scales: [1], wrapLines: 1)
        // 21 fits "Check the ChargePoint", never "Check the" (F-89 item 6).
        XCTAssertEqual(cpFitLine(CpBrainCommandText.notDone, rule: rule, wrap: wrap(width: 21))?.text, "Check the ChargePoint")
        XCTAssertEqual(cpFitLine(CpBrainCommandText.notDone, rule: rule, wrap: wrap(width: 12))?.text, "Check")
    }

    func testALineWithNoFitIsDroppedWholeUnlessItMustShow() {
        let rule = CpLineRule(scales: [1], wrapLines: 1, cuts: false)
        XCTAssertNil(cpFitLine("Go to level", rule: rule, wrap: wrap(width: 5)))
    }

    func testALineThatMustShowShrinksToTheFloorThenBreaksItsWord() {
        // F-82a: the first word at the floor, then broken by character; never "…".
        let rule = CpLineRule(scales: [1, 0.5], wrapLines: 1, mustShow: true)
        let fit = cpFitLine("Unbelievably", rule: rule, wrap: wrap(width: 4))
        XCTAssertEqual(fit?.scale, 0.5)
        XCTAssertEqual(fit?.lines, 2)
        XCTAssertEqual(fit?.text, "Unbeliev\nably")
        XCTAssertFalse(fit?.text.contains("…") ?? true)
        // Nothing fits even broken: still the first word, never nil.
        XCTAssertEqual(cpFitLine("Unbelievably long", rule: rule, wrap: { _, _, _ in nil })?.text, "Unbelievably")
    }

    // MARK: Deadlines and times (#265 re-review item 1)

    func testATimeKeepsItsAMOrPM() {
        XCTAssertEqual(cpKeepTimes("Plug in by 4:32 PM"), "Plug in by 4:32\u{00A0}PM")
        XCTAssertEqual(cpKeepTimes("Move by 10:14 AM · then go"), "Move by 10:14\u{00A0}AM · then go")
        XCTAssertEqual(cpKeepTimes("1 snooze left"), "1 snooze left")
    }

    func testADeadlineLineIsNeverCutItIsWholeOnTwoLinesOrDropped() {
        let rule = CpLineRule.deadline(scales: [1, 0.8])
        var sawTwoLines = false
        for width in 1...40 {
            guard let fit = cpFitLine("Plug in by 4:32 PM", rule: rule, wrap: wrap(width: CGFloat(width))) else { continue }
            let flat = fit.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
            XCTAssertEqual(flat, "Plug in by 4:32 PM", "width \(width)")
            XCTAssertTrue(fit.text.contains("4:32\u{00A0}PM"), "width \(width): \(fit.text)")
            sawTwoLines = sawTwoLines || fit.lines == 2
        }
        XCTAssertTrue(sawTwoLines)
        // Too narrow even for two lines: dropped whole, never "Plug in by 4:32" or "Plug in".
        XCTAssertNil(cpFitLine("Plug in by 4:32 PM", rule: rule, wrap: wrap(width: 6)))
        XCTAssertNil(cpFitLine("Move by 10:14 AM", rule: rule, wrap: wrap(width: 5)))
    }

    func testACutNeverLeavesATimeWithoutItsAMOrPM() {
        // "Back in line at 5:01" is no cut: the time and its PM are one word.
        let fit = cpFitLine("Back in line at 5:01 PM", rule: CpLineRule(scales: [1], wrapLines: 1), wrap: wrap(width: 21))
        XCTAssertEqual(fit?.text, "Back in line")
    }

    // MARK: Whole words before the floor (#265 re-review item 6, F-82a)

    func testAWordIsBrokenOnlyWhenItCannotFitEvenAtTheFloor() {
        // A title that may wrap: "Unbelievably" at full size would break into "Unbeli" / "evably"
        // across two lines; at the floor it fits whole on one, so that is drawn.
        let title = CpLineRule(scales: [1, 0.5], wrapLines: 2, wrapsFirst: true, mustShow: true)
        XCTAssertEqual(cpFitLine("Unbelievably", rule: title, wrap: wrap(width: 6)),
                       CpFittedLine(lines: ["Unbelievably"], scale: 0.5))
        // A rail word on two lines takes whole words only.
        let word = CpLineRule(scales: [1, 0.5], wrapLines: 2, wrapScale: 1, cuts: false, mustShow: true)
        XCTAssertEqual(cpFitLine("Done charging", rule: word, wrap: wrap(width: 6)),
                       CpFittedLine(lines: ["Done", "charging"], scale: 0.5))
        // A header's first word that fits at the floor is never broken; one that can't is.
        let header = CpLineRule(scales: [1, 0.8], wrapLines: 1, mustShow: true)
        XCTAssertEqual(cpFitLine("Harbor Garage", rule: header, wrap: wrap(width: 5)),
                       CpFittedLine(lines: ["Harbor"], scale: 0.8))
        XCTAssertEqual(cpFitLine("Supercalifragilistic Garage", rule: header, wrap: wrap(width: 8)),
                       CpFittedLine(lines: ["Supercalif", "ragilistic"], scale: 0.8))
    }

    // MARK: Measured last resorts (#265 re-review item 5)

    func testALineThatMustShowShrinksMeasuredBelowItsFloorBeforeAnythingUnmeasured() {
        // "Hi there" (8) in 3 with no cuts: whole, at the first step that fits (0.35), measured.
        let rule = CpLineRule(scales: [1], wrapLines: 1, cuts: false, mustShow: true)
        let fit = cpFitLine("Hi there", rule: rule, wrap: wrap(width: 3))
        XCTAssertEqual(fit?.text, "Hi there")
        XCTAssertEqual(fit?.scale ?? 0, 0.35, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(fit?.scale ?? 0, CP_LEAST_SCALE)
    }

    func testATitleWrapsBeforeItShrinks() {
        // The elapsed title takes its second line at full size before it steps down.
        let rule = CpLineRule(scales: [1, 0.85], wrapLines: 2, wrapsFirst: true)
        XCTAssertEqual(cpFitLine("Offer time ran\u{00A0}out", rule: rule, wrap: wrap(width: 12)),
                       CpFittedLine(lines: ["Offer time", "ran\u{00A0}out"], scale: 1))
    }

    // MARK: Keys (F-88, F-89 items 1 and 6)

    func testAKeysIdleLabelHasItsShortWholeForm() {
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep charging"), ["Keep charging", "Charge"])
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accept now"), ["Accept now", "Accept"])
        XCTAssertEqual(cpKeyLabelForms(command: "signin", label: "Sign in to ChargePoint"), ["Sign in to ChargePoint", "Sign in"])
        XCTAssertEqual(cpKeyLabelForms(command: "leave", label: "Leave"), ["Leave"])
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accept"), ["Accept"])
    }

    func testAWorkingLabelIsNeverReplacedByAnIdleLabel() {
        // F-89 item 1: "Accepting…" is copy; it never steps down to "Accept".
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accepting…"), ["Accepting…"])
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Working…"), ["Working…"])
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep charging", working: true), ["Keep charging"])
        // At the largest text nothing fits: the working label still draws, at the floor.
        let fit = cpKeyFit(command: "accept", label: "Accepting…", working: true, scales: [1, 0.85], floor: 0.7,
                           wrapLines: 1, wrap: { _, _, _ in nil })
        XCTAssertEqual(fit.text, "Accepting…")
        XCTAssertEqual(fit.scale, CP_LEAST_SCALE)
    }

    func testAKeyStepsDownASizeBeforeItsShortForm() {
        // F-88: "Keep charging" (13) at 0.85 is 11.05; then "Charge", never "Keep on".
        let fit = { (width: CGFloat) in
            cpKeyFit(command: "still", label: "Keep charging", working: false, scales: [1, 0.85], floor: 0.7,
                     wrapLines: 1, wrap: self.wrap(width: width))
        }
        XCTAssertEqual(fit(13), CpFittedLine(lines: ["Keep charging"], scale: 1))
        XCTAssertEqual(fit(12), CpFittedLine(lines: ["Keep charging"], scale: 0.85))
        XCTAssertEqual(fit(8), CpFittedLine(lines: ["Charge"], scale: 1))
        // Nothing fits even at the least scale: the short form at it.
        XCTAssertEqual(fit(1), CpFittedLine(lines: ["Charge"], scale: CP_LEAST_SCALE))
    }

    func testAKeyTooWideAtItsFloorStepsDownMeasured() {
        // "Accepting…" (10) in 6: 0.7 is 7, 0.6 is 6. Never cut, drawn as measured.
        let fit = cpKeyFit(command: "accept", label: "Accepting…", working: true, scales: [1, 0.85], floor: 0.7,
                           wrapLines: 1, wrap: wrap(width: 6))
        XCTAssertEqual(fit.text, "Accepting…")
        XCTAssertEqual(fit.scale, 0.6, accuracy: 0.001)
        // In 4: 0.4, still measured.
        XCTAssertEqual(cpKeyFit(command: "accept", label: "Accepting…", working: true, scales: [1], floor: 0.7,
                                wrapLines: 1, wrap: wrap(width: 4)).scale, 0.4, accuracy: 0.001)
        // A key label never breaks mid-word, even on two lines.
        let two = cpKeyFit(command: "leave", label: "Unbelievably", working: false, scales: [1], floor: 0.7,
                           wrapLines: 2, wrap: wrap(width: 6))
        XCTAssertEqual(two.lines, 1)
        XCTAssertEqual(two.text, "Unbelievably")
    }

    func testAKeyAllowedTwoLinesIsMeasuredOnTwo() {
        // F-89 item 6: "Sign in to ChargePoint" may take two lines; measured on two, it stays whole.
        let fit = cpKeyFit(command: "signin", label: "Sign in to ChargePoint", working: false, scales: [1, 0.85],
                           floor: 0.7, wrapLines: 2, wrap: wrap(width: 12))
        XCTAssertEqual(fit, CpFittedLine(lines: ["Sign in to", "ChargePoint"], scale: 1))
    }

    // MARK: The body's detail line (F-89 items 2 and 8)

    func testTheBodysDetailLineIsMeasuredOnTheLinesItDraws() {
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines == 1 }.lines, 1)
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines == 1 }.shrink, 1)
        let shrunk = cpBodyNoteLayout { scale, lines in lines == 1 && scale < 1 }
        XCTAssertEqual(shrunk.lines, 1)
        XCTAssertEqual(shrunk.shrink, CP_BODY_NOTE_SHRINK)
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines >= 2 }.lines, 2)
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines >= 3 }.lines, 3)
        // Never more than three, even when three don't hold it.
        XCTAssertEqual(cpBodyNoteLayout { _, _ in false }.lines, CP_BODY_NOTE_MOST_LINES)
        // Three lines only fit smaller: measured down to that size (#265 re-review item 5).
        let smaller = cpBodyNoteLayout { scale, lines in lines == 3 && scale <= 0.6 + 0.0001 }
        XCTAssertEqual(smaller.lines, 3)
        XCTAssertEqual(smaller.shrink, 0.6, accuracy: 0.001)
    }

    // MARK: The elapsed body (stage 18, F-86c, F-89 item 9)

    private func state(_ status: String, untilIn: TimeInterval, charging: Bool = false) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "HBR7 - 14 P2",
                            untilMs: Int64(now.addingTimeInterval(untilIn).timeIntervalSince1970 * 1000))
        let session = charging ? CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                                            miles: 24, vehicle: "Car", charger: "HBR7 - 14 P2") : nil
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil, waitlist: .inLine(place: 1, state: status, stations: 43, offer: offer, auto: true),
                       charging: session, autoOn: true, snoozesLeft: 1)
    }

    func testAnElapsedTimedStateSaysWhatRanOut() {
        XCTAssertEqual(cpElapsedKind(state("ACCEPT_PENDING", untilIn: -30), now: now), .offer)
        XCTAssertEqual(cpElapsedKind(state("PENDING_PLUG_IN", untilIn: -30), now: now), .hold)
        XCTAssertEqual(cpElapsedKind(state("DIB_PENDING_PLUG_IN", untilIn: -30), now: now), .hold)
        XCTAssertEqual(cpElapsedKind(state("PASS", untilIn: -30), now: now), .snooze)
        // F-86c: a fault or plug-out question past its time.
        XCTAssertEqual(cpElapsedKind(state("CHARGING_FAULT", untilIn: -30), now: now), .prompt)
        XCTAssertEqual(cpElapsedKind(state("DIB_PLUG_OUT", untilIn: -30), now: now), .prompt)
        XCTAssertEqual(CpElapsedKind.offer.title, "Offer time ran\u{00A0}out")
        XCTAssertEqual(CpElapsedKind.hold.title, "Hold time ran\u{00A0}out")
        XCTAssertEqual(CpElapsedKind.snooze.title, "Snooze\u{00A0}ended")
        XCTAssertEqual(CpElapsedKind.prompt.title, "Time ran\u{00A0}out")
        XCTAssertEqual(cpElapsedBodyLine, "Refresh to\u{00A0}check")
    }

    func testOnlyAnElapsedTimedStateWithNoSessionGetsOne() {
        XCTAssertNil(cpElapsedKind(state("ACCEPT_PENDING", untilIn: 600), now: now), "the clock still runs")
        // Overdue and done keep their move body (F-86b).
        XCTAssertNil(cpElapsedKind(state("OVER_STAYED", untilIn: -60), now: now))
        XCTAssertNil(cpElapsedKind(state("PENDING_PLUG_OUT", untilIn: -60), now: now))
        XCTAssertNil(cpElapsedKind(state("WAITING", untilIn: -30), now: now))
        // A session keeps its own card (Stop) and its rail.
        XCTAssertNil(cpElapsedKind(state("CHARGING_FAULT", untilIn: -30, charging: true), now: now))
        // A card that asks to sign in draws no queue.
        var signedOut = state("ACCEPT_PENDING", untilIn: -30)
        signedOut.signedOut = true
        XCTAssertNil(cpElapsedKind(signedOut, now: now))
        XCTAssertNil(cpElapsedKind(nil, now: now))
    }

    func testTheElapsedKindNeverReadsTheWordsDrawn() {
        // The same state with any display words gives the same kind: it is read from the state only.
        let s = state("CHARGING_FAULT", untilIn: -30)
        var drawn = cpSnapshot(s, email: "a@b.c", checkedAt: "1:00 PM", now: now)
        drawn.goToLabel = "Offer time ran\u{00A0}out"; drawn.goToLabelIsStatus = true
        let record = brainRecord(s, display: drawn)
        XCTAssertEqual(CpBrainCard.elapsedKind(record, now: now), .prompt)
    }

    // MARK: Brain mode: the keys past the time, and an entry at the deadline (F-89 item 10)

    private func brainRecord(_ s: CpState, display: CpSnapshot? = nil) -> CpBrainViewRecord {
        let shown = display ?? CpBrainNotice.card(for: CpBrainPhoneView(state: s, display: cpSnapshot(
            s, email: "a@b.c", checkedAt: "1:00 PM", now: now.addingTimeInterval(-120)), observedAt: now), checkedAt: now)
        return CpBrainViewRecord(scope: "s", brainNow: now, state: s, display: shown, requestedAt: now, receivedAt: now)
    }

    func testABrainCardPastItsTimeOffersWhatThePhonesOwnCardDoes() {
        let offer = brainRecord(state("ACCEPT_PENDING", untilIn: 60))
        XCTAssertEqual(CpBrainCard.actionable(offer, feedback: nil, now: now).keys.map(\.command), ["accept", "snooze"])
        let past = now.addingTimeInterval(61)
        XCTAssertEqual(CpBrainCard.actionable(offer, feedback: nil, now: past).keys, cpElapsedKeys)
        let fault = brainRecord(state("CHARGING_FAULT", untilIn: 60))
        XCTAssertEqual(CpBrainCard.actionable(fault, feedback: nil, now: past).keys, cpAskingElapsedKeys)
        // A session keeps its own keys.
        let session = brainRecord(state("CHARGING_FAULT", untilIn: 60, charging: true))
        XCTAssertEqual(CpBrainCard.actionable(session, feedback: nil, now: past).keys,
                       CpBrainCard.actionable(session, feedback: nil, now: now).keys)
    }

    func testABrainCardIsRedrawnAtItsDeadline() {
        let until = now.addingTimeInterval(60)
        XCTAssertEqual(CpBrainCard.elapsedDates(brainRecord(state("ACCEPT_PENDING", untilIn: 60)), after: now), [until])
        XCTAssertEqual(CpBrainCard.elapsedDates(brainRecord(state("DIB_PLUG_OUT", untilIn: 60)), after: now), [until])
        XCTAssertEqual(CpBrainCard.elapsedDates(brainRecord(state("ACCEPT_PENDING", untilIn: -1)), after: now), [])
        XCTAssertEqual(CpBrainCard.elapsedDates(brainRecord(state("OVER_STAYED", untilIn: 60)), after: now), [])
        XCTAssertEqual(CpBrainCard.elapsedKind(brainRecord(state("ACCEPT_PENDING", untilIn: 60)), now: until), .offer)
    }
}
