import Foundation

/// The command the card is showing in brain mode: running ("Accepting…"), or how it failed
/// ("Didn't accept" and why). Kept in the App Group beside the brain's answer, so the app, the
/// widget and the Live Activity's intents all draw the same feedback.
public struct CpBrainCommandFeedback: Codable, Sendable, Equatable {
    /// How long a failure stays on the card.
    public static let failureShownFor: TimeInterval = 5 * 60
    /// A command still running after this was lost with its process: it reads as the timeout.
    /// Past the phone's whole wait (`CpBrainCommandRun.resultWindow`), so a command it still
    /// waits on is never drawn as lost.
    public static let pendingFor: TimeInterval = CpBrainCommandRun.resultWindow + 5
    /// How long "Still working…" stays on the card for a command the phone stopped waiting on
    /// while the brain ran it (`.stillRunning`), unless a brain read settles it first. After that
    /// it reads as the timeout, as a lost command does.
    public static let stillWorkingShownFor: TimeInterval = 5 * 60

    public let scope: String
    /// The phone's name for the command (`CpBrainCommandRequest.feedbackName`).
    public let command: String
    public let requestId: String
    public let startedAt: Date
    /// Set when the command ended; nil while it runs.
    public let endedAt: Date?
    /// The failure line; nil while running or once done.
    public let failure: String?
    public let done: Bool
    /// Set when the phone stopped waiting with the brain still running the request
    /// (`.stillRunning`); nil otherwise. Optional, so a record written before it still reads.
    public var stillWorkingSince: Date? = nil
    /// What was sent, so the same command tapped again is known (`repeats`). Optional, as above.
    public var sent: Sent? = nil
    /// When the offer, hold or snooze on the card ran out as this command was sent: a snooze must end later. Optional, as above.
    var deadlineBefore: Date? = nil
    /// A reading made after it shows what it asked for (`isShown(by:)`): an unknown end is then none. Optional, as above.
    var shown: Bool? = nil
    /// This Stop was tried again (`triesAgain`). Optional, as above.
    var again: Bool? = nil

    /// A command as it went to the brain: its word, snooze's minutes, and the offer or the session.
    public struct Sent: Codable, Sendable, Equatable {
        let word: String
        let minutes: Int?
        let target: HaBrainTarget?
        let stopTarget: HaBrainStopTarget?

        public init(_ request: CpBrainCommandRequest, target: HaBrainTarget?) {
            word = request.word
            minutes = request.minutes
            self.target = request.takesTarget ? target : nil
            stopTarget = request.stopTarget
        }
    }

    /// The session this Stop was sent for; nil for any other command.
    public var sentStop: HaBrainStopTarget? { sent?.stopTarget }

    /// A Stop tried again whose session Hearth Brain found over: nothing is left to stop, so the step closes and the card stays as
    /// it is (QA-416). A first Stop refused for it still says so.
    var stopIsOver: Bool { again == true && failure == CpBrainCommandText.sessionChanged }

    /// Whether `next` is this command tapped again while nobody knows how it ended (QA-312): the
    /// same word, minutes and offer or session, while the card still shows it running or not
    /// answered. It then goes out as the same request, looked for first, so the brain runs it once.
    /// Later than that, or once its end is known, a tap is a new request.
    public func repeats(_ next: Sent, now: Date) -> Bool {
        guard let sent, sent == next, let until = unknownUntil else { return false }
        return now >= startedAt && now < until
    }

    /// When the card stops showing a command whose end isn't known; nil once it is known.
    private var unknownUntil: Date? {
        if done { return nil }
        if let failure {
            guard failure == CpBrainCommandText.timeout else { return nil }
            return endedAt?.addingTimeInterval(Self.failureShownFor)
        }
        if shown == true { return (stillWorkingSince?.addingTimeInterval(Self.stillWorkingShownFor)) ?? startedAt.addingTimeInterval(Self.pendingFor) }
        let lapse = stillWorkingSince?.addingTimeInterval(Self.stillWorkingShownFor)
            ?? startedAt.addingTimeInterval(Self.pendingFor)
        return lapse.addingTimeInterval(Self.failureShownFor)
    }

