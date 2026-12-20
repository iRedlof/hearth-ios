import Foundation
import XCTest
@testable import HearthKit

/// F-96 (#197 folded into the phone's diagnostics): a confirm run in `CpPhoneLog`, keyed by its tap;
/// the draw that closed its step (`confirm.done`) named by the reload hint that asked for it, every
/// hint spent once, and nothing in it naming a person, a place, a charger or a token.
final class CpPhoneConfirmLogTests: XCTestCase {
    private let tap = Date(timeIntervalSince1970: 1_800_000_000.25)

    // MARK: The step's end, from its phase

    func testAStepsPhaseGivesItsCloseOrNoneWhileItLoads() {
        XCTAssertNil(CpPhoneDiagnosticWords.confirmClose(phase: .loading, stepShown: true))
        XCTAssertNil(CpPhoneDiagnosticWords.confirmClose(phase: nil, stepShown: true))
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: .done, stepShown: true), "done")
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: .finding, stepShown: true), "finding")
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: .noAnswer, stepShown: true), "noAnswer")
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: .failed("Didn't"), stepShown: true), "failed")
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: .joinedWithoutAuto("x"), stepShown: true), "failed")
        // The step gone from the widget: it closed onto the card.
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: .loading, stepShown: false), "done")
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmClose(phase: nil, stepShown: false), "done")
    }

    // MARK: What drew it: the reload hints

    private func draw(_ memory: CpWidgetDrawMemory, at seconds: TimeInterval, closing: Date? = nil)
        -> (memory: CpWidgetDrawMemory, draw: CpWidgetDraw) {
        cpWidgetDraw(memory, now: tap.addingTimeInterval(seconds), nextReload: tap.addingTimeInterval(900), closing: closing)
    }

    func testTheCommandsOwnRefreshNamesTheCloseOwnWaitNeverPush() {
        // `CpBrainCommands.send`'s refresh after the command (:154) leaves `ownWait` as it reloads;
        // the draw it asks for closes the step and names it, not the brain's push (#197's bug).
        var memory = CpWidgetDrawMemory(scheduledNext: tap.addingTimeInterval(900))
        memory.hint = CpWidgetReloadHint(.ownWait, at: tap.addingTimeInterval(2))
        let drawn = draw(memory, at: 2.3, closing: tap)
        XCTAssertEqual(drawn.draw.reason, "ownWait")
        XCTAssertTrue(drawn.draw.closes)
        XCTAssertEqual(CpWidgetReloadHint.Reason.ownWait.rawValue, "ownWait")
        XCTAssertEqual(CpWidgetReloadHint.Reason.intentReturn.rawValue, "intentReturn")
    }

    func testAHintIsSpentOnce() {
        var memory = CpWidgetDrawMemory()
        memory.hint = CpWidgetReloadHint(.intentReturn, at: tap)
        let first = draw(memory, at: 0.4)
        XCTAssertEqual(first.draw.reason, "intentReturn")
        XCTAssertNil(first.memory.hint)
        // The next draw has no hint left. Every reload the phone asks for leaves one, so an unhinted
        // draw well before the timeline's own reload is the push's (CpPhoneLog's rule), never this hint.
        let second = draw(first.memory, at: 1.0)
        XCTAssertEqual(second.draw.reason, "push")
        XCTAssertNil(second.memory.hint)
    }

    func testNothingKnownIsTheTimelinesOwnNeverPush() {
        XCTAssertEqual(draw(CpWidgetDrawMemory(), at: 1).draw.reason, "timeline")
        // At or after the timeline's own reload, with no hint: its own read.
        let due = CpWidgetDrawMemory(scheduledNext: tap.addingTimeInterval(30))
        XCTAssertEqual(draw(due, at: 31).draw.reason, "timeline")
    }

    func testAHintDatedAfterTheDrawIsNeitherUsedNorSpent() {
        var memory = CpWidgetDrawMemory()
        memory.hint = CpWidgetReloadHint(.ownWait, at: tap.addingTimeInterval(10))
        let early = draw(memory, at: 2)
        XCTAssertEqual(early.draw.reason, "timeline")
        XCTAssertEqual(early.memory.hint, memory.hint, "kept for the draw it asks for")
        XCTAssertEqual(draw(early.memory, at: 10.2).draw.reason, "ownWait")
    }

    func testAStaleHintIsDroppedAndNamesNothing() {
        var memory = CpWidgetDrawMemory()
        memory.hint = CpWidgetReloadHint(.foreground, at: tap)
        let late = draw(memory, at: CpPhoneDiagnosticWords.hintFreshness + 5)
        XCTAssertEqual(late.draw.reason, "timeline")
        XCTAssertNil(late.memory.hint)
    }

    func testAStepIsClosedOnce() {
        let first = draw(CpWidgetDrawMemory(), at: 3, closing: tap)
        XCTAssertTrue(first.draw.closes)
        XCTAssertFalse(draw(first.memory, at: 4, closing: tap).draw.closes, "the same run's later draws")
        XCTAssertTrue(draw(first.memory, at: 60, closing: tap.addingTimeInterval(50)).draw.closes, "a new run")
        XCTAssertFalse(draw(first.memory, at: 5).draw.closes)
    }

    func testTheDrawStoreKeepsItsMemoryUnderItsLock() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CpWidgetDrawStore(directory: directory)
        XCTAssertTrue(store.leave(CpWidgetReloadHint(.ownWait, at: tap)))
        let drawn = store.draw(now: tap.addingTimeInterval(0.3), nextReload: tap.addingTimeInterval(900), closing: tap)
        XCTAssertEqual(drawn, CpWidgetDraw(reason: "ownWait", closes: true))
        // The hint was spent and the run already closed: the next draw (early, unhinted) is the push's.
        XCTAssertEqual(store.draw(now: tap.addingTimeInterval(1), nextReload: tap.addingTimeInterval(900), closing: tap),
                       CpWidgetDraw(reason: "push", closes: false))
    }

    // MARK: The run's entries and its text

    func testARunIsKeyedByItsTap() {
        let ended = CpPhoneDiagnosticWords.confirmEnded(.perform("accept"), end: .done, surface: .widget, tapAt: tap,
                                                        now: tap.addingTimeInterval(2.1))
        XCTAssertEqual(ended.kind, .intent)
        XCTAssertEqual(ended.name, "confirm.accept")
        XCTAssertEqual(ended.outcome, "done")
        XCTAssertEqual(ended.tapAt, tap)
        XCTAssertEqual(ended.ms, 2100)
        let closed = CpPhoneDiagnosticWords.confirmClosed(reason: "ownWait", outcome: "done", tapAt: tap,
                                                          now: tap.addingTimeInterval(2.3))
        XCTAssertEqual(closed.kind, .reload)
        XCTAssertEqual(closed.state, CpPhoneDiagnosticWords.confirmDone)
        XCTAssertEqual(closed.reason, "ownWait")
        XCTAssertEqual(closed.tapAt, tap)
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmRun(tap).count, 6)
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmRun(tap), CpPhoneDiagnosticWords.confirmRun(tap))
        XCTAssertNotEqual(CpPhoneDiagnosticWords.confirmRun(tap), CpPhoneDiagnosticWords.confirmRun(tap.addingTimeInterval(0.001)))
    }

    private var runEntries: [CpPhoneDiagnostic] {
        let answered = CpPhoneDiagnostic(t: tap.addingTimeInterval(0.4), kind: .intent, name: "confirmAnswer",
                                         surface: "widget", outcome: "done", ms: 400, tapAt: tap)
        let ended = CpPhoneDiagnosticWords.confirmEnded(.perform("leave"), end: .failed("Hearth Brain couldn’t do that"),
                                                        surface: .widget, tapAt: tap, now: tap.addingTimeInterval(2.1))
        let closed = CpPhoneDiagnosticWords.confirmClosed(reason: "ownWait", outcome: "failed", tapAt: tap,
                                                          now: tap.addingTimeInterval(2.3))
        let other = CpPhoneDiagnostic(t: tap, kind: .app, name: "foreground", surface: "app")
        return [answered, other, ended, closed]
    }

    func testTheRunsTextGroupsARunsEventsByItsTap() {
        let text = CpPhoneDiagnosticWords.confirmRunsText(runEntries, timeZone: TimeZone(identifier: "UTC")!)
        let run = CpPhoneDiagnosticWords.confirmRun(tap)
        XCTAssertTrue(text.contains("leave · widget · run \(run)"), text)
        XCTAssertTrue(text.contains("intent returned +0.4 s (done)"), text)
        XCTAssertTrue(text.contains("command ended +2.1 s (failed)"), text)
        XCTAssertTrue(text.contains("closed +2.3 s by ownWait (failed)"), text)
        XCTAssertFalse(text.contains("foreground"), "only confirm runs")
        XCTAssertEqual(CpPhoneDiagnosticWords.confirmRunsText([], timeZone: .current), "Confirm runs: none recorded yet")
    }

    // MARK: Privacy

    func testAConfirmRunNamesNoPersonPlaceChargerOrToken() throws {
        // What the card around the run knows, which must never reach the ring or its text.
        let secrets = ["alex@example.com", "alex", "Harbor Garage", "HBR7 - 14 P2", "HBR7-14",
                       "eyJhbGciOiJIUzI1NiJ9.e30.sig", "render-origin", "scope-ha|acct-7"]
        let entries = runEntries + [CpPhoneDiagnosticWords.confirmEnded(.setAuto(.join), end: .unsettled, surface: .liveActivity,
                                                                         tapAt: tap, now: tap.addingTimeInterval(9))]
        let body = String(decoding: try CpPhoneDiagnosticBatch.encode(entries), as: UTF8.self)
        let text = CpPhoneDiagnosticWords.confirmRunsText(entries, timeZone: .current)
        for blob in [body, text] {
            for secret in secrets { XCTAssertFalse(blob.contains(secret), "\(secret) in \(blob)") }
            // No email, no bearer or JWT token, no charger id, no full UUID.
            for pattern in [#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+"#, #"eyJ[A-Za-z0-9_-]+"#, #"(?i)bearer\s"#,
                            #"\b[A-Z]{2,}\d+\s?-\s?\d+"#,
                            #"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"#] {
                XCTAssertNil(blob.range(of: pattern, options: .regularExpression), "\(pattern) in \(blob)")
            }
        }
        // A failure's line is never kept as it is: only its outcome word.
        XCTAssertFalse(body.contains("couldn’t"))
    }
}
