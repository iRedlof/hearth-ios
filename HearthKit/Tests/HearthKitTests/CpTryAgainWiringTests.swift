import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-416: what the app does around the rules (`Shared`), which no package test can run: its source is read.
@Suite struct CpTryAgainWiringTests {
    private static func source(_ path: String) throws -> String {
        try String(contentsOf: CpLayoutCopyGuardTests.root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The text from `start` to the next top-level function's end.
    private static func body(_ start: String, in text: String) throws -> String {
        let rest = try #require(text.components(separatedBy: start).dropFirst().first, "\(start)")
        return try #require(rest.components(separatedBy: "\n}\n").first)
    }

    /// Each of `parts` is in `text`, in this order.
    private static func inOrder(_ parts: [String], in text: String) {
        var from = text.startIndex
        for part in parts {
            guard let found = text.range(of: part, range: from..<text.endIndex) else { Issue.record("missing or out of order: \(part)"); return }
            from = found.upperBound
        }
    }

    private static func answer() throws -> String { try body("func cpConfirmAnswer(", in: source("Shared/CpConfirmIntents.swift")) }
    private static func lateOrigin() throws -> String { try body("func cpConfirmLateOrigin(", in: source("Shared/CpConfirmIntents.swift")) }

    @Test func aLateTryAsksTheBrainBeforeItSends() throws {
        Self.inOrder(["let earlier = CpPendingConfirmStore.load(surface)", "CpPendingConfirmStore.answer(surface",
                      "if let earlier, cpLateTryIsLate(earlier, now: tapAt) {", "await cpConfirmLateOrigin(chosen.step, earlier: earlier",
                      "else { return }", "origin = checked", "CpConfirmHandoff.send(chosen.step, origin: origin,"], in: try Self.answer())
        Self.inOrder(["await CpBrainViewCache.read()", "?.sending?.runId == runId else { return nil }", "cpLateTryCheck(step, origin: earlier.origin",
                      "case .same(let origin): return origin", "case .gone: await cpConfirmClose(", "return nil"], in: try Self.lateOrigin())
    }

    @Test func aStopTriedAgainIsSentForItsFirstSession() throws {
        Self.inOrder(["cpStopAgainOrigin(chosen.step, origin: origin, failure: tried.failure, first: first) else",
                      "return await cpConfirmClose(surface, token: token)", "origin = named",
                      "CpConfirmHandoff.send(chosen.step, origin: origin,"], in: try Self.answer())
    }

    @Test func aStopTriedAgainIsMarkedBeforeAnythingIsSent() throws {
        Self.inOrder(["CpPendingConfirmStore.answer(surface",
                      "if chosen.step == .perform(\"stop\"), let first { CpBrainCommands.triesStopAgain(first.requestId) }",
                      "CpBrainCommands.requestRow(sending.requestId)", "CpConfirmHandoff.send("], in: try Self.answer())
    }

    @Test func aFailedReadIsNoReading() throws {
        #expect(try Self.lateOrigin().contains("reading: read?.failure == nil ? read?.record : nil)"), "never the kept, older answer")
    }

    @Test func anUnreadBrainPutsTheStepBack() throws {
        Self.inOrder(["case .unread:", "try CpPendingConfirmStore.save(earlier)", "drawFailed(", "return nil"], in: try Self.lateOrigin())
    }

    @Test func aRunsEndIsRecordedThenDrawn() throws {
        let settle = try Self.body("func cpConfirmSettle(", in: Self.source("Shared/CpConfirmIntents.swift"))
        Self.inOrder(["CpPendingConfirmStore.finish(surface", "cpLiveSettled(settled, phase: CpPendingConfirmStore.load(surface)",
                      "case .close: await cpConfirmClose(surface, token: token)", "case .failed(let line): await CpLiveActivityController.drawFailed(",
                      "case .redraw: await CpLiveActivityController.drawRun(token: token)"], in: settle)
    }

    @Test func everyReadingIsHeldAgainstTheLastCommand() throws {
        #expect(try Self.source("Shared/CpBrainViewCache.swift").contains("if let reading = result?.record { CpBrainCommands.note(reading) }"))
        #expect(try Self.source("Shared/CpBrainCommands.swift").contains("before: CpBrainViewCache.current()?.state)"), "a snooze's own end is kept")
    }

    /// The brain sends no code for these two ends, only its words. A brain that says them differently would bring "Couldn't …" back.
    @Test func theBrainsNoteOnAnEndedSessionIsMatchedWordForWord() throws {
        #expect(try Self.source("brain/Sources/BrainCore/Runtime/CpActionCall.swift").contains("sessionChanged = \"\(CpBrainCommandText.sessionChanged)\""))
    }

    @Test func theBrainsNoteOnAnUnreadResultIsMatchedWordForWord() throws {
        #expect(try Self.source("brain/Sources/BrainCore/Runtime/BrainActions.swift").contains("couldNotConfirm = \"\(CpBrainText.confirmedNotRead)\""))
    }

    @Test func aLateStopTheBrainNoLongerAllowsSendsNothing() throws {
        let session = try #require(HaBrainStopTarget(object: ["sessionId": NSNumber(value: 7)]))
        let target = HaBrainTarget(phase: "CHARGING", stationIds: .value([101]), deviceId: .value(101), port: .value(1), startMs: .value(1_799_999_985_000))
        let origin = try #require(CpBrainKeyOrigin(scope: CpBrainFixture.scope, target: target).encoded), now = CpBrainFixture.t0
        func check(_ canStop: Bool?) -> CpLateTry {
            let state = CpBrainFixture.offered
            return cpLateTryCheck(.perform("stop"), origin: origin, sentStop: session, done: false,
                                  reading: CpBrainViewRecord(scope: CpBrainFixture.scope, brainNow: now, state: state,
                                                             display: CpBrainFixture.iPhoneDisplay(state), observedAt: now, requestedAt: now,
                                                             receivedAt: now, target: target, canStop: canStop, stopTarget: session))
        }
        #expect(check(false) == .gone && check(nil) == .gone)
        guard case .same = check(true) else { Issue.record("allowed: it is sent"); return }
    }
}
