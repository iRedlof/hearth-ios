import Foundation
import Testing
@testable import HearthKit

/// The in-widget two-step (owner, 2026-12-11): a ChargePoint key's first tap only opens its confirm
/// or choice step on that surface, bound to the exact target the key was drawn with; only a second
/// tap on that step, within its lifetime, sends anything, and it sends to that captured target.
@Suite("ChargePoint in-widget confirm (two-step)")
struct CpPendingConfirmTests {
    static let opened = Date(timeIntervalSince1970: 1_800_000_000)
    static let origin = "origin-at-first-tap"
    static let token = "token-1"
    static let context = CpConfirmContext(site: "Main garage", address: "1 Main St", chargers: 4, snoozesLeft: 1,
                                          autoArmed: false, charger: "SEA41-29")

    static func request(_ kind: CpConfirmKind, mode: CpDesiredAutoAction? = nil,
                        origin: String = origin) throws -> CpConfirmRequest {
        try #require(CpConfirmRequest(kind: kind, origin: origin, autoMode: mode))
    }

    static func open(_ kind: CpConfirmKind, mode: CpDesiredAutoAction? = nil,
                     surface: CpConfirmSurface = .widget, token: String = token) throws -> CpPendingConfirm {
        cpOpenPendingConfirm(try request(kind, mode: mode), surface: surface, context: context,
                             token: token, now: opened)
    }

    static func answer(_ record: CpPendingConfirm?, _ answer: CpConfirmAnswer, after age: TimeInterval = 2,
                       surface: CpConfirmSurface = .widget, token: String = token) -> CpPendingConfirmOutcome {
        cpPendingConfirmAnswer(record, surface: surface, token: token, answer: answer,
                               now: opened.addingTimeInterval(age))
    }

    // MARK: Opening

    @Test func theFirstTapOpensTheStepWithTheSheetsWordsAndAnExpiryAboutTenSecondsAhead() throws {
        let record = try Self.open(.accept)
        #expect(record.surface == .widget)
        #expect(record.request == (try Self.request(.accept)))
        #expect(record.origin == Self.origin)
        #expect(record.token == Self.token)
        #expect(record.openedAt == Self.opened)
        #expect(record.expiresAt == Self.opened.addingTimeInterval(CP_PENDING_CONFIRM_SECONDS))
        #expect(CP_PENDING_CONFIRM_SECONDS == 10)
        let sheet = cpConfirmContent(try Self.request(.accept), context: Self.context, now: Self.opened)
        #expect(record.content == sheet)
        #expect(record.content.title == "Accept SEA41-29?")
    }

