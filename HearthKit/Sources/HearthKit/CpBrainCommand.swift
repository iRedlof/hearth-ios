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

    /// The brain checks the offer for these, and refuses a target on any other.
    static let targetedWords: Set<String> = ["accept", "snooze", "rejoin", "still", "done"]

    public var takesTarget: Bool { Self.targetedWords.contains(word) }

    /// A card, widget or Live Activity key. `stop` and `open` (and anything else) have no brain
    /// word: nil, so they can never be sent.
    public static func action(_ name: String) -> CpBrainCommandRequest? {
        switch name {
        case "join", "leave", "accept", "still", "done":
            return CpBrainCommandRequest(word: name, minutes: nil, feedbackName: name)
        case "snooze":
            return CpBrainCommandRequest(word: "snooze", minutes: CP_AUTO_SNOOZE_SECONDS / 60, feedbackName: name)
        case "unsnooze", "rejoin":
            return CpBrainCommandRequest(word: "rejoin", minutes: nil, feedbackName: "rejoin")
        default:
            return nil
        }
    }

    /// The Auto pill and switch (`CpDesiredAutoAction`), as the brain's steps, run in order:
    /// Join + Auto is `join` and, once it finished, `autoOn`; resume is `autoOn`; pause `autoOff`.
    public static func autoSteps(_ desired: String) -> [CpBrainCommandRequest]? {
        let autoOn = CpBrainCommandRequest(word: "autoOn", minutes: nil, feedbackName: "auto")
        switch CpDesiredAutoAction(rawValue: desired) {
        case .join: return [CpBrainCommandRequest(word: "join", minutes: nil, feedbackName: "join"), autoOn]
        case .resume: return [autoOn]
        case .pause: return [CpBrainCommandRequest(word: "autoOff", minutes: nil, feedbackName: "autoOff")]
        case nil: return nil
        }
    }

    /// A fresh request id: a lowercase version 4 UUID.
    public static func newRequestId() -> String { UUID().uuidString.lowercased() }
}

/// What a brain command came to.
public enum CpBrainCommandResult: Sendable, Equatable {
    case done
    /// The owner line to show (the brain's note, or one of `CpBrainCommandText`).
    case failed(String)
}

/// Owner lines for a command, in the Hearth Brain dashboard's wording. None names an HTTP code,
/// an id or the phone's own ChargePoint sign-in.
public enum CpBrainCommandText {
    public static let watchOnly = "Watch-only: the brain won’t act on your account yet"
    public static let noLocation = CpBrainText.brainNoLocation
    public static let tooMany = "Too many requests — try again in a moment"
    public static let offerChanged = "The offer changed — check the card and try again"
    public static let timeout = "Hearth Brain didn’t answer — check the ChargePoint app"
    /// A request the brain ended without saying why.
    public static let notDone = "Hearth Brain couldn’t do that — check the ChargePoint app"
    /// A key from a card Hearth no longer shows (drawn before brain mode, for another account, or
    /// a command the brain has no word for).
    public static let cardChanged = CpFeedback.detailsChanged.message

    /// The 409 words the brain explains (ruling S2); any other refusal is the plain line, never the word.
    static let refusalWords: [String: String] = [
        "watch-only": watchOnly, "no-location": noLocation, "not-signed-in": CpBrainText.brainSignedOut,
    ]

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
        switch HaClient.brainProbe(for: error) {
        case .notAllowed: CpBrainText.notAllowed
        case .signedOut: CpBrainText.haSignIn
        case .present, .notInstalled, .unreachable, .noAnswer: CpBrainText.unreachable
        }
    }
}

/// Home Assistant's two brain calls a command makes, as closures (the app passes `HaClient`'s).
public struct CpBrainCommandCalls: Sendable {
    public let send: @Sendable (_ word: String, _ requestId: String, _ minutes: Int?, _ target: HaBrainTarget?)
        async throws -> HaBrainCommandReply
    public let snapshotJson: @Sendable () async throws -> Data

    public init(send: @escaping @Sendable (String, String, Int?, HaBrainTarget?) async throws -> HaBrainCommandReply,
                snapshotJson: @escaping @Sendable () async throws -> Data) {
        self.send = send; self.snapshotJson = snapshotJson
    }

    /// `deviceId`: this install's id (`CpPushInstallId`), named on every command so the brain
    /// pushes a run to the phone that started it. Required, so no command path can leave it out.
    public init(_ client: HaClient, deviceId: String?) {
        self.init(send: { word, id, minutes, target in
            try await client.brainCommand(word, requestId: id, minutes: minutes, target: target, deviceId: deviceId)
        }, snapshotJson: { try await client.brainSnapshotJson() })
    }
}

/// Sends one command and waits for its outcome (spec §5.4): the snapshot is read every second
/// for the request's row. One deadline, `ackWindow` from the start, bounds everything: the POST,
/// each read and the waits between them; a call still in flight then is cancelled.
public enum CpBrainCommandRun {
    public static let pollInterval: TimeInterval = 1
    public static let ackWindow: TimeInterval = 15

    public typealias Clock = @Sendable () -> Date
    public typealias Sleep = @Sendable (TimeInterval) async -> Void

