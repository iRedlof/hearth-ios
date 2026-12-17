import Foundation
import Testing
@testable import HearthKit

/// The shared progress model (roadmap "Shared progress spec", Android `WidgetProgress.kt` #53).
@Suite("Widget progress: the step's words, times and held lines")
struct WidgetProgressTests {
    private static let tap = Date(timeIntervalSince1970: 10_000)

    @Test("Every action keeps its agreed expected and no-answer times")
    func timings() {
        #expect(WidgetProgressAction.garageOpen.timing == WidgetProgressTiming(expected: 30, deadline: 60))
        #expect(WidgetProgressAction.garageClose.timing == WidgetProgressTiming(expected: 30, deadline: 60))
        #expect(WidgetProgressAction.lock.timing == WidgetProgressTiming(expected: 8, deadline: 30))
        #expect(WidgetProgressAction.unlock.timing == WidgetProgressTiming(expected: 8, deadline: 30))
    }

    @Test("Each action names itself and what it waits for, as on Android")
    func copy() {
        #expect(WidgetProgressAction.garageOpen.keyWord == "Opening…")
        #expect(WidgetProgressAction.garageClose.keyWord == "Closing…")
        #expect(WidgetProgressAction.lock.keyWord == "Locking…")
        #expect(WidgetProgressAction.unlock.keyWord == "Unlocking…")
        #expect(WidgetProgressAction.garageOpen.word(name: "Garage") == "Opening garage…")
        #expect(WidgetProgressAction.garageClose.word(name: "Side gate") == "Closing garage…")
        #expect(WidgetProgressAction.lock.word(name: "Front Door") == "Locking front door…")
        #expect(WidgetProgressAction.unlock.word(name: "Back Door") == "Unlocking back door…")
        #expect(WidgetProgressAction.garageOpen.waitingLine == "Waiting for the door sensor…")
        #expect(WidgetProgressAction.lock.waitingLine == "Waiting for the lock…")
        #expect(WidgetProgressAction.garageOpen.noAnswerTitle == "No answer from the garage")
        #expect(WidgetProgressAction.unlock.noAnswerTitle == "No answer from the lock")
        #expect(WidgetProgressAction.garageOpen.failedTitle == "Didn't open")
        #expect(WidgetProgressAction.garageClose.failedTitle == "Garage didn't close")
        #expect(WidgetProgressAction.lock.failedTitle == "Didn't lock")
        #expect(WidgetProgressAction.unlock.failedTitle == "Didn't unlock")
        // Every ellipsis is the one character, never three dots.
        for action in WidgetProgressAction.allCases {
            for text in [action.keyWord, action.word(name: "Front Door"), action.waitingLine] {
                #expect(text.hasSuffix("…") && !text.contains("..."))
            }
        }
    }

    @Test("A step is named, says what it waits for from 3 s, then counts up from 10 s")
    func lineCadence() {
        let progress = WidgetProgress(action: .garageOpen, startedAt: Self.tap, name: "Garage")
        #expect(progress.line(now: Self.tap) == .named("Opening garage…"))
        #expect(progress.line(now: Self.tap.addingTimeInterval(2.9)) == .named("Opening garage…"))
        #expect(progress.line(now: Self.tap.addingTimeInterval(3)) == .waiting("Waiting for the door sensor…"))
        #expect(progress.line(now: Self.tap.addingTimeInterval(10)) == .waitingSince("Waiting for the door sensor…", Self.tap))
        // A phone clock behind the tap still names the step.
        #expect(progress.line(now: Self.tap.addingTimeInterval(-5)) == .named("Opening garage…"))
    }

    @Test("The short forms: the key's word, then Confirming…, then Confirming… with the time")
    func shortLine() {
        let progress = WidgetProgress(action: .lock, startedAt: Self.tap, name: "Front Door")
        #expect(progress.shortLine(now: Self.tap) == .named("Locking…"))
        #expect(progress.shortLine(now: Self.tap.addingTimeInterval(4)) == .waiting("Confirming…"))
        #expect(progress.shortLine(now: Self.tap.addingTimeInterval(12)) == .waitingSince("Confirming…", Self.tap))
    }

    @Test("The garage works for a whole minute before no answer; the lock for 30 s")
    func deadlines() {
        let garage = WidgetProgress(action: .garageOpen, startedAt: Self.tap, name: "Garage")
        #expect(garage.phase(now: Self.tap.addingTimeInterval(25)) == .working)
        #expect(garage.phase(now: Self.tap.addingTimeInterval(59.9)) == .working)
        #expect(garage.phase(now: Self.tap.addingTimeInterval(60)) == .noAnswer)
        let lock = WidgetProgress(action: .lock, startedAt: Self.tap, name: "Front Door")
        #expect(lock.phase(now: Self.tap.addingTimeInterval(29.9)) == .working)
        #expect(lock.phase(now: Self.tap.addingTimeInterval(30)) == .noAnswer)
    }

