import Foundation

// Commands through Hearth Brain (plan Task 4). In brain mode every ChargePoint command — the
// app's card, the widget, the Live Activity, Shortcuts, the Settings Auto switch and Morning
// commute — is one brain word sent to `POST /api/hearth_brain/command`; its outcome is read back
// from the snapshot's `requests`. Nothing here can reach ChargePoint or the phone's own Auto.

/// One brain command: the word, snooze's minutes, and whether it names the offer the owner saw.
public struct CpBrainCommandRequest: Sendable, Equatable {
    public let word: String
    public let minutes: Int?
    /// The phone's name for the command (`accept`, `rejoin`, `auto`, …): the card's feedback words.
    public let feedbackName: String
    /// Stop's target: the session the card showed (the snapshot's `stopTarget`, copied exactly).
    public var stopTarget: HaBrainStopTarget? = nil
    /// Only `watchOnlyOff`, and only once the owner confirmed it (ruling M7): sent with
    /// `confirmed: true`. Nothing else can set it.
    public private(set) var confirmed = false

    /// The word that needs the owner's confirmation first.
    static let confirmedWord = "watchOnlyOff"

    init(word: String, minutes: Int?, feedbackName: String, stopTarget: HaBrainStopTarget? = nil,
         confirmed: Bool = false) {
        self.word = word; self.minutes = minutes; self.feedbackName = feedbackName
        self.stopTarget = stopTarget; self.confirmed = confirmed
    }

    /// The brain checks the offer for these, and refuses a target on any other.
    static let targetedWords: Set<String> = ["accept", "snooze", "rejoin", "still", "done"]

    public var takesTarget: Bool { Self.targetedWords.contains(word) }

    /// A card, widget or Live Activity key. `open` (and anything else) has no brain word: nil, so
    /// it can never be sent. `stop` is sent only to a brain that says it has it (`CpCommandRoute`).
    /// `snoozeMinutes`: the picker's length (`CP_SNOOZE_CHOICE_MINUTES`), for a snooze only; nil
    /// is Auto's hour.
    public static func action(_ name: String, snoozeMinutes: Int? = nil) -> CpBrainCommandRequest? {
        if let snoozeMinutes, name != "snooze" || !CP_SNOOZE_CHOICE_MINUTES.contains(snoozeMinutes) { return nil }
        switch name {
        case "join", "leave", "accept", "still", "done", "stop":
            return CpBrainCommandRequest(word: name, minutes: nil, feedbackName: name)
        case "snooze":
            return CpBrainCommandRequest(word: "snooze", minutes: snoozeMinutes ?? CP_AUTO_SNOOZE_SECONDS / 60,
                                         feedbackName: name)
        case "unsnooze", "rejoin":
            return CpBrainCommandRequest(word: "rejoin", minutes: nil, feedbackName: "rejoin")
        default:
            return nil
        }
    }

    /// Turning Auto off, as the card draws it (`CpBrainCommandFeedback`).
    static let autoOffName = "autoOff"

    /// The Auto pill and switch (`CpDesiredAutoAction`), as the brain's steps, run in order:
    /// Join + Auto is one `joinAuto` on a brain that takes it (`capabilities.joinAuto`, 0.3.11: the
    /// brain joins and arms Auto itself), else `join` and, once it finished, `autoOn`; resume is
    /// `autoOn`; pause `autoOff`.
    public static func autoSteps(_ desired: String, joinAuto: Bool = false) -> [CpBrainCommandRequest]? {
        let autoOn = CpBrainCommandRequest(word: "autoOn", minutes: nil, feedbackName: "auto")
        switch CpDesiredAutoAction(rawValue: desired) {
        case .join where joinAuto: return [CpBrainCommandRequest(word: "joinAuto", minutes: nil, feedbackName: "join")]
        case .join: return [CpBrainCommandRequest(word: "join", minutes: nil, feedbackName: "join"), autoOn]
        case .resume: return [autoOn]
        case .pause: return [CpBrainCommandRequest(word: "autoOff", minutes: nil, feedbackName: autoOffName)]
        case nil: return nil
        }
    }

    /// Settings' watch-only switch, turned on: no confirmation needed (it only makes the brain safer).
    public static let watchOnlyOn = CpBrainCommandRequest(word: "watchOnlyOn", minutes: nil, feedbackName: "watchOnlyOn")

