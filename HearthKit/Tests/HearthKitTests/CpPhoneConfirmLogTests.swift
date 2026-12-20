import Foundation
import XCTest
@testable import HearthKit

/// F-96 (#197 folded into the phone's diagnostics): a confirm run in `CpPhoneLog`, keyed by its tap;
/// the draw that closed its step (`confirmDone`) named by the reload hints that asked for it, every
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
        let memory = cpWidgetLeave(CpWidgetDrawMemory(scheduledNext: tap.addingTimeInterval(900)),
                                   CpWidgetReloadHint(.ownWait, at: tap.addingTimeInterval(2)))
        let drawn = draw(memory, at: 2.3, closing: tap)
        XCTAssertEqual(drawn.draw.reason, "ownWait")
        XCTAssertTrue(drawn.draw.closes)
        XCTAssertEqual(CpWidgetReloadHint.Reason.ownWait.rawValue, "ownWait")
        XCTAssertEqual(CpWidgetReloadHint.Reason.intentReturn.rawValue, "intentReturn")
    }

    func testAHintIsSpentOnce() {
        let memory = cpWidgetLeave(CpWidgetDrawMemory(), CpWidgetReloadHint(.intentReturn, at: tap))
        let first = draw(memory, at: 0.4)
        XCTAssertEqual(first.draw.reason, "intentReturn")
        XCTAssertTrue(first.memory.hints.isEmpty)
        // The next draw has no hint left. Every reload the phone asks for leaves one, so an unhinted
        // draw well before the timeline's own reload is the push's (CpPhoneLog's rule), never this hint.
        let second = draw(first.memory, at: 1.0)
        XCTAssertEqual(second.draw.reason, "push")
        XCTAssertTrue(second.memory.hints.isEmpty)
    }

    func testNothingKnownIsTheTimelinesOwnNeverPush() {
        XCTAssertEqual(draw(CpWidgetDrawMemory(), at: 1).draw.reason, "timeline")
        // At or after the timeline's own reload, with no hint: its own read.
        let due = CpWidgetDrawMemory(scheduledNext: tap.addingTimeInterval(30))
        XCTAssertEqual(draw(due, at: 31).draw.reason, "timeline")
    }

    func testAHintDatedAfterTheDrawIsNeitherUsedNorSpent() {
        let memory = cpWidgetLeave(CpWidgetDrawMemory(), CpWidgetReloadHint(.ownWait, at: tap.addingTimeInterval(10)))
        let early = draw(memory, at: 2)
        XCTAssertEqual(early.draw.reason, "timeline")
        XCTAssertEqual(early.memory.hints, memory.hints, "kept for the draw it asks for")
        XCTAssertEqual(draw(early.memory, at: 10.2).draw.reason, "ownWait")
    }

    func testAStaleHintIsDroppedAndNamesNothing() {
        let memory = cpWidgetLeave(CpWidgetDrawMemory(), CpWidgetReloadHint(.foreground, at: tap))
        let late = draw(memory, at: CP_RELOAD_HINT_LIFETIME + 5)
        XCTAssertEqual(late.draw.reason, "timeline")
        XCTAssertTrue(late.memory.hints.isEmpty)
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
        XCTAssertEqual(ended.name, "confirmEnd")
        XCTAssertEqual(ended.state, "accept")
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


/// #272 review: the words survive the ring's own validation; a run closes once whatever its tap's
/// floating point; and the hints are a queue, each draw spending the oldest one dated before it.
final class CpPhoneConfirmLogStorageTests: XCTestCase {
    private func store() -> (CpPhoneDiagnosticsStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (CpPhoneDiagnosticsStore(directory: directory), directory)
    }

    /// Every step a confirm can send, so every command word is checked.
    private static let steps: [CpConfirmStep] = ["join", "accept", "snooze", "unsnooze", "leave", "stop", "still", "done"]
        .map { CpConfirmStep.perform($0) } + [CpDesiredAutoAction.join, .resume, .pause].map { CpConfirmStep.setAuto($0) }
        + [.openExcludedChargers]

    func testEveryNewWordAndReasonSurvivesTheRingsValidation() throws {
        let (ring, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        var sent: [CpPhoneDiagnostic] = []
        for step in Self.steps {
            for end in [CpConfirmSendEnd.done, .failed("x"), .unsettled] {
                sent.append(CpPhoneDiagnosticWords.confirmEnded(step, end: end, surface: .widget, tapAt: now.addingTimeInterval(-3),
                                                                now: now))
            }
        }
        for reason in CpWidgetReloadHint.Reason.allCases.map(\.rawValue) + ["push", "timeline"] {
            for outcome in ["done", "finding", "noAnswer", "failed"] {
                sent.append(CpPhoneDiagnosticWords.confirmClosed(reason: reason, outcome: outcome, tapAt: now.addingTimeInterval(-2),
                                                                 now: now))
            }
        }
        sent.append(CpPhoneDiagnostic(t: now, kind: .intent, name: "confirmAnswer", surface: "widget", outcome: "done", ms: 400,
                                      tapAt: now.addingTimeInterval(-1)))
        for entry in sent { XCTAssertTrue(ring.record(entry, scope: "s", now: now)) }
        let kept = ring.kept().map(\.entry)
        XCTAssertEqual(kept.count, sent.count)
        for (back, entry) in zip(kept, sent) {
            XCTAssertEqual(back.name, entry.name)
            XCTAssertEqual(back.state, entry.state, "\(entry.name) \(entry.state ?? "-")")
            XCTAssertEqual(back.reason, entry.reason)
            XCTAssertEqual(back.outcome, entry.outcome)
            XCTAssertFalse([back.name, back.state, back.reason, back.outcome].compactMap { $0 }.contains { $0.contains("[") },
                           "masked: \(back)")
        }
    }

    func testARunsEntriesThroughTheRingGroupByAnyTapTime() throws {
        var generator = SystemRandomNumberGenerator()
        let (ring, directory) = store()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        var taps: [Date] = []
        for index in 0..<20 {
            let tap = now.addingTimeInterval(-Double(index * 30) - Double.random(in: 0..<1, using: &generator))
            taps.append(tap)
            _ = ring.record(CpPhoneDiagnostic(t: tap.addingTimeInterval(0.4), kind: .intent, name: "confirmAnswer",
                                              surface: "widget", outcome: "done", ms: 400, tapAt: tap), scope: "s", now: now)
            _ = ring.record(CpPhoneDiagnosticWords.confirmEnded(.perform("leave"), end: .done, surface: .widget, tapAt: tap,
                                                                now: tap.addingTimeInterval(2)), scope: "s", now: now)
            _ = ring.record(CpPhoneDiagnosticWords.confirmClosed(reason: "ownWait", outcome: "done", tapAt: tap,
                                                                 now: tap.addingTimeInterval(2.3)), scope: "s", now: now)
        }
        let text = CpPhoneDiagnosticWords.confirmRunsText(ring.kept().map(\.entry), timeZone: .current)
        // Each of the last runs recorded is one block, its three events under it.
        for tap in taps.suffix(CpPhoneDiagnosticWords.confirmRunsShown) {
            let header = "leave · widget · run \(CpPhoneDiagnosticWords.confirmRun(tap))"
            XCTAssertEqual(text.components(separatedBy: header).count - 1, 1, "\(header) in\n\(text)")
        }
        XCTAssertEqual(text.components(separatedBy: "closed +2.3 s by ownWait (done)").count - 1,
                       CpPhoneDiagnosticWords.confirmRunsShown)
    }

    func testARunClosesOnceWhateverItsTapTimeThroughTheStore() {
        var generator = SystemRandomNumberGenerator()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CpWidgetDrawStore(directory: directory)
        for _ in 0..<1_000 {
            let tap = Date(timeIntervalSince1970: Double.random(in: 1_700_000_000..<1_900_000_000, using: &generator))
            let now = tap.addingTimeInterval(2)
            XCTAssertTrue(store.draw(now: now, nextReload: now.addingTimeInterval(900), closing: tap).closes)
            XCTAssertFalse(store.draw(now: now.addingTimeInterval(0.5), nextReload: now.addingTimeInterval(900), closing: tap).closes,
                           "tap \(tap.timeIntervalSince1970) closed twice")
        }
    }

    // MARK: The hint queue

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func draws(_ hints: [CpWidgetReloadHint], at times: [TimeInterval]) -> [String] {
        var memory = hints.reduce(CpWidgetDrawMemory()) { cpWidgetLeave($0, $1) }
        return times.map { time in
            let result = cpWidgetDraw(memory, now: at(time), nextReload: at(time + 900), closing: nil)
            memory = result.memory
            return result.draw.reason
        }
    }

    func testTheSettledPathsIntentReturnNeverOverwritesItsOwnWait() {
        // `.settled`: the wait's reload (ownWait), then the intent's deferred return (intentReturn).
        // WidgetKit merges the two into one draw, named for the wait; the brain's push after it is the push's.
        XCTAssertEqual(draws([CpWidgetReloadHint(.ownWait, at: at(2)), CpWidgetReloadHint(.intentReturn, at: at(2.01))],
                             at: [2.3, 2.6]), ["ownWait", "push"])
    }

    // MARK: Merged reloads (#272 re-review of 8b5c1ab)

    /// Most specific first: the phone's own wait, the intent's return, an intent's ask, then the plug
    /// refresh's reloads (foreground, background refresh, the app).
    private static let precedence: [CpWidgetReloadHint.Reason] =
        [.ownWait, .intentReturn, .intent, .foreground, .backgroundRefresh, .app]

    func testMergedReloadsAreOneDrawAndThePushAfterThemIsThePushs() {
        XCTAssertEqual(draws([CpWidgetReloadHint(.intentReturn, at: at(1)), CpWidgetReloadHint(.ownWait, at: at(1.5))],
                             at: [2, 4]), ["ownWait", "push"])
        XCTAssertEqual(draws([CpWidgetReloadHint(.foreground, at: at(1)), CpWidgetReloadHint(.intent, at: at(1.2)),
                              CpWidgetReloadHint(.intentReturn, at: at(1.4))],
                             at: [2, 4]), ["intentReturn", "push"])
        XCTAssertEqual(draws([CpWidgetReloadHint(.app, at: at(1)), CpWidgetReloadHint(.ownWait, at: at(1.1)),
                              CpWidgetReloadHint(.intent, at: at(1.2))],
                             at: [2, 4, 6]), ["ownWait", "push", "push"])
    }

    func testAMergedDrawIsNamedForItsMostSpecificHintInEitherOrder() {
        XCTAssertEqual(Set(Self.precedence), Set(CpWidgetReloadHint.Reason.allCases), "every reason ranked")
        for (high, a) in Self.precedence.enumerated() {
            for b in Self.precedence[(high + 1)...] {
                for order in [[a, b], [b, a]] {
                    let hints = order.enumerated().map { CpWidgetReloadHint($1, at: at(1 + Double($0) * 0.2)) }
                    XCTAssertEqual(draws(hints, at: [2, 4]), [a.rawValue, "push"], "\(order)")
                }
            }
        }
    }

    func testTheAppsAndTheExtensionsHintsBeforeOneDrawGiveOneLabel() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // Two processes, one App Group file: the app's wait, then the extension's intent return.
        let app = CpWidgetDrawStore(directory: directory)
        let widgetExtension = CpWidgetDrawStore(directory: directory)
        XCTAssertTrue(app.leave(CpWidgetReloadHint(.ownWait, at: at(1))))
        XCTAssertTrue(widgetExtension.leave(CpWidgetReloadHint(.intentReturn, at: at(1.1))))
        XCTAssertEqual(widgetExtension.draw(now: at(1.4), nextReload: at(900), closing: nil).reason, "ownWait")
        XCTAssertEqual(widgetExtension.draw(now: at(3), nextReload: at(900), closing: nil).reason, "push")
    }

    func testADrawSpendsItsHintsAndLeavesOneDatedAfterIt() {
        let memory = [CpWidgetReloadHint(.intent, at: at(1)), CpWidgetReloadHint(.app, at: at(1.5)),
                      CpWidgetReloadHint(.ownWait, at: at(5))].reduce(CpWidgetDrawMemory()) { cpWidgetLeave($0, $1) }
        let first = cpWidgetDraw(memory, now: at(2), nextReload: at(900), closing: nil)
        XCTAssertEqual(first.draw.reason, "intent")
        XCTAssertEqual(first.memory.hints, [CpWidgetReloadHint(.ownWait, at: at(5))], "kept for its own draw")
        XCTAssertEqual(cpWidgetDraw(first.memory, now: at(5.1), nextReload: at(900), closing: nil).draw.reason, "ownWait")
    }

    func testAHintLeftWhileADrawIsInFlightBelongsToTheNextDraw() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CpWidgetDrawStore(directory: directory)
        XCTAssertTrue(store.leave(CpWidgetReloadHint(.ownWait, at: at(1))))
        // WidgetKit asks for a draw at 2; its brain reads take 3 s. The intent's deferred return
        // stamps at 2.5 (its reload asks for the next draw) before this draw is logged at 5.
        XCTAssertTrue(store.leave(CpWidgetReloadHint(.intentReturn, at: at(2.5))))
        XCTAssertEqual(store.draw(now: at(2), nextReload: at(900), closing: nil).reason, "ownWait",
                       "the draw in flight is dated when it was asked for")
        // The draw that reload asked for, at 5.2: named for it, never the push's.
        XCTAssertEqual(store.draw(now: at(5.2), nextReload: at(900), closing: nil).reason, "intentReturn")
        XCTAssertEqual(store.draw(now: at(8), nextReload: at(900), closing: nil).reason, "push")
    }

    func testADrawDelayedFifteenSecondsKeepsItsHintAndLeftoversCannotLinger() {
        XCTAssertEqual(CP_RELOAD_HINT_LIFETIME, 20)
        XCTAssertEqual(draws([CpWidgetReloadHint(.ownWait, at: at(0))], at: [15]), ["ownWait"])
        XCTAssertEqual(draws([CpWidgetReloadHint(.ownWait, at: at(0))], at: [21]), ["timeline"])
    }

    func testTwoReloadsLeaveTwoHintsForTwoDraws() {
        XCTAssertEqual(draws([CpWidgetReloadHint(.ownWait, at: at(1)), CpWidgetReloadHint(.ownWait, at: at(3))],
                             at: [1.2, 3.2]), ["ownWait", "ownWait"])
    }

    func testEachDrawSpendsTheHintsDatedBeforeIt() {
        // A hint dated after the draw waits for its own.
        XCTAssertEqual(draws([CpWidgetReloadHint(.intent, at: at(1)), CpWidgetReloadHint(.ownWait, at: at(5))],
                             at: [2, 5.1]), ["intent", "ownWait"])
    }

    func testTheQueueIsCappedAndItsHintsExpire() {
        let many = (0..<12).map { CpWidgetReloadHint($0 < 4 ? .app : .ownWait, at: at(Double($0))) }
        let memory = many.reduce(CpWidgetDrawMemory()) { cpWidgetLeave($0, $1) }
        XCTAssertEqual(memory.hints.count, CP_RELOAD_HINTS_KEPT)
        XCTAssertEqual(memory.hints.first?.reason, "ownWait", "the oldest dropped first")
        // Past its lifetime a hint names nothing.
        XCTAssertEqual(draws([CpWidgetReloadHint(.ownWait, at: at(0))], at: [CP_RELOAD_HINT_LIFETIME + 1]), ["timeline"])
    }

    func testTheIntentsWhoseReturnWidgetKitRedrawsStampIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let intents = try String(contentsOf: root.appendingPathComponent("Shared/CpConfirmIntents.swift"), encoding: .utf8)
        // Open, Cancel, and every answer (its tooSoon, busy and cancel returns too).
        for marker in ["struct CpConfirmOpenIntent", "struct CpConfirmCancelIntent",
                       "func cpConfirmAnswer(_ surface: CpConfirmSurface"] {
            let start = try XCTUnwrap(intents.range(of: marker), marker)
            XCTAssertTrue(intents[start.upperBound...].prefix(900).contains("noteReload(.intentReturn)"), "\(marker) stamps its return")
        }
        // Check (the widget's refresh key).
        for file in ["Shared/CpWidgetRefreshIntent.swift", "Shared/WidgetRefreshIntent.swift"] {
            let refresh = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(refresh.contains("noteReload(.intentReturn)"), "Check stamps its return: \(file)")
        }
    }
}