    @Test("While it works it is drawn at most a second before its deadline, never as no answer")
    func drawnTime() {
        let garage = WidgetProgress(action: .garageOpen, startedAt: Self.tap, name: "Garage")
        #expect(garage.drawnTime(now: Self.tap.addingTimeInterval(20)) == Self.tap.addingTimeInterval(20))
        #expect(garage.drawnTime(now: Self.tap.addingTimeInterval(59.5)) == Self.tap.addingTimeInterval(59))
    }

    @Test("The ring runs from the tap to the deadline; the travel bar over the expected 30 s")
    func ringAndTravel() {
        let garage = WidgetProgress(action: .garageOpen, startedAt: Self.tap, name: "Garage")
        #expect(garage.ring == Self.tap...Self.tap.addingTimeInterval(60))
        #expect(garage.travel == Self.tap...Self.tap.addingTimeInterval(30))
    }

    @Test("Redraws are the line changes and the deadline only, after now")
    func redrawDates() {
        let lock = WidgetProgress(action: .lock, startedAt: Self.tap, name: "Front Door")
        #expect(lock.redrawDates(now: Self.tap) == [3, 10, 30].map { Self.tap.addingTimeInterval($0) })
        #expect(lock.redrawDates(now: Self.tap.addingTimeInterval(5)) == [10, 30].map { Self.tap.addingTimeInterval($0) })
        #expect(lock.redrawDates(now: Self.tap.addingTimeInterval(31)).isEmpty)
    }

    @Test("Each held outcome has its own words, longest first, and its key says what it does")
    func heldLines() {
        #expect(widgetHeldLine(.garageOpen, .noAnswer).forms
                == ["No answer from the garage · Check again", "No answer from the garage", "No answer"])
        #expect(widgetHeldLine(.garageOpen, .noAnswer).key == .checkAgain)
        #expect(widgetHeldLine(.garageOpen, .refused).forms == ["Didn't open · Try again", "Didn't open"])
        #expect(widgetHeldLine(.garageClose, .refused).forms == ["Garage didn't close · Try again", "Garage didn't close", "Didn't close"])
        #expect(widgetHeldLine(.garageOpen, .refused).key == .tryAgain)
        #expect(widgetHeldLine(.lock, .noAnswer).forms
                == ["No answer from the lock · Check again", "No answer from the lock", "No answer"])
        #expect(widgetHeldLine(.lock, .stillMoving).forms == ["Still locking · Check again", "Still locking"])
        #expect(widgetHeldLine(.unlock, .stillMoving).forms == ["Still unlocking · Check again", "Still unlocking"])
        #expect(widgetHeldLine(.lock, .stillMoving).key == .checkAgain)
        #expect(widgetHeldLine(.lock, .refused).forms == ["Didn't lock · Try again", "Didn't lock"])
        #expect(widgetHeldLine(.lock, .wrongEnd).forms == ["Didn't lock · Try again", "Didn't lock"])
        #expect(widgetHeldLine(.unlock, .wrongEnd).forms == ["Didn't unlock · Try again", "Didn't unlock"])
        #expect(widgetHeldLine(.lock, .jammed).forms == ["Lock jammed · Try again", "Lock jammed"])
        #expect(widgetHeldLine(.unlock, .jammed).forms == ["Lock jammed · Try again", "Lock jammed"])
        #expect(widgetHeldLine(.lock, .jammed).key == .tryAgain)
    }

    @Test("Past its window a failed Unlock's line drops Try again and its key is the row's own")
    func unlockRetryClosesAfterItsWindow() {
        #expect(widgetHeldLine(.unlock, .jammed, retryOpen: false).forms == ["Lock jammed"])
        #expect(widgetHeldLine(.unlock, .jammed, retryOpen: false).key == .rowAction)
        #expect(widgetHeldLine(.unlock, .refused, retryOpen: false).forms == ["Didn't unlock"])
        // A Lock's Try again never expires, and a Check again is not a retry.
        #expect(widgetHeldLine(.lock, .jammed, retryOpen: false).key == .tryAgain)
        #expect(widgetHeldLine(.unlock, .noAnswer, retryOpen: false).key == .checkAgain)
        #expect(HearthKit.unlockRetryWindow == 30)
    }

    @Test("Kept phrases never break: their spaces are no-break spaces, the separator's are not")
    func keptPhrases() {
        let kept = widgetKeepPhrases("No answer from the lock · Check again")
        #expect(kept == "No\u{00A0}answer from the lock · Check\u{00A0}again")
        #expect(widgetKeepPhrases("Lock jammed · Try again") == "Lock\u{00A0}jammed · Try\u{00A0}again")
        #expect(widgetKeepPhrases("Still unlocking · Check again") == "Still\u{00A0}unlocking · Check\u{00A0}again")
        #expect(widgetKeepPhrases("Didn't lock · Try again") == "Didn't\u{00A0}lock · Try\u{00A0}again")
        // VoiceOver reads the same words: only the spaces inside the phrases change.
        #expect(kept.replacingOccurrences(of: "\u{00A0}", with: " ") == "No answer from the lock · Check again")
        #expect(widgetKeepPhrases("Opening garage…") == "Opening garage…")
    }

    @Test("Each held outcome survives a round trip through the App Group record")
    func outcomeCodable() throws {
        for outcome in WidgetHeldOutcome.allCases {
            let data = try JSONEncoder().encode(outcome)
            #expect(try JSONDecoder().decode(WidgetHeldOutcome.self, from: data) == outcome)
        }
    }
}

