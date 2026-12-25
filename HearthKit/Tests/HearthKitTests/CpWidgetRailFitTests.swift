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
        // F-94: every cut of this line would drop its time, so it has none.
        XCTAssertEqual(cpLeadingWordCuts("Back in line at 5:01 PM"), [])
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

    func testALineWithAClockTimeNeverLosesIt() {
        // F-94: no cut or shorter form drops a time, whatever comes before it.
        XCTAssertTrue(cpContainsClockTime("By 4:32 PM"))
        XCTAssertTrue(cpContainsClockTime("move by 10:02"))
        XCTAssertFalse(cpContainsClockTime("7.4 kWh added · 1 snooze left"))
        XCTAssertEqual(cpLeadingWordCuts("Back in line at 5:01 PM"), [])
        XCTAssertEqual(cpLeadingWordCuts("Move by 10:14 AM after this"), ["Move by 10:14 AM after", "Move by 10:14 AM"])
        let one = CpLineRule(scales: [1], wrapLines: 1)
        // No room on one line: whole on two, never "Back in line".
        XCTAssertEqual(cpFitLine("Back in line at 5:01 PM", rule: one, wrap: wrap(width: 21)),
                       CpFittedLine(lines: ["Back in line at", "5:01\u{00A0}PM"], scale: 1))
        // Not even two: dropped whole.
        XCTAssertNil(cpFitLine("Back in line at 5:01 PM", rule: one, wrap: wrap(width: 6)))
        // A "·" line never drops the part that holds its time.
        for width in 1...40 {
            guard let fit = cpFitLine("Charging · 6.6 kW · move by 10:02 AM", rule: one, wrap: wrap(width: CGFloat(width)))
            else { continue }
            XCTAssertTrue(fit.text.contains("10:02\u{00A0}AM"), "width \(width): \(fit.text)")
        }
    }

    // MARK: Readability floors (#265 re-review 2)

    func testNoLineIsDrawnBelowItsReadabilityFloor() {
        XCTAssertEqual(CP_TEXT_FLOOR, 0.7)
        XCTAssertEqual(CP_KEY_FLOOR, 0.75)
        // A title that must show, with no room at all: never below 0.7.
        let title = CpLineRule(scales: [1, 0.85, 0.75], wrapLines: 2, wrapsFirst: true)
        XCTAssertGreaterThanOrEqual(cpFitShown("Offer time ran out", rule: title, wrap: wrap(width: 1)).scale, CP_TEXT_FLOOR)
        // A line that may drop: below its floor it is dropped, not shrunk.
        XCTAssertNil(cpFitLine("Charging numbers unavailable", rule: CpLineRule(scales: [1, 0.88], wrapLines: 2),
                               wrap: wrap(width: 4)))
        // The hero keeps its own floor.
        let hero = CpLineRule(scales: [1], wrapLines: 1, cuts: false, mustShow: true, least: 0.6)
        XCTAssertEqual(cpFitShown("Done", rule: hero, wrap: wrap(width: 2.4)).scale, 0.6, accuracy: 0.001)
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
        // Shrunk to its floor (0.7) first, then its letters broken there (F-82a).
        XCTAssertEqual(cpFitLine("Supercalifragilistic Garage", rule: header, wrap: wrap(width: 8)),
                       CpFittedLine(lines: ["Supercalifr", "agilistic"], scale: 0.7))
    }

    // MARK: Measured last resorts (#265 re-review item 5)

    func testALineThatMustShowShrinksMeasuredToItsFloorThenTakesItsShortestForm() {
        // "Hi there" (8) in 6 with no cuts: whole at 0.75, measured.
        let rule = CpLineRule(scales: [1], wrapLines: 1, cuts: false, mustShow: true)
        XCTAssertEqual(cpFitLine("Hi there", rule: rule, wrap: wrap(width: 6)), CpFittedLine(lines: ["Hi there"], scale: 0.75))
        // In 3 it can't fit even at the floor (0.7): its first word, at its own size, never 0.35.
        XCTAssertEqual(cpFitLine("Hi there", rule: rule, wrap: wrap(width: 3)), CpFittedLine(lines: ["Hi"], scale: 1))
    }

    func testATitleIsWholeByItsRoomNeverByItsWords() {
        // QA-399: the header gives up its time before its title breaks or shortens.
        let rule = CpLineRule(scales: [1, 0.9, 0.8], wrapLines: 1, mustShow: true)
        func whole(_ title: String, _ width: CGFloat) -> Bool {
            cpShowsWhole(cpFitShown(title, rule: rule, wrap: wrap(width: width)), of: title, wrap: wrap(width: width))
        }
        // 11 characters: whole at full size, at a step and at the floor (7.7), then broken by its letters.
        XCTAssertTrue(whole("ChargePoint", 11))
        XCTAssertTrue(whole("ChargePoint", 9))
        XCTAssertTrue(whole("ChargePoint", 8))
        XCTAssertFalse(whole("ChargePoint", 7))
        // No room even for that: it is drawn past its room, so it is not whole there.
        XCTAssertFalse(whole("ChargePoint", 0.5))
        // Cut to "Harbor" at the last step, although all of it would fit at the floor (8.4).
        XCTAssertTrue(whole("Harbor Point", 10))
        XCTAssertFalse(whole("Harbor Point", 9))
        // Its short form, at full size.
        XCTAssertTrue(whole("Harbor · Level 2", 13))
        XCTAssertFalse(whole("Harbor · Level 2", 12))
    }

    func testATitleWrapsBeforeItShrinks() {
        // The elapsed title takes its second line at full size before it steps down.
        let rule = CpLineRule(scales: [1, 0.85], wrapLines: 2, wrapsFirst: true)
        XCTAssertEqual(cpFitLine("Offer time ran\u{00A0}out", rule: rule, wrap: wrap(width: 12)),
                       CpFittedLine(lines: ["Offer time", "ran\u{00A0}out"], scale: 1))
    }

    // MARK: Keys (F-88, F-89 items 1 and 6)

    func testAKeysShortFormFollowsItsStateNotItsWords() {
        // #265 re-review: idle or running is the key's state; its label's words are never compared.
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep going", working: false), ["Keep going", "Charge"])
        XCTAssertEqual(cpKeyLabelForms(command: "signin", label: "Sign in again", working: false), ["Sign in again", "Sign in"])
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep going", working: true), ["Keep going"])
    }

    func testAKeysIdleLabelHasItsShortWholeForm() {
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep charging", working: false), ["Keep charging", "Charge"])
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accept now", working: false), ["Accept now", "Accept"])
        XCTAssertEqual(cpKeyLabelForms(command: "signin", label: "Sign in to ChargePoint", working: false), ["Sign in to ChargePoint", "Sign in"])
        XCTAssertEqual(cpKeyLabelForms(command: "leave", label: "Leave", working: false), ["Leave"])
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accept", working: false), ["Accept"])
    }

    func testAWorkingLabelIsNeverReplacedByAnIdleLabel() {
        // F-89 item 1: "Accepting…" is copy; a running key (its state, `cpRunningCommand`) never
        // steps down to "Accept".
        XCTAssertEqual(cpKeyLabelForms(command: "accept", label: "Accepting…", working: true), ["Accepting…"])
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Working…", working: true), ["Working…"])
        XCTAssertEqual(cpKeyLabelForms(command: "still", label: "Keep charging", working: true), ["Keep charging"])
        // At the largest text nothing fits: the working label still draws, at the floor.
        let fit = cpKeyFit(command: "accept", label: "Accepting…", working: true, scales: [1, 0.85],
                           wrapLines: 1, wrap: { _, _, _ in nil })
        XCTAssertEqual(fit.text, "Accepting…")
        XCTAssertEqual(fit.scale, CP_KEY_FLOOR)
    }

    func testAKeyStepsDownASizeBeforeItsShortForm() {
        // F-88: "Keep charging" (13) at 0.85 is 11.05; then "Charge", never "Keep on".
        let fit = { (width: CGFloat) in
            cpKeyFit(command: "still", label: "Keep charging", working: false, scales: [1, 0.85],
                     wrapLines: 1, wrap: self.wrap(width: width))
        }
        XCTAssertEqual(fit(13), CpFittedLine(lines: ["Keep charging"], scale: 1))
        XCTAssertEqual(fit(12), CpFittedLine(lines: ["Keep charging"], scale: 0.85))
        XCTAssertEqual(fit(8), CpFittedLine(lines: ["Charge"], scale: 1))
        // Nothing fits even at the key's floor: the short form at it, never smaller.
        XCTAssertEqual(fit(1), CpFittedLine(lines: ["Charge"], scale: CP_KEY_FLOOR))
    }

    func testAKeyNeverDrawsBelowItsFloor() {
        // "Accepting…" (10) in 6: 0.75 is 7.5; never below 0.75 (the readability floor).
        let fit = cpKeyFit(command: "accept", label: "Accepting…", working: true, scales: [1, 0.85],
                           wrapLines: 1, wrap: wrap(width: 6))
        XCTAssertEqual(fit.text, "Accepting…")
        XCTAssertEqual(fit.scale, CP_KEY_FLOOR)
        // Past its floor on one line, a label of two words takes two lines, at the largest size that fits.
        XCTAssertEqual(cpKeyFit(command: "leave", label: "Check again", working: false, scales: [1, 0.85],
                                wrapLines: 1, wrap: wrap(width: 6)),
                       CpFittedLine(lines: ["Check", "again"], scale: 1))
        // A key label never breaks mid-word, even on two lines.
        let two = cpKeyFit(command: "leave", label: "Unbelievably", working: false, scales: [1],
                           wrapLines: 2, wrap: wrap(width: 6))
        XCTAssertEqual(two.lines, 1)
        XCTAssertEqual(two.text, "Unbelievably")
    }

    func testAKeyAllowedTwoLinesIsMeasuredOnTwo() {
        // F-89 item 6: "Sign in to ChargePoint" may take two lines; measured on two, it stays whole.
        let fit = cpKeyFit(command: "signin", label: "Sign in to ChargePoint", working: false, scales: [1, 0.85],
                           wrapLines: 2, wrap: wrap(width: 12))
        XCTAssertEqual(fit, CpFittedLine(lines: ["Sign in to", "ChargePoint"], scale: 1))
    }

    // MARK: The body's detail line (F-89 items 2 and 8)

    func testTheBodysDetailLineIsMeasuredOnTheLinesItDraws() {
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines == 1 }?.lines, 1)
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines == 1 }?.shrink, 1)
        let shrunk = cpBodyNoteLayout { scale, lines in lines == 1 && scale < 1 }
        XCTAssertEqual(shrunk?.lines, 1)
        XCTAssertEqual(shrunk?.shrink, CP_BODY_NOTE_SHRINK)
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines >= 2 }?.lines, 2)
        XCTAssertEqual(cpBodyNoteLayout { _, lines in lines >= 3 }?.lines, 3)
        // Not even three lines at the floor: dropped whole, never drawn below it.
        XCTAssertNil(cpBodyNoteLayout { _, _ in false })
        // Three lines only fit smaller: measured down to the floor (0.7), never below; else dropped.
        let smaller = cpBodyNoteLayout { scale, lines in lines == 3 && scale <= 0.7 + 0.0001 }
        XCTAssertEqual(smaller?.lines, 3)
        XCTAssertEqual(smaller?.shrink ?? 0, 0.7, accuracy: 0.001)
        XCTAssertNil(cpBodyNoteLayout { scale, lines in lines == 3 && scale <= 0.6 + 0.0001 })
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

