import Foundation

// The in-widget two-step (owner, 2026-12-11): a ChargePoint key Android confirms no longer opens
// Hearth. Its first tap opens the key's confirm or choice step on the same surface (the home-screen
// widget, or the Live Activity), bound to the exact target the key was drawn with; only a second
// tap on that step, before it expires, sends the command, to that captured target. The step is an
// App Group record (one per surface) that the intents and the widget timeline agree on.

/// How long a confirm step stays on a surface before it reverts by itself.
public let CP_PENDING_CONFIRM_SECONDS: TimeInterval = 10

/// An answer this soon after its step opened is the first tap's own double tap (the step's button
/// drawn under the finger), never a choice: it is refused and the step stays open (QA-04: a triple
/// tap 0.45 s apart answered Leave at +0.91 s under the 0.7 s guard).
public let CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS: TimeInterval = 1.0

/// After a tap refused as too soon, the next choice is taken only this much later, so a burst of
/// taps (each under this after the one before) never answers, while a bounce never eats the
/// deliberate confirm that follows a second after the step opened.
public let CP_PENDING_CONFIRM_EARLY_TAP_SECONDS: TimeInterval = 0.5

/// The step's one-line caption once a tap came too soon: the tap was taken, and another is what it
/// needs. Every choice keeps its own title (Join beside Join + Auto, the Snooze lengths).
public let cpConfirmTapAgainTitle = "Tap again"

/// Where a step was opened, and the only place it is drawn and answered.
public enum CpConfirmSurface: String, Codable, Sendable, CaseIterable {
    case widget
    case liveActivity
}

/// An opened step: the key's request (its kind and the exact origin it was drawn with), the sheet's
/// words for it as the card stood at the first tap, and its lifetime.
public struct CpPendingConfirm: Codable, Equatable, Sendable {
    public let surface: CpConfirmSurface
    public let kind: CpConfirmKind
    public let autoMode: CpDesiredAutoAction?
    /// The target captured at the first tap: what the second tap sends, whatever the card says by then.
    public private(set) var origin: String
    /// The first tap's identity. A step's buttons name it, so a replaced step's buttons send nothing.
    public let token: String
    public let content: CpConfirmContent
    public let openedAt: Date
    /// The command a choice started, while the step shows it running or failed (`CpConfirmSending`);
    /// nil while the step still asks (and in records written before it existed).
    public var sending: CpConfirmSending? = nil
    /// The last choice refused as too soon: the double-tap guard runs again from it (QA-04). nil
    /// while none was (and in records written before it existed).
    public var earlyTapAt: Date? = nil
    /// The time to act by on the card it was tapped on (a Live Activity's step): a newer offer of the
    /// same charger has another, and is never covered (QA-182).
    public var deadline: Date? = nil

    /// When a choice is first taken: 1 s after the opening, and 0.5 s after the last early tap.
    public var answersFrom: Date {
        let opening = openedAt.addingTimeInterval(CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS)
        guard let earlyTapAt else { return opening }
        return max(opening, earlyTapAt.addingTimeInterval(CP_PENDING_CONFIRM_EARLY_TAP_SECONDS))
    }

    /// When the step goes by itself: 10 s after it opened while it asks; once a choice is running,
    /// after its failure (or the timeout) has been shown for its time.
    public var expiresAt: Date { sending?.shownUntil ?? openedAt.addingTimeInterval(CP_PENDING_CONFIRM_SECONDS) }

    /// The choice that is running or failed; nil while the step asks.
    public var sentStep: CpConfirmStep? {
        guard let sending, case .choose(let step)? = CpConfirmAnswer(wire: sending.answer) else { return nil }
        return step
    }

    /// The record once `step` was chosen (or tried again after a failure) at `now`: run `runId`,
    /// sent as `requestIds`.
    public func sending(_ step: CpConfirmStep, runId: String, requestIds: [String], now: Date) -> CpPendingConfirm {
        var next = self
        next.sending = CpConfirmSending(answer: CpConfirmAnswer.choose(step).wire, requestIds: requestIds,
                                        runId: runId, startedAt: now)
        return next
    }

    /// The same run aimed at `origin`, when it names the same target as it is now (the phone's own
    /// origin changes with each action): what Try again then sends to. Else unchanged.
    public func retargeted(to origin: String) -> CpPendingConfirm {
        guard cpLiveSameTarget(self.origin, origin) else { return self }
        var next = self
        next.origin = origin
        return next
    }

