import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-416: once a reading made after the command shows what was asked, "No answer yet · may still go through" goes at once.
/// A reading that still shows the old state, one from before the command, or one that can't tell leaves it.
@Suite struct CpBrainCommandShownTests {
    private typealias F = CpBrainFixture
    private static let sentAt = F.t0
    private static let id = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let offerEnds = F.t0.addingTimeInterval(165)

    private static func inLine(_ phase: String, from: TimeInterval? = nil, to: TimeInterval = 0, autoOn: Bool = false,
                               deviceId: Int64 = 101, charging: CpCharging? = nil) -> CpState {
        let ms = Int64(F.t0.timeIntervalSince1970) * 1000
        let offer = from.map { CpOffer(deviceId: deviceId, port: 1, charger: "MG-29 P3", untilMs: ms + Int64(to) * 1000, startMs: ms + Int64($0) * 1000) }
        return F.state(.inLine(place: 3, state: phase, stations: 4, offer: offer, auto: false), autoOn: autoOn, charging: charging)
    }

    private static let session = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 65, canStop: true)

    /// The brain's answer asked for at `asked`, on a reading `age` old, the phone's clock `skew` ahead of the brain's.
    private static func reading(_ state: CpState?, asked: TimeInterval = 20, age: TimeInterval = 5, skew: TimeInterval = 0) -> CpBrainViewRecord {
        let phone = F.t0.addingTimeInterval(asked), brain = phone.addingTimeInterval(-skew)
        return CpBrainViewRecord(scope: F.scope, brainNow: brain, state: state, display: F.iPhoneDisplay(state ?? F.state(.notQueued), now: brain),
                                 observedAt: brain.addingTimeInterval(-age), requestedAt: phone, receivedAt: phone)
    }

    private static func command(_ name: String, word: String? = nil, failure: String? = CpBrainCommandText.timeout,
                                deadlineBefore: Date? = offerEnds) -> CpBrainCommandFeedback {
        let request = CpBrainCommandRequest(word: word ?? name, minutes: nil, feedbackName: name)
        let target = ["accept", "snooze"].contains(name) ? CpBrainCommandTests.offerTarget : nil
        return CpBrainCommandFeedback(scope: F.scope, command: name, requestId: id, startedAt: sentAt,
                                      endedAt: failure == nil ? nil : sentAt.addingTimeInterval(15), failure: failure, done: false,
                                      sent: .init(request, target: target), deadlineBefore: deadlineBefore)
    }

    struct Case: Sendable, CustomTestStringConvertible {
        let command: String, shown: [CpState], notShown: [CpState]
        var word: String? = nil
        var testDescription: String { word ?? command }
    }

    static let cases: [Case] = [
        Case(command: "join", shown: [inLine("WAITING"), inLine("ACCEPT_PENDING", from: 5, to: 300)],
             notShown: [F.state(.notQueued), inLine("UNKNOWN"), F.state(.notQueued, signedOut: true)]),
        Case(command: "join", shown: [inLine("WAITING", autoOn: true)], notShown: [inLine("WAITING")], word: "joinAuto"),
        Case(command: "leave", shown: [F.state(.notQueued)],
             notShown: [inLine("WAITING"), inLine("UNKNOWN"), F.state(.notQueued, charging: session), F.state(.notQueued, signedOut: true), F.state(.notQueued, needsReauth: true)]),
        Case(command: "accept", shown: [inLine("PENDING_PLUG_IN", from: 8, to: 600), inLine("CHARGING", charging: session)],
             notShown: [F.offered, inLine("PENDING_PLUG_IN", from: 8, to: 600, deviceId: 202), inLine("WAITING")]),
        // Snoozed until later than the offer ran. Not ChargePoint's own 30-minute pass after an offer nobody answered.
        Case(command: "snooze", shown: [inLine("PASS", from: 5, to: 905), inLine("PASS", from: 5, to: 1805)],
             notShown: [F.offered, inLine("PASS", from: 5, to: 165), inLine("PASS", from: 165, to: 1965), inLine("PASS"), inLine("WAITING")]),
        Case(command: "rejoin", shown: [inLine("WAITING"), inLine("ACCEPT_PENDING", from: 5, to: 300)],
             notShown: [inLine("PASS", from: 5, to: 905), F.state(.notQueued)]),
        Case(command: "stop", shown: [F.state(.notQueued), inLine("WAITING")],
             notShown: [inLine("CHARGING", charging: session), inLine("CHARGING"), inLine("UNKNOWN")]),
        Case(command: "auto", shown: [inLine("WAITING", autoOn: true)], notShown: [inLine("WAITING")]),
        Case(command: "autoOff", shown: [inLine("WAITING")], notShown: [inLine("WAITING", autoOn: true)]),
        // No reading can tell the answer to ChargePoint's question from the question running out: the line stays its 5 minutes.
        Case(command: "still", shown: [], notShown: [inLine("CHARGING", charging: session), inLine("WAITING"), F.state(.notQueued)]),
        Case(command: "done", shown: [], notShown: [inLine("WAITING"), F.state(.notQueued)]),
    ]

    @Test(arguments: cases) func onlyAReadingThatShowsWhatWasAskedClearsTheLine(_ each: Case) {
        for failure in [CpBrainCommandText.timeout, CP_ACTION_UNCERTAIN] {
            let command = Self.command(each.command, word: each.word, failure: failure)
            for (states, clears) in [(each.shown, true), (each.notShown, false)] {
                for state in states {
                    let reading = Self.reading(state)
                    let card = CpBrainCard.actionable(reading, feedback: command, now: Self.sentAt.addingTimeInterval(30))
                    let says = card.statusLine == cpCardNoAnswerCaption || card.sub == cpCardNoAnswerCaption
                    #expect(says == !clears, "\(each.testDescription): \(state.waitlist)")
                    #expect(CpBrainCard.unanswered(reading, feedback: command, now: Self.sentAt.addingTimeInterval(30)) == says, "the flag goes with the words")
                    #expect(command.showing(reading).done == clears)
                }
            }
        }
    }

    @Test func aReadingFromBeforeTheCommandClearsNothingWhateverThePhonesClockSays() {
        let left = F.state(.notQueued), command = Self.command("leave")
        for skew in [-600.0, 0, 600] {
            #expect(command.isShown(by: Self.reading(left, asked: 20, age: 5, skew: skew)))
            #expect(!command.isShown(by: Self.reading(left, asked: 20, age: 25, skew: skew)), "read before the tap, asked for after it")
            #expect(!command.isShown(by: Self.reading(left, asked: -1, age: 0, skew: skew)))
            #expect(!command.isShown(by: Self.reading(left, asked: 5, age: 5, skew: skew)), "whole seconds: too close to tell")
        }
        #expect(!Self.command("auto").isShown(by: Self.reading(Self.inLine("WAITING", autoOn: true), asked: -1, age: 0)))
        #expect(Self.command("auto").isShown(by: Self.reading(Self.inLine("WAITING", autoOn: true), asked: 2, age: 90)), "Auto is the brain's own setting")
        #expect(!command.isShown(by: Self.reading(nil)))
        let elsewhere = CpBrainCommandFeedback(scope: "another", command: "leave", requestId: Self.id, startedAt: Self.sentAt,
                                               endedAt: nil, failure: nil, done: false)
        #expect(!elsewhere.isShown(by: Self.reading(left)))
    }

    @Test func withoutTheOffersOwnEndASnoozeCannotBeShown() {
        #expect(!Self.command("snooze", deadlineBefore: nil).isShown(by: Self.reading(Self.inLine("PASS", from: 5, to: 905))))
        // A hold that ran longer than the snooze does: the end isn't later, so the line stays.
        let hold = Self.command("snooze", deadlineBefore: Self.sentAt.addingTimeInterval(840))
        #expect(!hold.isShown(by: Self.reading(Self.inLine("PASS", from: 5, to: 605))))
        #expect(hold.isShown(by: Self.reading(Self.inLine("PASS", from: 5, to: 905))))
    }

    /// Kept: a later reading of another state doesn't bring the line back, and the same key is a new request again.
    @Test func whatAReadingShowedIsKept() throws {
        let store = Self.store()
        let sent = CpBrainCommandFeedback.Sent(CpBrainCommandRequest(word: "leave", minutes: nil, feedbackName: "leave"), target: nil)
        try store.begin(scope: F.scope, command: "leave", requestId: Self.id, sent: sent, at: Self.sentAt)
        try store.finish(requestId: Self.id, result: .failed(CpBrainCommandText.timeout), at: Self.sentAt.addingTimeInterval(15))
        let soon = Self.sentAt.addingTimeInterval(40)
        #expect(store.earlierRequestId(scope: F.scope, for: sent, now: soon) == Self.id)
        try store.note(Self.reading(Self.inLine("WAITING")))
        #expect(store.current(scope: F.scope) != nil, "still in line: nothing shown yet")
        try store.note(Self.reading(F.state(.notQueued)))
        #expect(store.current(scope: F.scope) == nil && store.latest(scope: F.scope)?.done == true)
        #expect(store.earlierRequestId(scope: F.scope, for: sent, now: soon) == nil)
        try store.finish(requestId: Self.id, result: .failed(CP_ACTION_UNCERTAIN), at: soon)
        #expect(store.latest(scope: F.scope)?.done == true, "a late unknown end changes nothing")
    }

    /// A reading can show it while the phone still waits. The running look keeps its own end; only the unknown one is replaced.
    @Test func aReadingDuringTheWaitCountsOnceTheEndIsUnknown() throws {
        for (end, line) in [(CpBrainCommandText.timeout, nil), (CP_ACTION_UNCERTAIN, nil), ("Not in line", "Not in line")] as [(String, String?)] {
            let store = Self.store()
            try store.begin(scope: F.scope, command: "leave", requestId: Self.id, at: Self.sentAt)
            try store.note(Self.reading(F.state(.notQueued), asked: 8, age: 2))
            #expect(store.latest(scope: F.scope)?.done == false && store.latest(scope: F.scope)?.isRunning == true)
            try store.finish(requestId: Self.id, result: .failed(end), at: Self.sentAt.addingTimeInterval(15))
            #expect(store.latest(scope: F.scope)?.done == (line == nil) && store.latest(scope: F.scope)?.failure == line)
        }
        // Its process died before any end: past the wait, no line and no "No answer" on the step.
        let store = Self.store()
        try store.begin(scope: F.scope, command: "leave", requestId: Self.id, at: Self.sentAt)
        try store.note(Self.reading(F.state(.notQueued), asked: 8, age: 2))
        let feedback = try #require(store.current(scope: F.scope))
        let sending = CpConfirmSending(answer: "perform:leave", requestIds: [Self.id], runId: "run", startedAt: Self.sentAt)
        let display = F.iPhoneDisplay(Self.inLine("WAITING"))
        #expect(feedback.applied(to: display, now: sending.deadline) == display)
        #expect(cpConfirmSendPhase(sending, feedback: feedback, now: sending.deadline) == .done)
        #expect(cpConfirmSendPhase(sending, feedback: feedback, now: sending.deadline.addingTimeInterval(-1)) == .loading)
    }

    /// Try again sends the same request again: the offer's end is still the one from before the first try.
    @Test func theSameRequestAgainKeepsTheOffersOwnEnd() throws {
        let store = Self.store(), snoozed = Self.inLine("PASS", from: 5, to: 905)
        try store.begin(scope: F.scope, command: "snooze", requestId: Self.id, at: Self.sentAt, before: F.offered)
        #expect(store.latest(scope: F.scope)?.deadlineBefore == Self.offerEnds)
        try store.begin(scope: F.scope, command: "snooze", requestId: Self.id, at: Self.sentAt.addingTimeInterval(60), before: snoozed)
        #expect(store.latest(scope: F.scope)?.deadlineBefore == Self.offerEnds)
        #expect(store.latest(scope: F.scope)?.isShown(by: Self.reading(snoozed, asked: 80)) == true)
        try store.begin(scope: F.scope, command: "snooze", requestId: "another", at: Self.sentAt.addingTimeInterval(90), before: snoozed)
        #expect(store.latest(scope: F.scope)?.deadlineBefore == Self.sentAt.addingTimeInterval(905))
    }

    private static func store() -> CpBrainCommandFeedbackStore {
        CpBrainCommandTests.feedbackStore(FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-shown-\(UUID().uuidString)", isDirectory: true))
    }
}