    /// How the brain's `requests` row says this command ended; self when it is not there or still
    /// running. A command the phone gave up on (a timeout, a lost answer) is settled this way. One
    /// that already ended any other way is final, so a later read never moves its time.
    func settled(by data: Data, at date: Date) -> CpBrainCommandFeedback {
        if endedAt != nil, failure != CpBrainCommandText.timeout { return self }
        return switch CpBrainRequestRow.outcome(of: requestId, in: data) {
        case nil, .running?: self
        case .finished?: ended(.done, at: date)
        case .ended(let note)?: ended(.failed(CpBrainRequestRow.ownerLine(note)), at: date)
        }
    }

    /// The record once the phone's wait came to `result`. Still running is not an end: the
    /// record stays open for the next brain read (`settled(by:at:)`) and says "Still working…".
    func ended(_ result: CpBrainCommandResult, at date: Date) -> CpBrainCommandFeedback {
        switch result {
        case .stillRunning:
            return CpBrainCommandFeedback(scope: scope, command: command, requestId: requestId,
                                          startedAt: startedAt, endedAt: nil, failure: nil, done: false,
                                          stillWorkingSince: date, sent: sent, deadlineBefore: deadlineBefore, shown: shown, again: again)
        case .failed(let line) where shown == true && CpBrainCommandText.isUnknownEnd(line):
            return ended(.done, at: date)
        case .done, .failed:
            let failure: String? = if case .failed(let line) = result { line } else { nil }
            return CpBrainCommandFeedback(scope: scope, command: command, requestId: requestId,
                                          startedAt: startedAt, endedAt: date, failure: failure,
                                          done: result == .done, sent: sent, deadlineBefore: deadlineBefore, shown: shown, again: again)
        }
    }

    /// The card with this command's state drawn on it, as the phone's own commands are
    /// (`cpApplyingOperation`); the card unchanged once the feedback has had its time.
    public func applied(to display: CpSnapshot, now: Date) -> CpSnapshot {
        switch look(now: now) {
        case .none: display
        case .running: drawn(on: display, error: nil, now: now)
        case .stillWorking: stillWorking(on: display)
        case .ended(let error): drawn(on: display, error: error, now: now)
        }
    }

    /// `applied(to:now:)` says that nobody knows how the command ended (QA-416): for the card's layout, which never
    /// reads the words (`CpWidgetCardStage.unanswered`).
    public func isUnanswered(now: Date) -> Bool {
        if case .ended(let error) = look(now: now) { CpBrainCommandText.isUnknownEnd(error) } else { false }
    }

    private enum Look { case none, running, stillWorking, ended(String) }

    /// How the command shows at `now`; `none`: not at all.
    private func look(now: Date) -> Look {
        if done || stopIsOver || CpBrainCommandRequest.settingsOnlyWords.contains(command) { return .none }
        if let failure, let endedAt {
            return now.timeIntervalSince(endedAt) < Self.failureShownFor ? .ended(failure) : .none
        }
        let since = now.timeIntervalSince(stillWorkingSince ?? startedAt)
        let wait = stillWorkingSince == nil ? Self.pendingFor : Self.stillWorkingShownFor
        if since < wait { return stillWorkingSince == nil ? .running : .stillWorking }
        return since < wait + Self.failureShownFor && shown != true ? .ended(CpBrainCommandText.timeout) : .none
    }

    /// How soon a widget showing this command running asks to read the brain again, if the brain's
    /// widget push has not reloaded it first: a join takes the brain about 11 s (sandbox, 2026-12-15).
    public static let recheckAfter: TimeInterval = 15

    /// The phone has not seen this command end (it may still be waiting on it, or have handed it off).
    public var isRunning: Bool { endedAt == nil }