    public var request: CpConfirmRequest? { CpConfirmRequest(kind: kind, origin: origin, autoMode: autoMode) }

    /// The command its key stands for on the card ("accept", "leave", "join"…), as the keys name them.
    public var command: String {
        switch kind {
        case .unsnooze: return "unsnooze"
        default: return kind.rawValue
        }
    }
}

/// Opens `request`'s step on `surface`, with the sheet's words for `context` at `now`.
public func cpOpenPendingConfirm(_ request: CpConfirmRequest, surface: CpConfirmSurface, context: CpConfirmContext,
                                 token: String, now: Date) -> CpPendingConfirm {
    CpPendingConfirm(surface: surface, kind: request.kind, autoMode: request.autoMode, origin: request.origin,
                     token: token, content: cpConfirmContent(request, context: context, now: now), openedAt: now)
}

/// Nil unless `record` belongs to `surface` and is younger than its lifetime. `offered`: the keys the
/// surface shows now; a step whose key has gone (an offer turned into a hold) is not drawn. `shownOrigin`:
/// the target the surface's keys carry now; a step captured for another target (the card changed
/// under it) is not drawn. Nil skips either check.
public func cpPendingConfirmShown(_ record: CpPendingConfirm?, surface: CpConfirmSurface, now: Date,
                                  offered: Set<String>? = nil, shownOrigin: String? = nil) -> CpPendingConfirm? {
    guard let record, record.surface == surface, cpPendingConfirmLive(record, now: now) else { return nil }
    // A sending step stays whatever the keys are now: its command is what changes them.
    if record.sending == nil, let offered, !offered.contains(record.command),
       !(record.kind == .unsnooze && offered.contains("rejoin")) {
        return nil
    }
    if let shownOrigin, shownOrigin != record.origin { return nil }
    return record
}

func cpPendingConfirmLive(_ record: CpPendingConfirm, now: Date) -> Bool {
    let age = now.timeIntervalSince(record.openedAt)
    return age.isFinite && age >= 0 && now < record.expiresAt && record.request != nil
}

// MARK: - Answers

/// A tap on an opened step: its Cancel (Not yet), or one of its choices.
public enum CpConfirmAnswer: Equatable, Sendable {
    case cancel
    case choose(CpConfirmStep)

    /// The intent parameter's words: "cancel", "perform:<command>[:<minutes>]", "auto:<mode>".
    public var wire: String {
        switch self {
        case .cancel: return "cancel"
        case .choose(.perform(let name, let minutes)): return (["perform", name] + (minutes.map { [String($0)] } ?? [])).joined(separator: ":")
        case .choose(.setAuto(let mode)): return "auto:" + mode.rawValue
        case .choose(.openExcludedChargers): return "open:excludedChargers"
        }
    }

    public init?(wire: String) {
        let parts = wire.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("cancel", 1): self = .cancel
        case ("perform", 2) where !parts[1].isEmpty: self = .choose(.perform(parts[1]))
        case ("perform", 3) where !parts[1].isEmpty:
            guard let minutes = Int(parts[2]) else { return nil }
            self = .choose(.perform(parts[1], snoozeMinutes: minutes))
        case ("open", 2) where parts[1] == "excludedChargers": self = .choose(.openExcludedChargers)
        case ("auto", 2):
            guard let mode = CpDesiredAutoAction(rawValue: parts[1]) else { return nil }
            self = .choose(.setAuto(mode))
        default: return nil
        }
    }
}

/// What a tap on a step does.
public enum CpPendingConfirmOutcome: Equatable, Sendable {
    /// Send `step` to the target captured at the first tap.
    case send(CpConfirmStep, origin: String)
    /// Cancel / Not yet: the step closes, nothing is sent.
    case cancelled
    /// The step ran out: it closes, nothing is sent.
    case expired
    /// No step of this surface with this identity offers that answer: nothing is sent, and a newer
    /// step (another first tap since) is left open.
    case notCurrent
    /// Within `CP_PENDING_CONFIRM_MIN_ANSWER_SECONDS` of the first tap: its double tap. Nothing is
    /// sent and the step stays open for a real choice.
    case tooSoon
    /// The surface's keys now carry another target than the one captured: the card changed under
    /// the step. It closes, nothing is sent.
    case cardChanged
    /// The step's choice is still running: a tap now (a repeat of it, or any other) sends nothing
    /// and the step keeps loading.
    case busy
    /// Try again after no answer: the same requests (their ids kept), and only after the brain's
    /// row of them says it has none (`cpConfirmRetryStep`).
    case retry(CpConfirmStep, origin: String)