    /// Settings' watch-only switch, turned off: only after the confirm sheet (nil without it).
    public static func watchOnlyOff(confirmed: Bool) -> CpBrainCommandRequest? {
        guard confirmed else { return nil }
        return CpBrainCommandRequest(word: confirmedWord, minutes: nil, feedbackName: confirmedWord, confirmed: true)
    }

    /// Settings' "Sign in now": the brain signs in to ChargePoint once, now.
    public static let signInNow = CpBrainCommandRequest(word: "signIn", minutes: nil, feedbackName: "signIn")

    /// Settings' own commands: never drawn on the card, the widget or the Live Activity as an
    /// operation, and never in place of a card command's feedback (`CpBrainCommandFeedback`).
    public static let settingsOnlyWords: Set<String> = ["watchOnlyOn", "watchOnlyOff", "signIn"]

    /// A fresh request id: a lowercase version 4 UUID.
    public static func newRequestId() -> String { UUID().uuidString.lowercased() }
}

/// What a brain command came to.
public enum CpBrainCommandResult: Sendable, Equatable {
    case done
    /// The owner line to show (the brain's note, or one of `CpBrainCommandText`).
    case failed(String)
    /// The brain still shows the request `running` at `CpBrainCommandRun.resultWindow`. Never a
    /// failure: the card says "Still working…" and the app's next brain reads settle it
    /// (`CpBrainCommandFeedbackStore.reconcile`). A step sequence stops here: its next step goes
    /// only after a step `finished`.
    case stillRunning

    /// The log's word for it.
    public var logWord: String {
        switch self {
        case .done: "done"
        case .failed: "failed"
        case .stillRunning: "still running"
        }
    }
}

/// Owner lines for a command, in the Hearth Brain dashboard's wording. None names an HTTP code,
/// an id or the phone's own ChargePoint sign-in.
public enum CpBrainCommandText {
    public static let watchOnly = "Watch-only: the brain won’t act on your account yet"
    public static let noLocation = CpBrainText.brainNoLocation
    public static let tooMany = "Too many requests — try again in a moment"
    public static let offerChanged = "The offer changed — check the card and try again"
    public static let timeout = "Hearth Brain didn’t answer — check the ChargePoint app"
    /// Whether an end's line says that nobody knows how the command ended (QA-416): the brain didn't answer the phone, or
    /// ChargePoint didn't confirm to the brain (its request row's note, the same constant). Any other line is a known failure.
    static func isUnknownEnd(_ line: String) -> Bool { line == timeout || line == CP_ACTION_UNCERTAIN }
    /// A request the brain is still running when the phone stops waiting (`.stillRunning`).
    public static let stillWorking = "Still working…"
    /// A request the brain ended without saying why.
    public static let notDone = "Hearth Brain couldn’t do that — check the ChargePoint app"
    /// A key from a card Hearth no longer shows (drawn before brain mode, for another account, or
    /// a command the brain has no word for).
    public static let cardChanged = CpFeedback.detailsChanged.message
    /// Stop on a brain that has no `stop` yet (its snapshot's `capabilities.stop`).
    public static let stopUnavailable = "Update Hearth Brain to stop charging from here — use the ChargePoint app"
    /// The brain's note on a Stop whose session is over or another one (its `ActionNotes.sessionChanged`), word for word.
    static let sessionChanged = "The charging session changed — check again"
    /// Watch-only off without the owner's confirmation: never sent.
    public static let confirmFirst = "Confirm turning watch-only off first"

    /// The 409 words the brain explains (ruling S2); any other refusal is the plain line, never the word.
    static let refusalWords: [String: String] = [
        "watch-only": watchOnly, "no-location": noLocation, "not-signed-in": CpBrainText.brainSignedOut,
        "paused": HaBrainText.paused, "not-bound": HaBrainText.notBound,
        CP_REQUEST_ID_REUSED: requestIdReused,
    ]

    /// The brain refused a request id already used by another command (0.3.11).
    public static let requestIdReused = "This was already sent as another command · Cancel and start again"
    /// Join + Auto's Auto refused with no reason given.
    public static let autoNotStartedLine = "Auto didn't go on"

    /// Home Assistant's lines for a phone-route call that can never succeed as it stands: final,
    /// shown as they are, never waited on.
    static let finalLines: Set<String> = [HaBrainText.notBound, HaBrainText.paused, HaBrainText.brainTooOld,
                                          HaBrainText.noInstall]

    static func finalLine(_ error: Error) -> String? {
        guard let ha = error as? HaError else { return nil }
        guard finalLines.contains(ha.message) else { return nil }
        return ha.message
    }