    /// The moments after `now` when `applied(to:now:)` draws the card differently with no new
    /// answer: a running command's deadline (it then reads as unanswered), and when a failure has
    /// had its time. A widget timeline gives each its own entry, so the card never stays on
    /// "Joining…" past the wait, even when nothing reloads it.
    public func redrawDates(after now: Date) -> [Date] {
        if done || stopIsOver || CpBrainCommandRequest.settingsOnlyWords.contains(command) { return [] }
        let dates: [Date]
        if failure != nil, let endedAt {
            dates = [endedAt.addingTimeInterval(Self.failureShownFor)]
        } else if let stillWorkingSince {
            let lapse = stillWorkingSince.addingTimeInterval(Self.stillWorkingShownFor)
            dates = [lapse, lapse.addingTimeInterval(Self.failureShownFor)]
        } else if endedAt == nil {
            let deadline = startedAt.addingTimeInterval(Self.pendingFor)
            dates = [deadline, deadline.addingTimeInterval(Self.failureShownFor)]
        } else {
            dates = []
        }
        return dates.filter { $0 > now }
    }

    /// When a widget drawing this command should read the brain again: `recheckAfter` from `now`
    /// while it runs, so its outcome is drawn soon even without the brain's push; nil once it ended.
    public func reloadBy(now: Date) -> Date? {
        guard isRunning, !CpBrainCommandRequest.settingsOnlyWords.contains(command) else { return nil }
        return now.addingTimeInterval(Self.recheckAfter)
    }

    /// The command drawn running, its line "Still working…" in place of "Joining…".
    private func stillWorking(on display: CpSnapshot) -> CpSnapshot {
        // Drawn as of its start, so the running look holds while the brain still runs it.
        var value = drawn(on: display, error: nil, now: startedAt)
        if value.deadline != nil { value.statusLine = CpBrainCommandText.stillWorking } else {
            value.sub = CpBrainCommandText.stillWorking
        }
        return value
    }

    /// The card with the command running, or failed with `error`. Turning Auto off has its own words
    /// (QA-209): HearthCore's `cpApplyingOperation` doesn't know it, and says "Working…" and "Didn't work".
    private func drawn(on display: CpSnapshot, error: String?, now: Date) -> CpSnapshot {
        if let error, CpBrainCommandText.isUnknownEnd(error) { return unanswered(on: display, why: error) }
        var value = cpApplyingOperation(display, operation(error: error), now: now)
        guard command == CpBrainCommandRequest.autoOffName else { return value }
        if value.working {
            let words = cpConfirmWorkingLabel(.setAuto(.pause))
            if value.deadline != nil { value.statusLine = words } else { value.sub = words }
        } else if error != nil, value.deadline != nil {
            value.statusLine = "Didn't stop Auto"
        }
        return value
    }

    /// Nobody knows how the command ended (QA-416): the open step's own words stay, never "Didn't …".
    private func unanswered(on display: CpSnapshot, why: String) -> CpSnapshot {
        var value = display
        if value.deadline != nil {
            value.statusLine = cpCardNoAnswerCaption
            value.railNotes = [why]
        } else {
            value.sub = cpCardNoAnswerCaption
        }
        return value
    }

    private func operation(error: String?) -> CpOperation {
        CpOperation(command: command, startedAt: startedAt, error: error, id: UUID(uuidString: requestId) ?? UUID())
    }
}

