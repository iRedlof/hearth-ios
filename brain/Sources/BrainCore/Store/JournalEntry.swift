import Foundation

/// One line of an account's event journal (`EventJournal`): the brain's own record of what it was
/// asked, what it called, what it saw and what it told the phone, kept so a complaint ("at 5:10 the
/// widget still said #3") can be traced to the exact timeline.
///
/// Every field is a fixed word, a number, a time, an id the brain made, or a short note written by
/// the brain itself. No field ever holds a password, email, session id, cookie, push token or a
/// ChargePoint reply body; the whole line is also scrubbed by `Redactor` before it is written.
/// Fields that do not apply are left out of the JSON line.
public struct JournalEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A phone, dashboard or brain request was received (`request`, `command`, `source`, `via`).
        case request
        /// A step of a request (`request`, `label`, `tone`, `note`).
        case requestStep
        /// A request finished (`request`, `outcome`, `note`, `ms`: since it was received).
        case requestDone
        /// One ChargePoint call (`host`, `call`, `lane`, `outcome`, `http`, `ms`, `gateWaitMs`).
        case cpCall
        /// The waitlist the readings show changed (`from`, `to`, `position`, `deadline`, `charging`;
        /// on an offer, `offerAlert` and `owned`).
        case state
        /// The run started (`source`, `autoOn`) or ended (`note`: why).
        case run
        /// Auto was turned on or off for the run (`autoOn`).
        case auto
        /// One push (`push`, `priority`, `outcome`: queued, coalesced, sent, failed or skipped,
        /// `why`, `device`, and what it shows: `phase`, `position`, `deadline`, `kwh`, `alert`).
        case push
        /// A password sign-in finished (`outcome`: ok or failed, `note`: why it failed).
        case signIn
        /// A ChargePoint host refused the session (HTTP 401; `host`, `ms`: the session's age).
        case signedOut
        /// The brain ended the session itself (`note`: why).
        case sessionEnded
        /// The charging numbers' watch (QA-45, 0.3.29; `outcome`: empty, stale, held, signedIn,
        /// notSignedIn, unavailable or back; `note`; `kwh` when back). Never a reply body.
        case chargingNumbers
        /// Something went wrong (`note`).
        case error
        /// The journal's own notes (a day's file is full).
        case journal
        /// A phone registered its push tokens (`device`, and how many of each: `activityTokens`,
        /// `pushToStartTokens`, `widgetTokens`, `alertTokens`); never a token itself.
        case registration
        /// The daily self-check's result (`outcome`: ok, p2, p1 or p0; `note`: its findings).
        case selfCheck
        /// One entry of the phone's own record (0.3.26, `POST /v1/phone/diagnostics`; source
        /// `phone`): `phoneEvent` (intent, reload, liveActivity, read, app, error), `name`, and as
        /// it applies `surface`, `outcome`, `code`, `note` (its message), `ms`, `http`, `why` (a
        /// reload's reason), `drawn` (the card's state kind), `app` (version), `hasToken`, and the
        /// phone's times `phoneAt`, `tapAt`, `ringAt`. `t` is when the brain received it.
        case phone
        /// A station-details window (the Excluded chargers page, QA-87, 0.3.41): `outcome` wanted
        /// (`source`: which kind of client opened it, a fixed word; `deadline`: until when) or
        /// ended (`deadline`: when it ended).
        case stationInfo
        /// The brain is back after it was off (QA-127, 0.3.42; `outcome`: clean, unclean or unknown, how it
        /// stopped; `ms`: how long it was off, up to `t`; `note`: that in words), or its alert was not sent after all
        /// (`outcome`: alertCancelled; `note`: why).
        case downtime
        /// What a charge shows of its ChargePoint session's age (QA-181, 0.3.42; `outcome`: started, reply
        /// or numbers; `ms`: the session's age; `why`: a fixed word, or a reply's shape; `note`).
        case chargeSession
    }

    /// The line's own id (a lowercase UUID, set when it is logged): the admin view's cursor.
    public var id = ""
    public var t: Date
    /// The order lines were logged in this process (a restart starts again at 1).
    public var seq: Int = 0
    public var kind: Kind
    /// The request a line belongs to (its lowercase id).
    public var request: String?
    public var command: String?
    public var source: String?
    public var via: String?
    public var label: String?
    public var tone: String?
    public var outcome: String?
    public var note: String?
    public var host: String?
    public var call: String?
    public var lane: String?
    public var http: Int?
    public var ms: Int?
    public var gateWaitMs: Int?
    public var from: String?
    public var to: String?
    public var position: Int?
    public var deadline: Date?
    public var charging: Bool?
    public var autoOn: Bool?
    public var push: String?
    public var priority: Int?
    public var device: String?
    public var why: String?
    public var phase: String?
    public var kwh: Double?
    public var alert: String?
    public var activityTokens: Int?
    public var pushToStartTokens: Int?
    public var widgetTokens: Int?
    public var alertTokens: Int?
    /// On an offer's `state` line: whether the owner's alert for it (the offer alert, or the
    /// second-offer alert once the snooze is spent) was on. A setting only, never its content.
    public var offerAlert: Bool?
    /// On an offer's `state` line: whether the brain had a run with a phone to tell then
    /// (`runPushDevice`); only that phone is told.
    public var owned: Bool?
    /// A `phone` line's fields (0.3.26): what the phone recorded, scrubbed on the phone and again
    /// here. Never a token, email, host, URL, address or name.
    public var phoneEvent: String?
    public var name: String?
    public var surface: String?
    public var code: String?
    public var drawn: String?
    public var app: String?
    public var hasToken: Bool?
    public var phoneAt: Date?
    public var tapAt: Date?
    public var ringAt: Date?
    /// The phone's own id for the entry (`CpPhoneDiagnostic.seq`): with `device` (the phone's
    /// opaque id), what a re-sent entry is known by.
    public var phoneSeq: Int?
    /// The phone's ring the seq counts in (`CpPhoneDiagnostic.epoch`).
    public var phoneEpoch: String?

    public init(t: Date, kind: Kind) {
        self.t = t
        self.kind = kind
    }

    /// A copy with `change` applied.
    func with(_ change: (inout JournalEntry) -> Void) -> JournalEntry {
        var next = self
        change(&next)
        return next
    }
}

