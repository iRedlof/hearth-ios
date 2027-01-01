import Foundation
import HearthCore

// QA-181: does a charge that starts on an old ChargePoint session get its numbers? What each charge
// shows of it, journaled (`chargeSession` lines) and put in the daily report. It only watches: it asks
// ChargePoint nothing and decides nothing.

/// The words of a `chargeSession` line.
enum ChargeSessionWords {
    /// `outcome`: the charge was first seen (`ms`: the session's age then).
    static let started = "started"
    /// A reply without numbers, once per shape per charge.
    static let reply = "reply"
    /// The first reply with numbers (`why`: whether its session is older than the charge).
    static let numbers = "numbers"
    /// What became of the early sign-in (`EarlySignInPolicy`), once decided (`why`: signedIn, or why not).
    static let earlySignIn = "earlySignIn"
    static let signedInEarly = "signedIn"

    /// `why` on `started`: the brain had read nothing before it, so the charge may be older.
    static let startNotSeen = "startNotSeen"
    static let predates = "predates"
    static let newer = "newer"
    static let unknown = "unknown"

    static func age(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "session age not known" }
        return "session \(BrainDowntime.words(Int(seconds) * 1000)) old"
    }
}

/// The charge being watched, in memory (a restart in a charge starts it again, with its start not seen).
struct ChargeSessionWatch: Sendable, Equatable {
    /// A reply's code can change each time: no more lines than this per charge.
    static let mostShapes = 6

    private(set) var sessionId: Int64?
    private(set) var seenAt: Date?
    /// The last reading before the charge was seen; nil: the start was not seen.
    private(set) var before: Date?
    private var lastReading: Date?
    private var shapes: Set<String> = []
    private var numbersTold = false

    /// After a reading at `now`: whether it is the first of a charge.
    mutating func reading(charging id: Int64?, at now: Date) -> Bool {
        defer { lastReading = now }
        guard let id, id != sessionId else { return false }
        self = ChargeSessionWatch(sessionId: id, seenAt: now, before: lastReading)
        return true
    }

    /// Whether this shape is new in the charge.
    mutating func newShape(_ shape: String) -> Bool {
        shapes.count < Self.mostShapes && shapes.insert(shape).inserted
    }

    mutating func firstNumbers() -> Bool {
        defer { numbersTold = true }
        return !numbersTold
    }

    /// Whether a session made at `start` is older than the charge. Made between the last reading
    /// without the charge and the first with it: not known.
    func age(of start: Date?) -> String {
        guard let start, let seenAt else { return ChargeSessionWords.unknown }
        if start >= seenAt { return ChargeSessionWords.newer }
        guard let before, start <= before else { return ChargeSessionWords.unknown }
        return ChargeSessionWords.predates
    }

    init() {}
    private init(sessionId: Int64, seenAt: Date, before: Date?) {
        self.sessionId = sessionId
        self.seenAt = seenAt
        self.before = before
    }
}

extension AccountRuntime {
    /// After every reading, before its charging numbers are read.
    func noteChargeSeen(_ identity: CpObservedIdentity, at now: Date) {
        let id = StaleNumbersPolicy.charging(identity, runActive: true) ? identity.sessionID : nil
        guard chargeSession.reading(charging: id, at: now) else { return }
        let age = sessionAge(at: now), seen = chargeSession.before != nil
        logChargeSession(ChargeSessionWords.started, why: seen ? nil : ChargeSessionWords.startNotSeen, age: age,
                         note: (seen ? "Charging started" : "Charging when the brain started") + " · "
                             + ChargeSessionWords.age(age))
    }