/// The App Group record of the last brain command (`CpBrainCommandFeedback`).
public struct CpBrainCommandFeedbackStore: Sendable {
    public static let recordName = "cp-brain-command"
    public static let maximumBytes = 8 * 1024

    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// This account's last command, unless it is done; nil when there is none.
    public func current(scope: String) -> CpBrainCommandFeedback? {
        guard let data = try? storage.read(),
              let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: data),
              record.scope == scope, !record.done,
              record.startedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return record
    }

    /// This account's last command, done or not (a confirm step's acknowledgement is its last
    /// step done, `cpConfirmSendPhase`); nil when there is none.
    public func latest(scope: String) -> CpBrainCommandFeedback? {
        guard let data = try? storage.read(),
              let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: data),
              record.scope == scope, record.startedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return record
    }

    /// The id of the earlier request `next` repeats (`CpBrainCommandFeedback.repeats`); nil: a new one.
    public func earlierRequestId(scope: String, for next: CpBrainCommandFeedback.Sent, now: Date) -> String? {
        latest(scope: scope).flatMap { $0.repeats(next, now: now) ? $0.requestId : nil }
    }

    /// A command is being sent: it takes the place of any earlier one.
    /// Settings' own commands (`CpBrainCommandRequest.settingsOnlyWords`) are not recorded: the
    /// card keeps whatever it shows.
    /// `before`: the card's state as it is sent. The same request sent again keeps the first one's.
    public func begin(scope: String, command: String, requestId: String, sent: CpBrainCommandFeedback.Sent? = nil,
                      at date: Date, before: CpState? = nil) throws {
        guard !CpBrainCommandRequest.settingsOnlyWords.contains(command) else { return }
        try storage.update { stored in
            // An unreadable record is only one with nothing to keep.
            let earlier = stored.flatMap { try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: $0) }
            let deadline = earlier?.requestId == requestId ? earlier?.deadlineBefore : before.flatMap(cpDeadline)
            let again = earlier?.again == true && sent?.stopTarget != nil && earlier?.sentStop?.sessionId == sent?.stopTarget?.sessionId ? true : nil
            return try JSONEncoder().encode(CpBrainCommandFeedback(scope: scope, command: command, requestId: requestId, startedAt: date,
                                                                   endedAt: nil, failure: nil, done: false, sent: sent, deadlineBefore: deadline,
                                                                   again: again))
        }
    }

    /// Try again was tapped on the Stop sent as `requestId`: marked before anything is sent, and carried over by `begin` to the
    /// next request for the same session. Any other command is left as it is.
    public func triesAgain(requestId: String) throws {
        try storage.update { stored in
            guard let stored, var record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: stored),
                  record.requestId.lowercased() == requestId.lowercased(), record.sentStop != nil, record.again != true else { return nil }
            record.again = true
            return try JSONEncoder().encode(record)
        }
    }

    /// Takes a reading in hand: the showing command it proves (`showing`) no longer reads as unanswered, on any surface.
    public func note(_ reading: CpBrainViewRecord) throws {
        try storage.update { stored in
            guard let stored, let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: stored) else { return nil }
            let next = record.showing(reading)
            return next == record ? nil : try JSONEncoder().encode(next)
        }
    }

    /// Brings the showing command in line with a brain answer (`settled(by:at:)`): one the phone
    /// timed out on but the brain finished is cleared, and one it failed shows its note.
    public func reconcile(with data: Data, at date: Date) throws {
        try storage.update { stored in
            guard let stored, let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: stored),
                  !record.done else { return nil }
            let settled = record.settled(by: data, at: date)
            return settled == record ? nil : try JSONEncoder().encode(settled)
        }
    }

    /// A command ended. Only the command that is showing is changed; a later one keeps its place.
    /// A known end stays: a second wait on the same id (QA-312) may have had no answer.
    /// Done still replaces a failure: only the brain's own row, or a reading that shows it (`note`), says done; a failure can be
    /// one refused try. Once done, nothing later changes it.
    public func finish(requestId: String, result: CpBrainCommandResult, at date: Date) throws {
        try storage.update { data in
            guard let data, let record = try? JSONDecoder().decode(CpBrainCommandFeedback.self, from: data),
                  record.requestId == requestId,
                  record.endedAt == nil || record.failure == CpBrainCommandText.timeout
                    || (result == .done && !record.done) else { return nil }
            return try JSONEncoder().encode(record.ended(result, at: date))
        }
    }
}

/// The brain's card as Hearth on iPhone draws it in brain mode: Android's card, its keys carrying
/// the brain origin (so they are live, and go to the brain), and the running or failed command
/// drawn on it. Its sign-in and location keys open the Hearth Brain page (`CpKeyRoute.brainPage`).
public enum CpBrainCard {
    /// `read`'s card for this account. A notice (no view to draw) is returned unchanged: it has
    /// nothing to act on. A failed read's last card keeps its keys: the brain refuses anything stale.
    public static func actionable(_ read: CpBrainReadResult, scope: String, feedback: CpBrainCommandFeedback?,
                                  now: Date) -> CpSnapshot {
        guard read.state != nil, read.display.isBrainCard else { return read.display }
        var display = cpElapsedKeysApplied(read.display, kind: cpElapsedKind(read.state, now: now))
        display.brainOrigin = CpBrainKeyOrigin(scope: scope, target: read.target, canStop: read.canStop,
                                               stopTarget: read.stopTarget).encoded
        let feedback = read.record.flatMap { feedback?.showing($0) } ?? feedback
        return feedback?.applied(to: display, now: now) ?? display
    }

