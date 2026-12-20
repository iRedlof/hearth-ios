import Foundation

/// The fixed words the app, its widgets and its Live Activity record in the phone's diagnostics
/// ring (`CpPhoneDiagnosticsStore`, brain 0.3.26). Pure: each hook passes in what it saw and gets
/// back the entry's words, never free text: a failure is its reason code, an error its type, and a
/// message only one of the app's own fixed lines (never `localizedDescription`, which can carry a
/// host or a URL). Nothing here names a person, a place, a charger, a device or a token.
public enum CpPhoneDiagnosticWords {
    /// Where on the phone it happened.
    public enum Surface: String, Sendable, CaseIterable {
        case app, widget, liveActivity
    }

    /// The account an entry belongs to: the signed-in Home Assistant connection and the brain
    /// account this install is linked to (`-` when none). Nil when Home Assistant is not signed in:
    /// such an entry is kept but never uploaded.
    public static func scope(haScope: String?, linkedAccount: String?) -> String? {
        guard let haScope, !haScope.isEmpty else { return nil }
        let account = linkedAccount.flatMap { $0.isEmpty ? nil : $0 } ?? "-"
        return "\(haScope)|\(account)"
    }

    /// The surface a command was sent from (`HaBrainCommandVia`): Shortcuts, Settings, the card
    /// and the commute are the app's.
    public static func surface(_ via: HaBrainCommandVia) -> Surface {
        switch via {
        case .widget: .widget
        case .liveActivity: .liveActivity
        case .settings, .card, .commute, .intent: .app
        }
    }

    /// `1.4.2 (123)` from a bundle's Info.plist; nil when it has neither.
    public static func version(info: [String: Any]?) -> String? {
        let short = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        switch (short, build) {
        case let (short?, build?): return "\(short) (\(build))"
        case let (short?, nil): return short
        case let (nil, build?): return "(\(build))"
        case (nil, nil): return nil
        }
    }

    /// Whole milliseconds from `start` to `end`, never negative.
    public static func ms(from start: Date, to end: Date) -> Int {
        max(0, Int((end.timeIntervalSince(start) * 1000).rounded()))
    }

    // MARK: - Intent runs

    /// A command's outcome words: `done`, `failed` with its reason code, `timedOut` (the phone
    /// stopped waiting with the brain still running it) or `cancelled` (its process time ran out).
    /// Nil `result`: the phone's own ChargePoint path, which records its own outcome.
    public static func outcome(_ result: CpBrainCommandResult?, cancelled: Bool) -> (outcome: String?, code: String?) {
        if cancelled { return ("cancelled", nil) }
        switch result {
        case .done?: return ("done", nil)
        case .failed(let line)?: return ("failed", failureCode(line))
        case .stillRunning?: return ("timedOut", "stillRunning")
        case nil: return (nil, "phonePath")
        }
    }

    /// The short code for a command's owner line (`CpBrainCommandText`, `CpBrainText`,
    /// `HaBrainText`); `other` for any line it does not know (a brain's own note), which is never
    /// recorded as it is.
    public static func failureCode(_ line: String) -> String {
        failureCodes[line] ?? "other"
    }

    /// First wins: some lines are the same text under two names.
    static let failureCodes: [String: String] = Dictionary([
        (CpBrainCommandText.watchOnly, "watchOnly"), (CpBrainCommandText.noLocation, "noLocation"),
        (CpBrainCommandText.tooMany, "tooMany"), (CpBrainCommandText.offerChanged, "offerChanged"),
        (CpBrainCommandText.timeout, "timeout"), (CpBrainCommandText.stillWorking, "stillWorking"),
        (CpBrainCommandText.notDone, "notDone"), (CpBrainCommandText.cardChanged, "cardChanged"),
        (CpBrainCommandText.stopUnavailable, "stopUnavailable"), (CpBrainCommandText.confirmFirst, "confirmFirst"),
        (CpBrainCommandText.requestIdReused, "requestIdReused"),
        (CpBrainCommandText.autoNotStartedLine, "autoNotStarted"),
        (CpBrainText.unreachable, "unreachable"), (CpBrainText.notAllowed, "notAllowed"),
        (CpBrainText.updateHearth, "updateHearth"), (CpBrainText.updateBrain, "updateBrain"),
        (CpBrainText.notReadYet, "notReadYet"), (CpBrainText.haSignIn, "haSignIn"),
        (CpBrainText.brainSignedOut, "brainSignedOut"), (CpBrainText.notLinked, "notBound"),
        (HaBrainText.paused, "paused"), (HaBrainText.commandRefused, "refused"),
        (HaBrainText.brainTooOld, "brainTooOld"), (HaBrainText.noInstall, "noInstall"),
        (HaBrainText.brainError, "brainError"), (HaBrainText.notInstalled, "notInstalled"),
        (HaBrainText.badRequestId, "badRequestId"), (HaBrainText.pushRefused, "pushRefused"),
        (HaBrainText.pushNeedsUpdate, "pushNeedsUpdate"),
    ], uniquingKeysWith: { first, _ in first })