    /// After every fresh 200 charging-detail reply for `sessionId`.
    func noteChargeReply(_ body: String, sessionId: Int64) {
        guard sessionId == chargeSession.sessionId,
              StaleNumbersPolicy.namedSession(body).map({ $0 == sessionId }) ?? true else { return }
        let now = clock.now(), age = sessionAge(at: now)
        switch StaleNumbersPolicy.classify(body) {
        case .dataDome:
            return
        case .empty:
            let shape = "\(StaleNumbersPolicy.emptyShape(body)) · \(StaleNumbersPolicy.errorAndNumbers(body))"
            guard chargeSession.newShape(shape) else { return }
            logChargeSession(ChargeSessionWords.reply, why: shape, age: age,
                             note: "No charging numbers: \(shape) · \(ChargeSessionWords.age(age))")
        case .numbers:
            guard chargeSession.firstNumbers() else { return }
            let than = chargeSession.age(of: signInState?.machine.sessionStartedAt)
            let words = switch than {
            case ChargeSessionWords.predates: "older than the charge"
            case ChargeSessionWords.newer: "newer than the charge"
            default: "older or newer than the charge: not known"
            }
            let wait = max(0, Int(now.timeIntervalSince(chargeSession.seenAt ?? now)))
            logChargeSession(ChargeSessionWords.numbers, why: than, age: age,
                             note: "First charging numbers · \(wait) s after charging was seen · "
                                 + "\(ChargeSessionWords.age(age)), \(words) · "
                                 + StaleNumbersPolicy.errorAndNumbers(body))
        }
    }

    func sessionAge(at now: Date) -> TimeInterval? {
        signInState?.machine.sessionStartedAt.map { max(0, now.timeIntervalSince($0)) }
    }

    func logChargeSession(_ outcome: String, why: String?, age: TimeInterval?, note: String) {
        journal.log(JournalEntry(t: clock.now(), kind: .chargeSession).with {
            $0.outcome = outcome
            $0.why = why
            $0.ms = age.map { Int(($0 * 1000).rounded()) }
            $0.note = note
        })
    }
}

/// One charge of the day in the daily report (QA-181). Told only: it never grades the day.
public struct DailyCharge: Codable, Sendable, Equatable {
    /// When the brain first saw it.
    public let at: Date
    /// False: it was charging already when the brain started.
    public let startSeen: Bool
    /// The ChargePoint session's age then; nil: not known.
    public let sessionAgeMin: Int?
    /// The replies without numbers, by shape (`StaleNumbersPolicy.emptyShape` and `errorAndNumbers`).
    public var emptyReplies: [String] = []
    /// The first numbers, this long after `at`; nil: none came.
    public var numbersAfterSec: Int?
    public var numbersSessionAgeMin: Int?
    /// Whether the session that gave them is older than the charge; nil: no numbers, or not known.
    public var numbersSessionPredates: Bool?

    /// The charges first seen in `lines`, with what followed in `after` (the next day's lines).
    static func all(_ lines: [JournalEntry], after: [JournalEntry]) -> [DailyCharge] {
        var charges: [DailyCharge] = []
        var open: DailyCharge?
        func close() {
            if let open { charges.append(open) }
            open = nil
        }
        for (index, line) in (lines + after).enumerated() {
            // Out of CHARGING: over (one odd reply inside it is no end, as `followCharging`).
            if line.kind == .state, line.charging == false, line.to != "CHARGING" { close() }
            guard line.kind == .chargeSession else { continue }
            switch line.outcome {
            case ChargeSessionWords.started:
                let seen = line.why != ChargeSessionWords.startNotSeen
                // A restart inside a charge: the same one.
                if !seen, open != nil { continue }
                close()
                guard index < lines.count else { return charges }
                open = DailyCharge(at: line.t, startSeen: seen, sessionAgeMin: line.ms.map { $0 / 60_000 })
            case ChargeSessionWords.reply:
                if let shape = line.why, open?.emptyReplies.contains(shape) == false { open?.emptyReplies.append(shape) }
            case ChargeSessionWords.numbers:
                guard let charge = open, charge.numbersAfterSec == nil else { continue }
                open?.numbersAfterSec = Int(line.t.timeIntervalSince(charge.at))
                open?.numbersSessionAgeMin = line.ms.map { $0 / 60_000 }
                open?.numbersSessionPredates = switch line.why {
                case ChargeSessionWords.predates: true
                case ChargeSessionWords.newer: false
                default: nil
                }
            default:
                continue
            }
        }
        close()
        return charges
    }
}