// MARK: - The lines the brain logs

extension JournalEntry {
    static func request(id: UUID, command: String, source: String, via: String?, at t: Date) -> JournalEntry {
        JournalEntry(t: t, kind: .request).with {
            $0.request = id.uuidString.lowercased()
            $0.command = command
            $0.source = source
            $0.via = via
        }
    }

    /// The journal's line for a store event; nil for the events it logs itself, with more detail
    /// (ChargePoint calls: `CpCallJournal`; pushes: `PushCenter`; received requests: the receive).
    static func mirroring(_ event: BrainEvent, at t: Date) -> JournalEntry? {
        switch event {
        case .login(let ok, let reason):
            return JournalEntry(t: t, kind: .signIn).with {
                $0.outcome = ok ? "ok" : "failed"
                $0.note = reason
            }
        case .logout(let host, let sessionAge):
            return JournalEntry(t: t, kind: .signedOut).with {
                $0.host = host.rawValue
                $0.ms = Int((sessionAge * 1000).rounded())
            }
        case .requestStep(let id, let label, let detail, let tone):
            return JournalEntry(t: t, kind: .requestStep).with {
                $0.request = id.uuidString.lowercased()
                $0.label = label
                $0.note = detail
                $0.tone = tone
            }
        case .requestFinished(let id, let outcome, let note):
            return JournalEntry(t: t, kind: .requestDone).with {
                $0.request = id.uuidString.lowercased()
                $0.outcome = outcome
                $0.note = note
            }
        case .error(let text):
            return JournalEntry(t: t, kind: .error).with { $0.note = text }
        case .sessionEnded(let reason):
            return JournalEntry(t: t, kind: .sessionEnded).with { $0.note = reason.rawValue }
        case .call, .callBlocked, .requestReceived, .push:
            return nil
        }
    }
}