    /// A step that answers anything but a send closes (its record cleared); a send turns it into
    /// its running look (`CpPendingConfirm.sending`) before anything goes out, so a repeated tap
    /// finds it busy and cannot repeat the command.
    public var spendsRecord: Bool {
        if case .retry = self { return false }
        return self != .notCurrent && self != .tooSoon && self != .busy
    }

    public var retries: (step: CpConfirmStep, origin: String)? {
        if case .retry(let step, let origin) = self { return (step, origin) }
        return nil
    }

    public var sends: (step: CpConfirmStep, origin: String)? {
        if case .send(let step, let origin) = self { return (step, origin) }
        return nil
    }
}

/// The second tap. Only an answer naming the open step of this surface, given after its double-tap
/// guard and within its lifetime, among the choices it offers, while the surface still shows the
/// captured target (`shownOrigin`; nil: not checked), sends anything, and always to that target.
public func cpPendingConfirmAnswer(_ record: CpPendingConfirm?, surface: CpConfirmSurface, token: String,
                                   answer: CpConfirmAnswer, now: Date, shownOrigin: String? = nil,
                                   feedback: CpBrainCommandFeedback? = nil) -> CpPendingConfirmOutcome {
    guard let record, record.surface == surface, !token.isEmpty, record.token == token else { return .notCurrent }
    guard cpPendingConfirmLive(record, now: now) else { return .expired }
    if let sending = record.sending {
        // A running choice ignores every tap; a failed one takes Try again (the same choice) or
        // Cancel; one the brain confirmed has closed.
        let phase = cpConfirmSendPhase(sending, feedback: feedback, now: now)
        switch phase {
        case .loading, .finding: return .busy
        case .done: return .expired
        case .joinedWithoutAuto:
            // Joined: Turn Auto on acts on the run the join started, a new request; the card now
            // shows that run, so it is not checked against the target the join was drawn with.
            if answer == .cancel { return .cancelled }
            guard answer == .choose(.setAuto(.resume)) else { return .notCurrent }
            return .send(.setAuto(.resume), origin: shownOrigin ?? record.origin)
        case .failed, .noAnswer:
            if answer == .cancel { return .cancelled }
            guard answer.wire == sending.answer, case .choose(let step) = answer else { return .notCurrent }
            if let shownOrigin, shownOrigin != record.origin { return .cardChanged }
            // A real failure is tried again as new requests; no answer as the same ones.
            return phase == .noAnswer ? .retry(step, origin: record.origin) : .send(step, origin: record.origin)
        }
    }
    if case .choose = answer, now < record.answersFrom { return .tooSoon }
    if let shownOrigin, shownOrigin != record.origin { return .cardChanged }
    switch answer {
    case .cancel: return .cancelled
    case .choose(let step):
        guard record.content.choices.contains(where: { $0.step == step }) else { return .notCurrent }
        return .send(step, origin: record.origin)
    }
}

// MARK: - Buttons

/// One button of a drawn step.
public struct CpPendingConfirmButton: Equatable, Sendable {
    public let title: String
    public let answer: CpConfirmAnswer
    /// Android's dangerous button (Leave, Stop).
    public let destructive: Bool
    /// A choice drawn as the plain grey key (Join's "Join" beside "Auto-run").
    public let quiet: Bool
    /// An answer that sends something (Cancel / Not yet only close the step).
    public var isChoice: Bool { answer != .cancel }
    /// The key drawn in ChargePoint's orange: a choice that is neither quiet nor destructive (Leave
    /// and Stop are plain in the alert colour; Cancel / Not yet and a quiet choice are plain).
    public var isPrimary: Bool { isChoice && !quiet && !destructive }
}

/// An asking step's caption: "Tap again" once a tap came too soon; nil otherwise, and while its
/// choice runs (that has its own words).
public func cpPendingConfirmCaption(_ record: CpPendingConfirm) -> String? {
    record.earlyTapAt != nil && record.sending == nil ? cpConfirmTapAgainTitle : nil
}

/// The sheet's buttons in the sheet's order: Join's and Snooze's options then Cancel, else Cancel
/// (Not yet) beside the confirming button.
public func cpPendingConfirmButtons(_ content: CpConfirmContent) -> [CpPendingConfirmButton] {
    let cancel = CpPendingConfirmButton(title: content.cancelTitle, answer: .cancel, destructive: false, quiet: false)
    let choices = content.choices.map {
        CpPendingConfirmButton(title: $0.title, answer: .choose($0.step), destructive: $0.destructive, quiet: $0.quiet)
    }
    return content.listsChoices ? choices + [cancel] : [cancel] + choices
}