/// QA-73 (#265): the working key is named by the state that draws it (the phone's operation, the
/// brain command's phase), never by its "…" copy.
final class CpRunningCommandTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var card: CpSnapshot {
        var card = CpSnapshot.sample
        card.keys = [CpKey(command: "accept", label: "Accept"), CpKey(command: "snooze", label: "Snooze")]
        return card
    }

    /// Whatever the state, a running command means the card is working and that key alone shows it.
    private func assertAgrees(_ drawn: CpSnapshot, running: String?, _ message: String) {
        XCTAssertEqual(drawn.working, running != nil, message)
        if let running {
            XCTAssertNotEqual(drawn.keys.first { $0.command == running }?.label,
                              card.keys.first { $0.command == running }?.label, message)
        }
    }

    func testThePhonesOperationNamesItsRunningKey() {
        for (age, error) in [(10.0, nil), (130.0, nil), (10.0, "Offer expired")] as [(TimeInterval, String?)] {
            let operation = CpOperation(command: "accept", startedAt: now, error: error)
            let later = now.addingTimeInterval(age)
            let running = cpRunningCommand(operation, now: later)
            assertAgrees(cpApplyingOperation(card, operation, now: later), running: running, "age \(age) error \(error ?? "-")")
        }
        XCTAssertEqual(cpRunningCommand(CpOperation(command: "accept", startedAt: now), now: now.addingTimeInterval(10)), "accept")
        XCTAssertNil(cpRunningCommand(nil as CpOperation?, now: now))
    }

    func testThePhonesOwnedOperationNamesItsRunningKey() {
        for stage in [CpOperationStage.claimed, .preflighted, .admitted, .uncertain] {
            let running = cpRunningCommand(action: .accept, stage: stage)
            assertAgrees(cpOwnedOperationDisplay(card, action: .accept, stage: stage), running: running, "\(stage)")
        }
        XCTAssertEqual(cpRunningCommand(action: .snooze, stage: .admitted), "snooze")
        XCTAssertNil(cpRunningCommand(action: .accept, stage: .uncertain))
    }

    func testTheBrainsCommandNamesItsRunningKey() {
        let cases: [(endedAt: Date?, failure: String?, done: Bool, after: TimeInterval)] = [
            (nil, nil, false, 1), (nil, nil, false, CpBrainCommandFeedback.pendingFor + 1),
            (now, "Didn't", false, 1), (now, nil, true, 1),
        ]
        for item in cases {
            let feedback = CpBrainCommandFeedback(scope: "scope", command: "accept", requestId: "r", startedAt: now,
                                                  endedAt: item.endedAt, failure: item.failure, done: item.done)
            let later = now.addingTimeInterval(item.after)
            assertAgrees(feedback.applied(to: card, now: later), running: feedback.runningCommand(now: later),
                         "after \(item.after) failure \(item.failure ?? "-") done \(item.done)")
        }
        let running = CpBrainCommandFeedback(scope: "scope", command: "accept", requestId: "r", startedAt: now,
                                             endedAt: nil, failure: nil, done: false)
        XCTAssertEqual(running.runningCommand(now: now.addingTimeInterval(1)), "accept")
        var still = running
        still.stillWorkingSince = now
        XCTAssertEqual(still.runningCommand(now: now.addingTimeInterval(60)), "accept")
        assertAgrees(still.applied(to: card, now: now.addingTimeInterval(60)), running: "accept", "still working")
    }
}