/// The Alarm card's progress timeline: entries, not reloads (WidgetKit draws nothing while an
/// intent runs), and a deadline entry that draws no answer even if the extension's wait was ended.
@Suite("Alarm progress timeline")
struct AlarmProgressTimelineTests {
    private static let tap = Date(timeIntervalSince1970: 1_800_000_000)
    private static let config = HaConfig(baseUrl: "https://home.example", token: "fixture",
        entityId: "alarm_control_panel.home", lockId: "lock.front", lockName: "Front Door",
        doorIdsJson: "[]", doorsChosen: true, garageId: "cover.garage")
    private static let garage = HaStateReading(entityID: "cover.garage",
        json: #"{"entity_id":"cover.garage","state":"closed","attributes":{"device_class":"garage","supported_features":11}}"#,
        checkedAt: tap.addingTimeInterval(-5))

    @Test("A running garage step: entries at 3 s, 10 s and its 60 s deadline; a read after its expected 30 s, then after the deadline")
    func garageEntries() {
        var operation = DoorOperation(entityID: "cover.garage", action: "open", startedAt: Self.tap)
        operation.duplicateTapAt = Self.tap.addingTimeInterval(1)
        let context = HaStoreSnapshot(config: Self.config, scope: "scope", readings: ["cover.garage": Self.garage],
                                      doorOperation: operation)
        let timeline = alarmProgressTimeline(context, now: Self.tap)
        #expect(timeline.redraws == [3, 5, 10, 60].map { Self.tap.addingTimeInterval($0) })
        #expect(timeline.reloadAt == Self.tap.addingTimeInterval(31))
        #expect(alarmProgressTimeline(context, now: Self.tap.addingTimeInterval(32)).reloadAt == Self.tap.addingTimeInterval(62))
        // The deadline entry draws no answer with Check again, from the same record.
        let atDeadline = alarmStoredSnapshot(context, now: Self.tap.addingTimeInterval(60)).garage
        #expect(atDeadline?.held?.forms.first == "No answer from the garage · Check again")
        #expect(atDeadline?.progress == nil)
    }

    @Test("A held failed Unlock redraws once just after its Try again window; a settled card has no entries")
    func unlockWindowEntry() {
        var operation = AlarmOperation(entityID: "lock.front", action: "unlock", startedAt: Self.tap, error: "Lock jammed · Try again")
        operation.outcome = .jammed
        operation.endedAt = Self.tap.addingTimeInterval(30)
        let held = HaStoreSnapshot(config: Self.config, scope: "scope", alarmOperation: operation)
        let timeline = alarmProgressTimeline(held, now: Self.tap.addingTimeInterval(31))
        #expect(timeline.redraws == [Self.tap.addingTimeInterval(60.5)])
        #expect(timeline.reloadAt == nil)
        #expect(alarmProgressTimeline(HaStoreSnapshot(config: Self.config, scope: "scope"), now: Self.tap)
                == AlarmProgressTimeline(redraws: [], reloadAt: nil))
    }
}

/// A step's intent returns once its one service call is on its way, not when HA replies.
@Suite("A blocking service call doesn't keep the ring off the widget")
struct WidgetSendMarkingEarlyTests {
    @Test("A send HA holds is marked sent while it is still in flight, and still runs to its own end")
    func slowSendMarksEarly() async throws {
        let marks = MarkLog()
        try await widgetSendMarkingEarly(after: .milliseconds(250), sleep: { _ in }, {
            // HA holds the call: it returns only once the mark has come (or after 5 s, failing).
            for _ in 0..<500 where await marks.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            await marks.add("send-returned", .zero)
        }, mark: { await marks.add("mark", .zero) })
        #expect(await marks.entries.map(\.0) == ["mark", "send-returned"])
        #expect(widgetStepSentAfter == .milliseconds(250))
    }

    @Test("A refusal is the send's own error; a fast send isn't marked by the timer after it ended")
    func refusalAndFastSend() async throws {
        let marks = MarkLog()
        await #expect(throws: HaError.self) {
            try await widgetSendMarkingEarly(after: .milliseconds(200), { throw HaError("Refused") },
                                             mark: { await marks.add("mark", .zero) })
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await marks.entries.isEmpty)
    }
}

private actor MarkLog {
    var entries: [(String, Duration)] = []
    func add(_ name: String, _ at: Duration) { entries.append((name, at)) }
}