// MARK: - The record's store

/// The App Group record of one surface's step, read, checked and cleared in one place: what the
/// intents and the widget timeline use (`CpPendingConfirmStore` gives it the App Group defaults).
/// Invariant: one writer per surface's record at a time (its own intent runs, one tap after another), so load-then-save takes no lock.
public struct CpPendingConfirmBook: Sendable {
    public let load: @Sendable (CpConfirmSurface) -> CpPendingConfirm?
    public let save: @Sendable (CpPendingConfirm) throws -> Void
    public let clear: @Sendable (CpConfirmSurface) -> Void

    public init(load: @escaping @Sendable (CpConfirmSurface) -> CpPendingConfirm?,
                save: @escaping @Sendable (CpPendingConfirm) throws -> Void,
                clear: @escaping @Sendable (CpConfirmSurface) -> Void) {
        self.load = load; self.save = save; self.clear = clear
    }

    /// The step to draw on `surface`; a step that has run out, whose target changed, or whose
    /// choice Hearth Brain confirmed (`feedback`) is closed.
    public func shown(_ surface: CpConfirmSurface, now: Date, offered: Set<String>? = nil,
                      shownOrigin: String? = nil, feedback: CpBrainCommandFeedback? = nil,
                      readingAfter: String? = nil, corrected: CpBrainCorrection? = nil) -> CpPendingConfirm? {
        guard let record = load(surface) else { return nil }
        if cpPendingConfirmPhase(record, feedback: feedback, now: now, readingAfter: readingAfter,
                                 corrected: corrected) == .done {
            clear(surface)
            return nil
        }
        if let live = cpPendingConfirmShown(record, surface: surface, now: now, offered: offered, shownOrigin: shownOrigin) {
            return live
        }
        if !cpPendingConfirmLive(record, now: now) || (shownOrigin.map { $0 != record.origin } ?? false) { clear(surface) }
        return nil
    }

    /// A tap on `surface`'s step: read and checked. A send turns the step into its running look,
    /// as run `runId`, before anything is sent (or, if that can't be kept, closes it, as any other
    /// spent answer does), so a repeated tap cannot repeat the command.
    /// `requestIds`: the ids a new send goes out as (made by the caller, `cpConfirmRequestCount`);
    /// a retry keeps the run's own. `keepsStep` false (the phone's own ChargePoint, which has no
    /// brain row to wait on): a send closes the step, as before 2026-12-15.
    public func answer(_ surface: CpConfirmSurface, token: String, answer: CpConfirmAnswer, now: Date,
                       shownOrigin: String? = nil, feedback: CpBrainCommandFeedback? = nil,
                       runId: String = UUID().uuidString, requestIds: [String] = [UUID().uuidString.lowercased()],
                       keepsStep: Bool = true) -> CpPendingConfirmOutcome {
        let record = load(surface)
        let outcome = cpPendingConfirmAnswer(record, surface: surface, token: token, answer: answer, now: now,
                                             shownOrigin: shownOrigin, feedback: feedback)
        if let sent = outcome.sends, let record, keepsStep {
            do { try save(record.sending(sent.step, runId: runId, requestIds: requestIds, now: now)) } catch { clear(surface) }
        } else if outcome.retries != nil, var record, let sending = record.sending {
            record.sending = sending.retried(runId: runId, now: now)
            do { try save(record) } catch { clear(surface) }
        } else if outcome == .tooSoon, var record {
            // The guard starts again from this tap, so a burst of taps never answers.
            record.earlyTapAt = now
            do { try save(record) } catch { clear(surface) }
        } else if outcome.spendsRecord {
            clear(surface)
        }
        return outcome
    }