    /// One intent run's entry. `tapAt`: when it began; `ringAt`: when its running state was first
    /// written (the card's "Joining…", a confirm step loading), when known.
    public static func intent(_ name: String, surface: Surface, tapAt: Date, ringAt: Date?, now: Date,
                              result: CpBrainCommandResult?, cancelled: Bool) -> CpPhoneDiagnostic {
        let words = outcome(result, cancelled: cancelled)
        return CpPhoneDiagnostic(t: now, kind: .intent, name: name, surface: surface.rawValue, outcome: words.outcome,
                                 code: words.code, ms: ms(from: tapAt, to: now), tapAt: tapAt,
                                 ringAt: ringAt.flatMap { $0 >= tapAt.addingTimeInterval(-1) ? $0 : nil })
    }

    // MARK: - Errors

    /// What an error may say: its type (`URLError` with its code), an HTTP status, and a message
    /// only when it is one of the app's fixed lines.
    public struct ErrorWords: Sendable, Equatable {
        public let code: String
        public let http: Int?
        public let message: String?
        public let cancelled: Bool
    }

    public static func error(_ error: any Error) -> ErrorWords {
        switch error {
        case is CancellationError:
            return ErrorWords(code: "CancellationError", http: nil, message: nil, cancelled: true)
        case let url as URLError:
            return ErrorWords(code: "URLError \(url.code.rawValue)", http: nil, message: nil,
                              cancelled: url.code == .cancelled)
        case let ha as HaError:
            return ErrorWords(code: "HaError", http: (100...599).contains(ha.code) ? ha.code : nil,
                              message: fixedLines.contains(ha.message) ? ha.message : nil, cancelled: false)
        default:
            return ErrorWords(code: String(describing: type(of: error)), http: nil, message: nil, cancelled: false)
        }
    }

    /// The Home Assistant and brain lines a recorded error may carry as they are.
    static let fixedLines: Set<String> = CpBrainText.notices.union([
        HaBrainText.notAllowed, HaBrainText.notInstalled, HaBrainText.unreachable, HaBrainText.brainError,
        HaBrainText.notBound, HaBrainText.paused, HaBrainText.brainTooOld, HaBrainText.noInstall,
    ])

    // MARK: - Widget draws

    /// The ChargePoint card's state kind, never its site, charger or account: `confirm` (a key's
    /// step drawn), `unread` (nothing could be read), then from the state: `signedOut`, `noView`,
    /// `notQueued`, `noSite`, `inLine #3`, `offer`, `held`, `snoozed`, `charging`, `done`.
    public static func stateKind(_ state: CpState?, unread: Bool = false, confirm: Bool = false) -> String {
        if confirm { return "confirm" }
        if unread { return "unread" }
        guard let state else { return "noView" }
        if state.signedOut || state.account.needsReauth { return "signedOut" }
        guard let content = cpLiveContent(state) else {
            if case .notQueued = state.waitlist { return "notQueued" }
            return "noSite"
        }
        switch content.phase {
        case .inLine: return content.place.map { "inLine #\($0)" } ?? "inLine"
        case .offer: return "offer"
        case .held: return "held"
        case .snoozed: return "snoozed"
        case .charging: return "charging"
        case .done: return "done"
        }
    }

    /// A hint younger than this names the draw's reason.
    public static let hintFreshness: TimeInterval = 20
    /// A draw this much before the last timeline's own reload was asked for by someone else.
    public static let earlyDrawMargin: TimeInterval = 60

    /// Why WidgetKit drew the ChargePoint timeline: a fresh hint left by the code that asked for
    /// the reload (`intent`, `foreground`, `backgroundRefresh`, `app`), else `push` when the draw
    /// came well before the last timeline's own reload (a WidgetKit push, or the system), else
    /// `timeline` (its own schedule, or nothing known).
    public static func reloadReason(hint: CpWidgetReloadHint?, scheduledNext: Date?, now: Date) -> String {
        if let hint, now >= hint.at.addingTimeInterval(-1), now.timeIntervalSince(hint.at) <= hintFreshness {
            return hint.reason
        }
        if let scheduledNext, now < scheduledNext.addingTimeInterval(-earlyDrawMargin) { return "push" }
        return "timeline"
    }
}

/// Who last asked WidgetKit to reload the ChargePoint widget, and when: written to the App Group
/// beside each `reloadTimelines` call, read (and spent) by the widget's next draw.
public struct CpWidgetReloadHint: Codable, Sendable, Equatable {
    public enum Reason: String, Codable, Sendable, CaseIterable {
        case intent, foreground, backgroundRefresh, app
        /// The reload WidgetKit makes after an intent returns (F-96).
        case intentReturn
        /// The phone's own wait for a command saw its end, and redraws (F-96: a confirm's close,
        /// `CpBrainCommands`' refresh after the command).
        case ownWait
    }

    public let reason: String
    public let at: Date

    public init(_ reason: Reason, at: Date) {
        self.reason = reason.rawValue; self.at = at
    }

    public func encoded() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try? encoder.encode(self)   // a hint that cannot be kept only makes the reason `timeline`
    }

    /// Nil for no data, or data that does not read (an older app's).
    public static func decode(_ data: Data?) -> CpWidgetReloadHint? {
        guard let data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(CpWidgetReloadHint.self, from: data)
    }
}

/// The order an intent ends in: its redraw (the widget's reload, the activity's step) first, then
/// its diagnostics entry, so the tap's answer never waits on the write.
public enum CpPhoneDiagnosticsIntentEnd {
    @MainActor
    public static func redrawThenRecord(_ redraw: () async -> Void, _ record: () -> Void) async {
        await redraw()
        record()
    }
}