    /// The kept answer's card, as `actionable(_:scope:feedback:now:)` draws a fresh read's: for a
    /// widget entry drawn without reading the brain again (the card a confirm step reverts to).
    public static func actionable(_ record: CpBrainViewRecord, feedback: CpBrainCommandFeedback?,
                                  now: Date) -> CpSnapshot {
        guard record.state != nil, record.display.isBrainCard else { return record.display }
        var display = cpElapsedKeysApplied(record.display, kind: elapsedKind(record, now: now))
        display.brainOrigin = CpBrainKeyOrigin(scope: record.scope, target: record.target,
                                               canStop: record.canStop ?? false,
                                               stopTarget: record.stopTarget).encoded
        return feedback?.showing(record).applied(to: display, now: now) ?? display
    }

    /// Whether the card drawn from `record` (`actionable`, with the same `feedback` and `now`) says that nobody knows how
    /// the last command ended (QA-416).
    public static func unanswered(_ record: CpBrainViewRecord?, feedback: CpBrainCommandFeedback?, now: Date) -> Bool {
        (record.flatMap { feedback?.showing($0) } ?? feedback)?.isUnanswered(now: now) == true
    }

    /// The origin a Live Activity drawn from `record` gives its keys; nil for an answer with no
    /// view, or with no offer named (its keys answer an offer, so without one they stay off).
    public static func keyOrigin(_ record: CpBrainViewRecord) -> String? {
        guard record.state != nil, let target = record.target else { return nil }
        return CpBrainKeyOrigin(scope: record.scope, target: target).encoded
    }

    /// QA-109: Stop from the Live Activity. Its keys' origin names the scope and the target only
    /// (`keyOrigin`, and the brain's own pushes alike), and Stop needs the session too. From the kept
    /// answer, when it is the same scope and target and says Stop goes to this brain: the origin with
    /// its session. Otherwise `origin` unchanged (the route then says why Stop can't be sent).
    /// The Live Activity's Stop origin: with the kept answer's session (`stopOrigin`); with no kept
    /// answer for it (none, or an older one) the brain is read once first (`read`, read-only: no
    /// Auto, no Morning commute), so Stop is never refused for want of a fresh read (#288 review).
    /// An origin that already names its session, or the phone's own origin, reads nothing.
    public static func liveStopOrigin(_ origin: String, kept: @Sendable () -> CpBrainViewRecord?,
                                      read: @Sendable () async -> Void) async -> String {
        guard let key = CpBrainKeyOrigin.decode(origin), !key.stopIsLive else { return origin }
        let first = stopOrigin(origin, record: kept())
        guard first == origin else { return first }
        await read()
        return stopOrigin(origin, record: kept())
    }

    public static func stopOrigin(_ origin: String, record: CpBrainViewRecord?) -> String {
        guard let key = CpBrainKeyOrigin.decode(origin), !key.stopIsLive, let record, record.scope == key.scope,
              record.target == key.target, record.canStop == true, let stopTarget = record.stopTarget,
              let withStop = CpBrainKeyOrigin(scope: key.scope, target: key.target, canStop: true,
                                              stopTarget: stopTarget).encoded else { return origin }
        return withStop
    }
}

public extension CpSnapshot {
    /// Whether a key may be pressed as far as brain mode goes. Outside brain mode (no brain origin)
    /// always. In brain mode Stop needs a brain that has it (`capabilities.stop`) and the session
    /// to stop (`stopTarget`); until then it
    /// is drawn off, in Android's words. An offer key without the offer named still sends, and
    /// `CpCommandRoute` says "The offer changed" rather than the key sitting greyed out.
    func brainKeyIsLive(_ command: String) -> Bool {
        guard let brainOrigin else { return true }
        guard let origin = CpBrainKeyOrigin.decode(brainOrigin) else { return false }
        return command != "stop" || origin.stopIsLive
    }
}