    /// The line for a reply that is not a 202; nil for a 202.
    public static func line(for reply: HaBrainCommandReply) -> String? {
        switch reply {
        case .accepted: nil
        case .watchOnly: watchOnly
        case .noLocation: noLocation
        case .tooMany: tooMany
        case .refused(let word): refusalWords[word] ?? HaBrainText.commandRefused
        }
    }

    /// The line for a call that found no brain to ask, as a snapshot read would say it.
    public static func line(for error: Error) -> String {
        if let line = finalLine(error) { return line }
        return switch HaClient.brainProbe(for: error) {
        case .notAllowed: CpBrainText.notAllowed
        case .signedOut: CpBrainText.haSignIn
        case .present, .notInstalled, .unreachable, .noAnswer: CpBrainText.unreachable
        }
    }
}

/// Home Assistant's brain calls a command makes, as closures (the app passes `HaClient`'s).
public struct CpBrainCommandCalls: Sendable {
    public let send: @Sendable (_ word: String, _ requestId: String, _ minutes: Int?, _ target: HaBrainTarget?)
        async throws -> HaBrainCommandReply
    public let snapshotJson: @Sendable () async throws -> Data
    /// `stop` with its session (`stopTarget`); nil where there is none to send it with, and then
    /// Stop is never sent.
    public let sendStop: (@Sendable (_ requestId: String, _ stopTarget: HaBrainStopTarget) async throws -> HaBrainCommandReply)?
    /// A confirmed `watchOnlyOff` (`confirmed: true`); nil where there is none, and then it is
    /// never sent.
    public let sendConfirmed: (@Sendable (_ word: String, _ requestId: String) async throws -> HaBrainCommandReply)?

    public init(send: @escaping @Sendable (String, String, Int?, HaBrainTarget?) async throws -> HaBrainCommandReply,
                snapshotJson: @escaping @Sendable () async throws -> Data,
                sendStop: (@Sendable (String, HaBrainStopTarget) async throws -> HaBrainCommandReply)? = nil,
                sendConfirmed: (@Sendable (String, String) async throws -> HaBrainCommandReply)? = nil) {
        self.send = send; self.snapshotJson = snapshotJson; self.sendStop = sendStop
        self.sendConfirmed = sendConfirmed
    }

    /// This build's brain instance (`HaBrainInstance.bundled`) and this install's id
    /// (`CpPushInstallId`): the phone route's `X-Hearth-Install` and every command's `deviceId`, so
    /// the brain acts on this install's account and pushes a run to the phone that started it.
    /// Both are required, so no path can leave them out (nil install is a deliberate "none").
    /// `via`: where on the phone the owner sent the commands from (the brain's request row); nil
    /// sends none.
    public init(_ client: HaClient, instance: HaBrainInstance, install: String?, via: HaBrainCommandVia? = nil) {
        self.init(send: { word, id, minutes, target in
            try await client.brainCommand(word, requestId: id, minutes: minutes, target: target, via: via,
                                          instance: instance, install: install)
        }, snapshotJson: { try await client.brainSnapshotJson(instance, install: install) }, sendStop: { id, stopTarget in
            try await client.brainCommand("stop", requestId: id, minutes: nil, stopTarget: stopTarget, via: via,
                                          instance: instance, install: install)
        }, sendConfirmed: { word, id in
            try await client.brainCommand(word, requestId: id, minutes: nil, confirmed: true, via: via,
                                          instance: instance, install: install)
        })
    }
}

/// Sends one command and waits for its outcome (spec §5.4): the snapshot is read every second
/// for the request's row until it is final (`finished`, `failed` or `dropped`).
///
/// Two bounds, both from the start. A request the brain never shows (no row, no read) is given up
/// on at `ackWindow`, as the timeout. One the brain shows `running` is waited on up to
/// `resultWindow`: a join after an expired ChargePoint session takes the brain a re-sign-in, the
/// join and its reads (about 18 s in QA, 2026-12-11), so the old single 15 s deadline called a
/// join that went on to finish a failure and never sent `autoOn`. Still running at
/// `resultWindow` is `.stillRunning`, never a failure. `resultWindow` also bounds the POST, each
/// read and the waits between them; a call still in flight then is cancelled.
public enum CpBrainCommandRun {
    public static let pollInterval: TimeInterval = 1
    /// A waiting intent's pace (`fastWait`): its row read about three times a second.
    public static let fastPollInterval: TimeInterval = 0.3
    /// Set by a confirm step whose intent waits for the result (`cpConfirmWaitsForResult`): rows
    /// are read every `fastPollInterval`, and a finished row is done only once the brain's re-read
    /// of it is too (`readingAfter` no longer names it), so the card it reloads to is current.
    @TaskLocal public static var fastWait = false
    /// The longest a fast wait waits for the brain's re-read after the row is done.
    public static let fastSettleFor: TimeInterval = 6
    /// How long a request the brain has not shown yet is looked for.
    public static let ackWindow: TimeInterval = 15
    /// How long a request the brain shows `running` is waited on.
    public static let resultWindow: TimeInterval = 60