    /// `window` and `timer` are the deadline (tests shorten it); `clock` and `sleep` pace the reads.
    public static func run(_ request: CpBrainCommandRequest, target: HaBrainTarget?,
                           requestId: String = CpBrainCommandRequest.newRequestId(), calls: CpBrainCommandCalls,
                           window: TimeInterval = ackWindow, clock: @escaping Clock = Date.init,
                           sleep: @escaping Sleep = realSleep, timer: @escaping Sleep = realSleep)
        async -> CpBrainCommandResult {
        // Fail closed: without the offer the owner saw, an offer command is never sent.
        if request.takesTarget, target == nil { return .failed(CpBrainCommandText.offerChanged) }
        return await withTaskGroup(of: CpBrainCommandResult?.self) { group in
            group.addTask {
                await send(request, target: target, requestId: requestId, calls: calls, window: window,
                           clock: clock, sleep: sleep)
            }
            group.addTask {
                await timer(window)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failed(CpBrainCommandText.timeout)
        }
    }

    /// Steps in order (Join + Auto), each waiting for its outcome before the next is sent; the
    /// first that fails ends the run with its line.
    public static func runSteps(_ steps: [CpBrainCommandRequest], calls: CpBrainCommandCalls,
                                requestId: @Sendable () -> String = CpBrainCommandRequest.newRequestId,
                                sleep: @escaping Sleep = realSleep) async -> CpBrainCommandResult {
        var result = CpBrainCommandResult.failed(CpBrainCommandText.cardChanged)
        for step in steps {
            result = await run(step, target: nil, requestId: requestId(), calls: calls, sleep: sleep)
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
                             calls: CpBrainCommandCalls, window: TimeInterval, clock: Clock, sleep: Sleep)
        async -> CpBrainCommandResult {
        let start = clock()
        do {
            let reply = try await calls.send(request.word, requestId, request.minutes,
                                             request.takesTarget ? target : nil)
            if let line = CpBrainCommandText.line(for: reply) { return .failed(line) }
        } catch {
            // No answer at all: the brain may still have taken it (a lost 202), so its row is
            // looked for. An answer that says there is no brain to ask is final.
            guard HaClient.brainProbe(for: error) == .noAnswer else { return .failed(CpBrainCommandText.line(for: error)) }
        }
        return await outcome(of: requestId, calls: calls, until: start.addingTimeInterval(window),
                             clock: clock, sleep: sleep)
    }

    private static func outcome(of requestId: String, calls: CpBrainCommandCalls, until deadline: Date,
                                clock: Clock, sleep: Sleep) async -> CpBrainCommandResult {
        while !Task.isCancelled, clock() < deadline {
            await sleep(pollInterval)
            if Task.isCancelled { break }
            // A read that fails, or a row not there yet, is asked again until the deadline.
            guard let data = try? await calls.snapshotJson(),
                  let outcome = CpBrainRequestRow.outcome(of: requestId, in: data) else { continue }
            switch outcome {
            case .running: continue
            case .finished: return .done
            case .ended(let note): return .failed(CpBrainRequestRow.ownerLine(note))
            }
        }
        return .failed(CpBrainCommandText.timeout)
    }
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

/// What a brain-mode key carries in place of the phone's rendered origin: the Home Assistant
/// account the card was drawn for and the offer it showed (the snapshot's `target`).
public struct CpBrainKeyOrigin: Codable, Sendable, Equatable {
    public static let prefix = "hearth-brain-v1:"
    /// The longest origin read, as the phone's own origin.
    static let maximumBytes = 4_096

    public let scope: String
    public let target: HaBrainTarget?

    public init(scope: String, target: HaBrainTarget?) { self.scope = scope; self.target = target }

    public var encoded: String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        let value = Self.prefix + String(decoding: data, as: UTF8.self)
        return value.utf8.count <= Self.maximumBytes ? value : nil
    }

    public static func decode(_ value: String) -> CpBrainKeyOrigin? {
        guard value.utf8.count <= maximumBytes, value.hasPrefix(prefix) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(value.dropFirst(prefix.count).utf8))
    }
}

/// The one switch for commands, as `CpReadRoute` is for reads: outside brain mode today's path
/// alone; in brain mode the brain alone, and only for a key drawn from this account's brain card.
public enum CpCommandRoute {
    public static func perform(_ name: String, origin: String, scope: String?, brainMode: Bool,
                               brain: @Sendable (CpBrainCommandRequest, HaBrainTarget?) async -> Void,
                               refuse: @Sendable (_ name: String, _ line: String) async -> Void,
                               phone: @Sendable () async -> Void) async {
        guard brainMode else { return await phone() }
        guard let key = brainKey(origin, scope: scope), let request = CpBrainCommandRequest.action(name) else {
            return await refuse(name, CpBrainCommandText.cardChanged)
        }
        // Fail closed: an offer command is only ever sent with the offer the owner saw.
        if request.takesTarget, key.target == nil { return await refuse(name, CpBrainCommandText.offerChanged) }
        await brain(request, key.target)
    }

    public static func setAuto(_ desired: String, origin: String, scope: String?, brainMode: Bool,
                               brain: @Sendable ([CpBrainCommandRequest]) async -> Void,
                               refuse: @Sendable (_ name: String, _ line: String) async -> Void,
                               phone: @Sendable () async -> Void) async {
        guard brainMode else { return await phone() }
        guard brainKey(origin, scope: scope) != nil, let steps = CpBrainCommandRequest.autoSteps(desired) else {
            return await refuse("auto", CpBrainCommandText.cardChanged)
        }
        await brain(steps)
    }

    private static func brainKey(_ origin: String, scope: String?) -> CpBrainKeyOrigin? {
        guard let scope, let key = CpBrainKeyOrigin.decode(origin), key.scope == scope else { return nil }
        return key
    }
}