    /// Run `runId`'s own end on `surface`'s step (`cpConfirmSendEnd`): done closes it, a failure is
    /// kept on it, unsettled leaves it loading. Another run's step (a Try again since, or a new
    /// step) is left alone. Returns the step as it is now.
    @discardableResult
    public func finish(_ surface: CpConfirmSurface, token: String, runId: String, end: CpConfirmSendEnd,
                       now: Date) -> CpPendingConfirm? {
        guard let record = load(surface), record.token == token, let sending = record.sending,
              sending.runId == runId else { return load(surface) }
        switch end {
        case .done:
            // Kept as done: the step says "Finding your place…" while the brain still reads the
            // result (`cpConfirmSendPhase`), and `shown` closes it once done.
            var next = record
            next.sending = sending.done(at: now)
            do { try save(next) } catch { clear(surface) }
            return next
        case .failed(let line):
            var next = record
            next.sending = sending.failed(line, at: now)
            do { try save(next) } catch { clear(surface) }
            return next
        case .noAnswer:
            var next = record
            next.sending = sending.unanswered(at: now)
            do { try save(next) } catch { clear(surface) }
            return next
        case .unsettled:
            return record
        }
    }
}

// MARK: - The Live Activity's step

/// What a step looks like now: asking (`nil` phase), or its choice running, failed or confirmed.
public func cpPendingConfirmPhase(_ record: CpPendingConfirm, feedback: CpBrainCommandFeedback?,
                                  now: Date, readingAfter: String? = nil,
                                  corrected: CpBrainCorrection? = nil) -> CpConfirmSendPhase? {
    record.sending.map { cpConfirmSendPhase($0, feedback: feedback, now: now, readingAfter: readingAfter,
                                            corrected: corrected) }
}

/// A sending step's buttons: while it runs, the choice it sent reading its running word (and
/// nothing to tap, `CpConfirmStepView`); once it failed, Try again (the same choice) beside Cancel.
public func cpPendingConfirmSendingButtons(_ record: CpPendingConfirm, phase: CpConfirmSendPhase) -> [CpPendingConfirmButton] {
    guard let step = record.sentStep else { return cpPendingConfirmButtons(record.content) }
    let sent = CpConfirmAnswer.choose(step)
    let choice = record.content.choices.first { $0.step == step }
    switch phase {
    case .loading:
        let keys = cpPendingConfirmButtons(record.content)
        // A choice the step never offered (Turn Auto on): its running word alone.
        guard keys.contains(where: { $0.answer == sent }) else {
            return [CpPendingConfirmButton(title: cpConfirmWorkingLabel(step), answer: sent, destructive: false, quiet: false)]
        }
        return keys.map {
            $0.answer == sent ? CpPendingConfirmButton(title: cpConfirmWorkingLabel(step), answer: $0.answer,
                                                       destructive: $0.destructive, quiet: $0.quiet) : $0
        }
    case .finding:
        // What went through, on the key that sent it; nothing to tap while the brain reads it.
        return [CpPendingConfirmButton(title: cpConfirmDoneTitle(step), answer: sent, destructive: false, quiet: false)]
    case .joinedWithoutAuto:
        return [CpPendingConfirmButton(title: cpConfirmTurnAutoOnTitle, answer: .choose(.setAuto(.resume)),
                                       destructive: false, quiet: false),
                CpPendingConfirmButton(title: "Cancel", answer: .cancel, destructive: false, quiet: false)]
    case .failed, .noAnswer, .done:
        return [CpPendingConfirmButton(title: cpConfirmTryAgainTitle, answer: sent,
                                       destructive: choice?.destructive ?? false, quiet: false),
                CpPendingConfirmButton(title: record.content.cancelTitle == "Not yet" ? "Cancel" : record.content.cancelTitle,
                                       answer: .cancel, destructive: false, quiet: false)]
    }
}

/// The steps the Live Activity asks in its row (QA-109, F-85).
let cpLiveStepKinds: Set<CpConfirmKind> = [.accept, .snooze, .leave, .unsnooze, .stop, .done]

/// The buttons of the step `content` carries (`CpLiveContent.pendingStep`), with its token; nil when
/// it carries none, or one the activity cannot ask (no origin, an unknown key). The words are the
/// sheet's; only the buttons are drawn.
public func cpLiveStepButtons(_ content: CpLiveContent) -> (token: String, buttons: [CpPendingConfirmButton])? {
    guard let step = content.pendingStep, let kind = CpConfirmKind(rawValue: cpLiveStepKind(step)),
          cpLiveStepKinds.contains(kind),
          let request = CpConfirmRequest(kind: kind, origin: content.origin, autoMode: nil) else { return nil }
    let words = cpConfirmContent(request, context: CpConfirmContext(site: content.site, address: "", chargers: 0,
                                 snoozesLeft: content.snoozesLeft, autoArmed: content.autoOn, charger: content.charger),
                                 now: Date(timeIntervalSince1970: 0))
    return (step.token, cpPendingConfirmButtons(words))
}