    /// Opening a step sends nothing: no outcome exists until an answer is given.
    @Test func noActionWithoutTheSecondTap() throws {
        let record = try Self.open(.leave)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: Self.opened.addingTimeInterval(1)) == record)
        // The only way to a command is an answer naming this step; nothing else returns `.send`.
        for age in [0.0, 1, 5, 9.9] {
            #expect(cpPendingConfirmShown(record, surface: .widget, now: Self.opened.addingTimeInterval(age)) != nil)
        }
        #expect(Self.answer(nil, .choose(.perform("leave"))) == .notCurrent)
    }

    // MARK: The step each key draws (the same titles and buttons as the sheets)

    @Test func eachStepHasTheSheetsButtonsInTheirOrder() throws {
        func titles(_ kind: CpConfirmKind, _ mode: CpDesiredAutoAction? = nil) throws -> [String] {
            cpPendingConfirmButtons(try Self.open(kind, mode: mode).content).map(\.title)
        }
        #expect(try titles(.join) == ["Auto-run", "Join", "Cancel"])
        #expect(try titles(.snooze) == ["10 min", "30 min", "60 min", "Cancel"])
        #expect(try titles(.accept) == ["Not yet", "Accept"])
        #expect(try titles(.leave) == ["Cancel", "Leave"])
        #expect(try titles(.unsnooze) == ["Cancel", "Rejoin"])
        #expect(try titles(.stop) == ["Cancel", "Stop"])
        #expect(try titles(.auto, .join) == ["Cancel", "Join & start auto"])
        #expect(try titles(.auto, .resume) == ["Cancel", "Resume auto"])
        #expect(try titles(.auto, .pause) == ["Cancel", "Stop auto"])
    }

    @Test func cancelAndDestructiveButtonsAreMarked() throws {
        let leave = cpPendingConfirmButtons(try Self.open(.leave).content)
        #expect(leave.map(\.answer) == [.cancel, .choose(.perform("leave"))])
        #expect(leave.map(\.destructive) == [false, true])
        let accept = cpPendingConfirmButtons(try Self.open(.accept).content)
        #expect(accept.map(\.answer) == [.cancel, .choose(.perform("accept"))])
        #expect(accept.map(\.destructive) == [false, false])
        let snooze = cpPendingConfirmButtons(try Self.open(.snooze).content)
        #expect(snooze.map(\.answer) == [.choose(.perform("snooze", snoozeMinutes: 10)),
                                         .choose(.perform("snooze", snoozeMinutes: 30)),
                                         .choose(.perform("snooze", snoozeMinutes: 60)), .cancel])
        #expect(snooze.map(\.isPrimary) == [true, true, true, false])
        #expect(accept.map(\.isPrimary) == [false, true])
        #expect(leave.map(\.isPrimary) == [false, false], "Leave is the alert key, never orange")
    }

    /// Join (owner, 2026-12-12): [Auto-run] orange, [Join] the quiet grey key, [Cancel]; each sends
    /// what "Join & auto-run" and "Just join" sent.
    @Test func joinsAutoRunIsThePrimaryAndJoinTheQuietKey() throws {
        let join = cpPendingConfirmButtons(try Self.open(.join).content)
        #expect(join.map(\.title) == ["Auto-run", "Join", "Cancel"])
        #expect(join.map(\.answer) == [.choose(.setAuto(.join)), .choose(.perform("join")), .cancel])
        #expect(join.map(\.isPrimary) == [true, false, false])
        #expect(join.map(\.quiet) == [false, true, false])
        #expect(join.map(\.isChoice) == [true, true, false])
        #expect(join.map(\.destructive) == [false, false, false])
    }

    @Test func aStepSavedWithoutTheQuietFlagStillReads() throws {
        // A record an older build wrote (no "quiet" on its choices) reads with every choice primary.
        let data = try JSONEncoder().encode(try Self.open(.join))
        var root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var content = try #require(root["content"] as? [String: Any])
        let choices = try #require(content["choices"] as? [[String: Any]])
        content["choices"] = choices.map { $0.filter { $0.key != "quiet" } }
        root["content"] = content
        let read = try JSONDecoder().decode(CpPendingConfirm.self, from: JSONSerialization.data(withJSONObject: root))
        #expect(read.content.choices.map(\.quiet) == [false, false])
        #expect(read.content.choices.map(\.step) == [.setAuto(.join), .perform("join")])
    }

    // MARK: The second tap

    @Test func theSecondTapSendsToTheTargetCapturedAtTheFirstTap() throws {
        let record = try Self.open(.accept)
        // The answer carries no origin of its own: whatever the card says by then, the captured one is sent.
        #expect(Self.answer(record, .choose(.perform("accept"))) == .send(.perform("accept"), origin: Self.origin))
    }

    @Test func eachChoiceOfAStepSendsItsOwnCommand() throws {
        let join = try Self.open(.join)
        #expect(Self.answer(join, .choose(.setAuto(.join))) == .send(.setAuto(.join), origin: Self.origin))
        #expect(Self.answer(join, .choose(.perform("join"))) == .send(.perform("join"), origin: Self.origin))
        let snooze = try Self.open(.snooze)
        for minutes in [10, 30, 60] {
            #expect(Self.answer(snooze, .choose(.perform("snooze", snoozeMinutes: minutes)))
                    == .send(.perform("snooze", snoozeMinutes: minutes), origin: Self.origin))
        }
        let pause = try Self.open(.auto, mode: .pause)
        #expect(Self.answer(pause, .choose(.setAuto(.pause))) == .send(.setAuto(.pause), origin: Self.origin))
    }

    @Test func aChoiceTheStepDoesNotOfferSendsNothing() throws {
        let accept = try Self.open(.accept)
        #expect(Self.answer(accept, .choose(.perform("leave"))) == .notCurrent)
        #expect(Self.answer(accept, .choose(.perform("snooze", snoozeMinutes: 30))) == .notCurrent)
        let snooze = try Self.open(.snooze)
        #expect(Self.answer(snooze, .choose(.perform("snooze", snoozeMinutes: 45))) == .notCurrent)
        #expect(Self.answer(snooze, .choose(.perform("snooze"))) == .notCurrent, "Auto's hour is not a choice here")
    }

    @Test func cancelClosesTheStepAndSendsNothing() throws {
        let outcome = Self.answer(try Self.open(.leave), .cancel)
        #expect(outcome == .cancelled)
        #expect(outcome.spendsRecord)
        #expect(outcome.sends == nil)
    }

    // MARK: Expiry

    @Test func anExpiredStepRevertsAndItsAnswerSendsNothing() throws {
        let record = try Self.open(.leave)
        let expiry = Self.opened.addingTimeInterval(CP_PENDING_CONFIRM_SECONDS)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: expiry.addingTimeInterval(-0.1)) != nil)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: expiry) == nil)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: expiry.addingTimeInterval(60)) == nil)
        let late = Self.answer(record, .choose(.perform("leave")), after: CP_PENDING_CONFIRM_SECONDS)
        #expect(late == .expired)
        #expect(late.spendsRecord, "an expired step is cleared")
        #expect(late.sends == nil)
    }

    @Test func aClockThatWentBackwardsNeverShowsOrSends() throws {
        let record = try Self.open(.accept)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: Self.opened.addingTimeInterval(-1)) == nil)
        #expect(Self.answer(record, .choose(.perform("accept")), after: -1) == .expired)
    }

    // MARK: One step per surface, one answer per step

    @Test func aStepBelongsToTheSurfaceThatOpenedIt() throws {
        let widget = try Self.open(.accept, surface: .widget)
        #expect(cpPendingConfirmShown(widget, surface: .liveActivity, now: Self.opened) == nil)
        #expect(Self.answer(widget, .choose(.perform("accept")), surface: .liveActivity) == .notCurrent)
        let live = try Self.open(.accept, surface: .liveActivity)
        #expect(cpPendingConfirmShown(live, surface: .liveActivity, now: Self.opened) == live)
        #expect(Self.answer(live, .choose(.perform("accept")), surface: .liveActivity)
                == .send(.perform("accept"), origin: Self.origin))
    }

    @Test func aReplacedStepsButtonsSendNothingAndLeaveTheNewStepOpen() throws {
        let newer = try Self.open(.snooze, token: "token-2")
        let stale = Self.answer(newer, .choose(.perform("snooze", snoozeMinutes: 10)), token: Self.token)
        #expect(stale == .notCurrent)
        #expect(!stale.spendsRecord, "the newer step stays")
    }

    @Test func aSentAnswerSpendsTheStepSoASecondTapCannotRepeatIt() throws {
        let record = try Self.open(.accept)
        let first = Self.answer(record, .choose(.perform("accept")))
        #expect(first.spendsRecord)
        // Once spent the store holds nothing: the same button again finds no step.
        #expect(Self.answer(nil, .choose(.perform("accept"))) == .notCurrent)
    }

    @Test func aLiveActivityStepShowsOnlyWhileItsKeyIsStillOffered() throws {
        let accept = try Self.open(.accept, surface: .liveActivity)
        let now = Self.opened.addingTimeInterval(1)
        #expect(cpPendingConfirmShown(accept, surface: .liveActivity, now: now, offered: ["accept", "snooze"]) == accept)
        // A push moved the activity on to a hold: its keys are Open app and Snooze, so no Accept question.
        #expect(cpPendingConfirmShown(accept, surface: .liveActivity, now: now, offered: ["open", "snooze"]) == nil)
        let snooze = try Self.open(.snooze, surface: .liveActivity)
        #expect(cpPendingConfirmShown(snooze, surface: .liveActivity, now: now, offered: ["open", "snooze"]) == snooze)
    }

    // MARK: The intent's wire words

    @Test func stepsAndAnswersRoundTripThroughTheirIntentWords() {
        let steps: [CpConfirmStep] = [.perform("accept"), .perform("leave"), .perform("snooze", snoozeMinutes: 30),
                                      .perform("unsnooze"), .perform("stop"), .perform("join"),
                                      .setAuto(.join), .setAuto(.resume), .setAuto(.pause)]
        for step in steps {
            #expect(CpConfirmAnswer(wire: CpConfirmAnswer.choose(step).wire) == .choose(step), "\(step)")
        }
        #expect(CpConfirmAnswer(wire: CpConfirmAnswer.cancel.wire) == .cancel)
        for junk in ["", "perform", "perform:", "perform:snooze:x", "auto:sideways", "send:accept", "cancel:1"] {
            #expect(CpConfirmAnswer(wire: junk) == nil, "\(junk)")
        }
    }

    @Test func theRecordSurvivesTheAppGroupRoundTrip() throws {
        let record = try Self.open(.snooze, surface: .liveActivity)
        let decoded = try JSONDecoder().decode(CpPendingConfirm.self, from: JSONEncoder().encode(record))
        #expect(decoded == record)
        let auto = try Self.open(.auto, mode: .resume)
        #expect(try JSONDecoder().decode(CpPendingConfirm.self, from: JSONEncoder().encode(auto)) == auto)
    }

    // MARK: Double tap (review of #150)

    @Test func anAnswerWithinASecondIsTheFirstTapsDoubleTapAndKeepsTheStep() throws {
        let record = try Self.open(.accept)
        for age in [0.0, 0.3, 0.69, 0.91, 0.99] {
            let outcome = Self.answer(record, .choose(.perform("accept")), after: age)
            #expect(outcome == .tooSoon, "\(age)")
            #expect(!outcome.spendsRecord, "the step stays open")
            #expect(outcome.sends == nil)
        }
        #expect(Self.answer(record, .choose(.perform("accept")), after: 1.0) == .send(.perform("accept"), origin: Self.origin))
        #expect(CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS == 1.0)
    }

    /// QA-04: Leave tapped three times about 0.45 s apart. The third tap landed on the step's Leave,
    /// drawn where the key was, 0.91 s after the first, and left the line. A choice is taken from
    /// 1 s after the step opened and 0.5 s after the last early tap, so a burst of taps (each under
    /// 0.5 s after the one before) never answers, however long it goes on.
    @Test func aTripleTapOnLeaveNeverLeaves() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.leave))
        let leave = CpConfirmAnswer.choose(.perform("leave"))
        for age in [0.45, 0.91, 1.36, 1.8, 2.25] {
            #expect(book.answer(.widget, token: Self.token, answer: leave, now: Self.opened.addingTimeInterval(age)) == .tooSoon,
                    "tap at +\(age) s")
        }
        #expect(box.records[.widget] != nil, "the step stays open")
        #expect(box.records[.widget]?.sending == nil, "nothing was sent")
        #expect(book.answer(.widget, token: Self.token, answer: leave, now: Self.opened.addingTimeInterval(2.9))
                == .send(.perform("leave"), origin: Self.origin), "a deliberate tap after a pause")
    }

    /// Review: a bounce (the first tap's own second contact) must not eat the deliberate confirm
    /// that follows it a second after the step opened.
    @Test func aConfirmAfterABounceTapStillSends() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.leave))
        let leave = CpConfirmAnswer.choose(.perform("leave"))
        #expect(book.answer(.widget, token: Self.token, answer: leave, now: Self.opened.addingTimeInterval(0.2)) == .tooSoon)
        #expect(book.answer(.widget, token: Self.token, answer: leave, now: Self.opened.addingTimeInterval(1.1))
                == .send(.perform("leave"), origin: Self.origin))
        #expect(CP_PENDING_CONFIRM_EARLY_TAP_SECONDS == 0.5)
    }

    /// An early tap is answered on the step: its choices read "Tap again" (Cancel stays), so the
    /// owner sees the tap was taken and what to do; a step never tapped early reads as before.
    @Test func anEarlyTapMakesTheChoicesReadTapAgain() throws {
        var record = try Self.open(.leave)
        let plain = cpPendingConfirmButtons(record)
        #expect(plain == cpPendingConfirmButtons(record.content))
        record.earlyTapAt = Self.opened.addingTimeInterval(0.4)
        let after = cpPendingConfirmButtons(record)
        #expect(after.filter(\.isChoice).allSatisfy { $0.title == cpConfirmTapAgainTitle })
        #expect(after.map(\.answer) == plain.map(\.answer), "the same answers, in the same places")
        #expect(after.first { !$0.isChoice }?.title == plain.first { !$0.isChoice }?.title)
    }

    /// The double-tap UX stays: a deliberate second tap a second or more after the first sends.
    @Test func aDeliberateSecondTapStillSends() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.leave))
        #expect(book.answer(.widget, token: Self.token, answer: .choose(.perform("leave")),
                            now: Self.opened.addingTimeInterval(1.2)) == .send(.perform("leave"), origin: Self.origin))
    }

    /// The restarted guard is kept with the step (the App Group record), so each intent run sees it,
    /// and a record from before it decodes as never tapped early.
    @Test func theEarlyTapIsKeptOnTheRecord() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.snooze, surface: .liveActivity))
        let now = Self.opened.addingTimeInterval(0.5)
        #expect(book.answer(.liveActivity, token: Self.token, answer: .choose(.perform("snooze", snoozeMinutes: 10)),
                            now: now) == .tooSoon)
        let kept = try #require(box.records[.liveActivity])
        #expect(kept.earlyTapAt == now)
        #expect(try JSONDecoder().decode(CpPendingConfirm.self, from: JSONEncoder().encode(kept)) == kept)
        let old = try JSONEncoder().encode(try Self.open(.snooze))
        var object = try #require(try JSONSerialization.jsonObject(with: old) as? [String: Any])
        object["earlyTapAt"] = nil
        let decoded = try JSONDecoder().decode(CpPendingConfirm.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.earlyTapAt == nil)
    }

    @Test func cancelIsNeverHeldBackByTheDoubleTapGuard() throws {
        #expect(Self.answer(try Self.open(.leave), .cancel, after: 0.1) == .cancelled)
    }

    // MARK: Changed card (review of #150)

    @Test func aStepIsClosedWhenTheShownTargetIsNoLongerTheCapturedOne() throws {
        let record = try Self.open(.accept)
        let now = Self.opened.addingTimeInterval(2)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: now, shownOrigin: Self.origin) == record)
        #expect(cpPendingConfirmShown(record, surface: .widget, now: now, shownOrigin: "a-newer-card") == nil)
        let changed = cpPendingConfirmAnswer(record, surface: .widget, token: Self.token, answer: .choose(.perform("accept")),
                                             now: now, shownOrigin: "a-newer-card")
        #expect(changed == .cardChanged)
        #expect(changed.spendsRecord && changed.sends == nil)
    }

    // MARK: The store: read, check, clear

    final class Box: @unchecked Sendable {
        var records: [CpConfirmSurface: CpPendingConfirm] = [:]
        var clears = 0
    }

    static func book(_ box: Box) -> CpPendingConfirmBook {
        CpPendingConfirmBook(load: { box.records[$0] }, save: { box.records[$0.surface] = $0 },
                             clear: { box.records[$0] = nil; box.clears += 1 })
    }

    /// Owner, 2026-12-15: the step stays, loading, until the brain answers (`CpConfirmSendingTests`).
    @Test func theStoreTurnsASentAnswerIntoItsLoadingStepBeforeReturningIt() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.accept))
        let now = Self.opened.addingTimeInterval(2)
        #expect(book.answer(.widget, token: Self.token, answer: .choose(.perform("accept")), now: now)
                == .send(.perform("accept"), origin: Self.origin))
        #expect(box.records[.widget]?.sending?.answer == "perform:accept", "loading before the send")
        #expect(box.clears == 0)
        #expect(book.answer(.widget, token: Self.token, answer: .choose(.perform("accept")), now: now) == .busy,
                "a repeated tap sends nothing")
    }

    @Test func theStoreKeepsTheStepOnADoubleTapAndOnAReplacedStepsButton() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.snooze, token: "token-2"))
        #expect(book.answer(.widget, token: "token-2", answer: .choose(.perform("snooze", snoozeMinutes: 10)),
                            now: Self.opened.addingTimeInterval(0.2)) == .tooSoon)
        #expect(book.answer(.widget, token: Self.token, answer: .cancel, now: Self.opened.addingTimeInterval(2)) == .notCurrent)
        #expect(box.records[.widget]?.token == "token-2")
        #expect(box.clears == 0)
    }

    @Test func theStoreClosesAnExpiredOrRetargetedStepWhenItIsRead() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.leave))
        try book.save(try Self.open(.accept, surface: .liveActivity))
        #expect(book.shown(.widget, now: Self.opened.addingTimeInterval(1)) != nil)
        #expect(box.records[.widget] != nil)
        #expect(book.shown(.widget, now: Self.opened.addingTimeInterval(CP_PENDING_CONFIRM_SECONDS)) == nil)
        #expect(box.records[.widget] == nil, "expired: cleared")
        #expect(book.shown(.liveActivity, now: Self.opened.addingTimeInterval(1), shownOrigin: "changed") == nil)
        #expect(box.records[.liveActivity] == nil, "retargeted: cleared")
    }

    @Test func theStoreLeavesAnotherSurfacesStepAlone() throws {
        let box = Box()
        let book = Self.book(box)
        try book.save(try Self.open(.accept, surface: .liveActivity))
        #expect(book.answer(.widget, token: Self.token, answer: .cancel, now: Self.opened.addingTimeInterval(2)) == .notCurrent)
        #expect(box.records[.liveActivity] != nil)
    }

    // MARK: The Live Activity's step buttons

    @Test func theActivitysStepDrawsTheSheetsButtons() throws {
        var content = CpLiveContent(phase: .offer, word: "You're up", site: "SEA41", snoozesLeft: 1, autoOn: false,
                                    origin: Self.origin)
        #expect(cpLiveStepButtons(content) == nil, "no step: the keys")
        content.pendingStep = CpLiveStep(kind: "snooze", token: "t")
        let snooze = try #require(cpLiveStepButtons(content))
        #expect(snooze.token == "t")
        #expect(snooze.buttons.map(\.title) == ["10 min", "30 min", "60 min", "Cancel"])
        content.pendingStep = CpLiveStep(kind: "accept", token: "t")
        #expect(try #require(cpLiveStepButtons(content)).buttons.map(\.title) == ["Not yet", "Accept"])
        content.pendingStep = CpLiveStep(kind: "leave", token: "t")
        #expect(try #require(cpLiveStepButtons(content)).buttons.map(\.title) == ["Cancel", "Leave"])
        content.pendingStep = CpLiveStep(kind: "join", token: "t")
        #expect(cpLiveStepButtons(content) == nil, "the activity never asks Join")
        content.pendingStep = CpLiveStep(kind: "accept", token: "t")
        content.origin = ""
        #expect(cpLiveStepButtons(content) == nil, "no origin: nothing to ask")
    }
}