    public typealias Clock = @Sendable () -> Date
    public typealias Sleep = @Sendable (TimeInterval) async -> Void

    /// `window` (the result bound) and `timer` are the deadline (tests shorten it); a request not
    /// seen yet is looked for until `ackWindow` or `window`, whichever is sooner. `clock` and
    /// `sleep` pace the reads. `onSent` runs once the brain has answered the POST (accepted,
    /// refused, or no answer), before any wait on the request's row: a confirm step's intent
    /// returns there (`CpCommandHandoff`), so the widget can draw the command running. `looksFirst`:
    /// `requestId` may have reached the brain before (QA-312): its row is read first, and it is sent
    /// only when no row is found. The brain runs one id at most once.
    public static func run(_ request: CpBrainCommandRequest, target: HaBrainTarget?,
                           requestId: String = CpBrainCommandRequest.newRequestId(), looksFirst: Bool = false,
                           calls: CpBrainCommandCalls, window: TimeInterval = resultWindow, clock: @escaping Clock = Date.init,
                           sleep: @escaping Sleep = realSleep, timer: @escaping Sleep = realSleep,
                           onSent: @escaping @Sendable () async -> Void = {})
        async -> CpBrainCommandResult {
        // Fail closed: without the offer the owner saw, an offer command is never sent; nor Stop
        // without the session it stops.
        if request.takesTarget, target == nil { return .failed(CpBrainCommandText.offerChanged) }
        if request.word == "stop", request.stopTarget == nil || calls.sendStop == nil {
            return .failed(CpBrainCommandText.stopUnavailable)
        }
        // Ruling M7: watch-only off only as the owner confirmed it, and only through a call that
        // says so.
        if request.word == CpBrainCommandRequest.confirmedWord, !request.confirmed || calls.sendConfirmed == nil {
            return .failed(CpBrainCommandText.confirmFirst)
        }
        let seen = SeenRunning()
        let first = await withTaskGroup(of: CpBrainCommandResult?.self) { group in
            group.addTask {
                await send(request, target: target, requestId: requestId, looksFirst: looksFirst, calls: calls, window: window,
                           clock: clock, sleep: sleep, seen: seen, onSent: onSent)
            }
            group.addTask {
                await timer(window)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if let first { return first }
        // The bound passed with a call in flight: running if the brain ever said so.
        return await seen.value ? .stillRunning : .failed(CpBrainCommandText.timeout)
    }

    /// Steps in order (Join + Auto), each waiting for its outcome before the next is sent. The
    /// next step goes only after one `finished`: the first that failed, or is still running at
    /// the bound, ends the run with its result. `onSent`: after each step's POST is answered (the
    /// first one is the hand-off; later ones change nothing there).
    public static func runSteps(_ steps: [CpBrainCommandRequest], calls: CpBrainCommandCalls,
                                requestId: @Sendable () -> String = CpBrainCommandRequest.newRequestId,
                                clock: @escaping Clock = Date.init, sleep: @escaping Sleep = realSleep,
                                timer: @escaping Sleep = realSleep,
                                onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult {
        var result = CpBrainCommandResult.failed(CpBrainCommandText.cardChanged)
        for step in steps {
            result = await run(step, target: nil, requestId: requestId(), calls: calls, clock: clock,
                               sleep: sleep, timer: timer, onSent: onSent)
            if result != .done { return result }
        }
        return result
    }

    @Sendable public static func realSleep(_ seconds: TimeInterval) async {
        do { try await Task.sleep(for: .seconds(seconds)) } catch {
            // Cancelled: the caller checks `Task.isCancelled` and stops.
        }
    }

    private static func send(_ request: CpBrainCommandRequest, target: HaBrainTarget?, requestId: String,
                             looksFirst: Bool, calls: CpBrainCommandCalls, window: TimeInterval, clock: Clock, sleep: Sleep,
                             seen: SeenRunning, onSent: @Sendable () async -> Void) async -> CpBrainCommandResult {
        let start = clock()
        let earlier = looksFirst ? await row(of: requestId, calls: calls) : nil
        let answered: CpBrainCommandResult?
        switch earlier {
        case .finished: answered = .done
        case .ended(let note): answered = .failed(CpBrainRequestRow.ownerLine(note))
        case .running:
            await seen.mark()
            answered = nil
        case nil: answered = await post(request, target: target, requestId: requestId, calls: calls)
        }
        // However the POST ended, the brain has had its chance at the request: the hand-off.
        await onSent()
        if let final = answered { return final }
        let bounds = Bounds(unseen: start.addingTimeInterval(min(ackWindow, window)),
                            running: start.addingTimeInterval(window))
        return await outcome(of: requestId, calls: calls, bounds: bounds, clock: clock, sleep: sleep, seen: seen)
    }

    /// The row `requestId` has now; nil when it has none or the brain can't be read (the same id is
    /// then sent, as a confirm step's Try again does: `cpConfirmRetryStep`).
    private static func row(of requestId: String, calls: CpBrainCommandCalls) async -> CpBrainRequestRow.Outcome? {
        guard let data = try? await calls.snapshotJson() else { return nil }
        return CpBrainRequestRow.outcome(of: requestId, in: data)
    }

    /// The command's POST: nil when the brain took it, or may have: no answer at all (a lost 202),
    /// any 401 (QA-292), and a 502, 503 or 504, which can come from between the phone and the brain
    /// after the brain took it (QA-312). Its row is then looked for. Else the final result: an
    /// answer that says the brain refused it, or that there is none.
    private static func post(_ request: CpBrainCommandRequest, target: HaBrainTarget?, requestId: String,
                             calls: CpBrainCommandCalls) async -> CpBrainCommandResult? {
        do {
            let reply: HaBrainCommandReply
            if request.word == "stop", let stopTarget = request.stopTarget, let sendStop = calls.sendStop {
                reply = try await sendStop(requestId, stopTarget)
            } else if request.confirmed, let sendConfirmed = calls.sendConfirmed {
                reply = try await sendConfirmed(request.word, requestId)
            } else {
                reply = try await calls.send(request.word, requestId, request.minutes, request.takesTarget ? target : nil)
            }
            return CpBrainCommandText.line(for: reply).map { .failed($0) }
        } catch {
            if let line = CpBrainCommandText.finalLine(error) { return .failed(line) }
            // Never a failure: Try again after one is a new request, and this one may have been done.
            if haAnswered401(error) { return nil }
            switch HaClient.brainProbe(for: error) {
            case .noAnswer, .unreachable: return nil
            case .present, .notInstalled, .notAllowed, .signedOut: return .failed(CpBrainCommandText.line(for: error))
            }
        }
    }

    /// When to stop looking: `unseen` for a request the brain has not shown, `running` for one it has.
    private struct Bounds {
        let unseen: Date
        let running: Date
        func passed(_ now: Date, seenRunning: Bool) -> Bool { now >= (seenRunning ? running : unseen) }
    }

    private static func outcome(of requestId: String, calls: CpBrainCommandCalls, bounds: Bounds,
                                clock: Clock, sleep: Sleep, seen: SeenRunning) async -> CpBrainCommandResult {
        var seenRunning = await seen.value
        let fast = fastWait
        var finishedAt: Date?
        while !Task.isCancelled, !bounds.passed(clock(), seenRunning: seenRunning) {
            await sleep(fast ? fastPollInterval : pollInterval)
            if Task.isCancelled { break }
            // A read that fails, or a row not there yet, is asked again until the bound. The read's
            // error is not the outcome: the brain may still finish the request.
            let data: Data
            do { data = try await calls.snapshotJson() } catch {
                // Signed out: no later read can answer either. Not known how it ended; the card's own read asks for the sign-in.
                if haSignedOut(error) { break }
                continue
            }
            guard let outcome = CpBrainRequestRow.outcome(of: requestId, in: data) else { continue }
            switch outcome {
            case .running:
                if !seenRunning { await seen.mark() }
                seenRunning = true
            case .finished:
                // A fast wait also waits out the brain's re-read, a few seconds at most.
                guard fast, CpBrainViewDecoder.readingAfter(data)?.lowercased() == requestId.lowercased(),
                      clock().timeIntervalSince(finishedAt ?? clock()) < fastSettleFor else { return .done }
                if finishedAt == nil { finishedAt = clock() }
                seenRunning = true
            case .ended(let note): return .failed(CpBrainRequestRow.ownerLine(note))
            }
        }
        return seenRunning ? .stillRunning : .failed(CpBrainCommandText.timeout)
    }
}

/// Whether the brain has shown a request `running`: read when the bound cancels a call in flight.
actor SeenRunning {
    private(set) var value = false
    func mark() { value = true }
}

/// One row of the snapshot's `requests` (the brain's `BrainRequest`): only its id, outcome and note.
public enum CpBrainRequestRow {
    public enum Outcome: Sendable, Equatable {
        /// `running`: received or started, not ended yet.
        case running
        case finished
        /// `failed` or `dropped`, with the brain's note (nil when it gave none).
        case ended(String?)
    }

    /// The longest note passed on (the brain's are one short sentence).
    static let maxNoteLength = 200

    /// The outcome of `requestId` in a snapshot body; nil when the row is not there or unreadable.
    public static func outcome(of requestId: String, in data: Data) -> Outcome? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["requests"] as? [[String: Any]] else { return nil }
        let id = requestId.lowercased()
        guard let row = rows.first(where: { ($0["id"] as? String)?.lowercased() == id }),
              let word = row["outcome"] as? String else { return nil }
        switch word {
        case "finished": return .finished
        case "failed", "dropped": return .ended(note(row["note"]))
        default: return .running
        }
    }

    /// The line the owner sees for an ended request: the brain's note, unless it is missing or
    /// carries a number (an HTTP code, an id), as the brain's own alerts decide.
    public static func ownerLine(_ note: String?) -> String {
        guard let note, !note.isEmpty, note.rangeOfCharacter(from: .decimalDigits) == nil else {
            return CpBrainCommandText.notDone
        }
        return note
    }

    private static func note(_ raw: Any?) -> String? {
        guard let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return String(text.prefix(maxNoteLength))
    }
}

/// The one switch for commands, as `CpReadRoute` is for reads: outside brain mode today's path
/// alone; in brain mode the brain alone, and only for a key drawn from this account's brain card.
public enum CpCommandRoute {
    public static func perform(_ name: String, origin: String, scope: String?, brainMode: Bool,
                               snoozeMinutes: Int? = nil,
                               brain: @Sendable (CpBrainCommandRequest, HaBrainTarget?) async -> Void,
                               refuse: @Sendable (_ name: String, _ line: String) async -> Void,
                               phone: @Sendable () async -> Void) async {
        guard brainMode else { return await phone() }
        guard let key = brainKey(origin, scope: scope),
              var request = CpBrainCommandRequest.action(name, snoozeMinutes: snoozeMinutes) else {
            return await refuse(name, CpBrainCommandText.cardChanged)
        }
        if request.word == "stop" {
            // Stop goes only to a brain whose card said it can stop, with the session it showed.
            guard key.stopIsLive else { return await refuse(name, CpBrainCommandText.stopUnavailable) }
            request.stopTarget = key.stopTarget
        }
        // Fail closed: an offer command is only ever sent with the offer the owner saw.
        if request.takesTarget, key.target == nil { return await refuse(name, CpBrainCommandText.offerChanged) }
        await brain(request, key.target)
    }

    /// `joinAuto`: the brain takes Join + Auto as one command (`autoSteps`).
    public static func setAuto(_ desired: String, origin: String, scope: String?, brainMode: Bool,
                               joinAuto: Bool = false,
                               brain: @Sendable ([CpBrainCommandRequest]) async -> Void,
                               refuse: @Sendable (_ name: String, _ line: String) async -> Void,
                               phone: @Sendable () async -> Void) async {
        guard brainMode else { return await phone() }
        guard brainKey(origin, scope: scope) != nil,
              let steps = CpBrainCommandRequest.autoSteps(desired, joinAuto: joinAuto) else {
            return await refuse(desired == CpDesiredAutoAction.pause.rawValue ? CpBrainCommandRequest.autoOffName : "auto",
                                CpBrainCommandText.cardChanged)
        }
        await brain(steps)
    }

    private static func brainKey(_ origin: String, scope: String?) -> CpBrainKeyOrigin? {
        guard let scope, let key = CpBrainKeyOrigin.decode(origin), key.scope == scope else { return nil }
        return key
    }
}
