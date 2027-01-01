import Foundation
import HearthCore

// QA-45: a stale ChargePoint session answers the charging detail with HTTP 200 and no numbers
// (production 0.3.25, 2026-12-17: 42 reads over ~1 h 54 min, until a 401 forced a sign-in). The
// pure half: when the replies mean "stale", and what each reply asks the runtime to do.

/// The rule's fixed values (coordinator rulings for QA-45 and F-67; F-50 forbids blind or repeated
/// mid-charge sign-ins).
enum StaleNumbersPolicy {
    /// This many empty detail replies in a row while charging mean the session is stale...
    static let emptyRepliesForStale = 3
    /// ...once the first and the latest of them are at least this far apart (≈ 7.5 min at the
    /// run's 150 s pace: the third empty reply, or the fourth when reads land closer).
    static let shortestStaleSpell: TimeInterval = 420
    /// At most one stale-triggered sign-in per account in this long, whatever the session ids do
    /// (F-67; kept in stale-sign-in.json).
    static let signInEvery: TimeInterval = 12 * 3600
    /// What every surface shows instead of a blank once the numbers cannot be had.
    static let unavailableLine = "Charging numbers unavailable from ChargePoint"
    /// The waitlist states of a session that is ending (the Live Activity's `done`): not charging.
    static let finishingStates: Set<String> = ["PENDING_PLUG_OUT", "OVER_STAYED"]

    /// What a 200 detail reply says about the numbers.
    enum Reply: Equatable, Sendable {
        case numbers
        /// Any 200 reply without kW, kWh or minutes: no `charging_status`, one with none of them, one
        /// with an `error`/`error_message`, or a body that is not a JSON object. QA-57: a stale
        /// session answered so for ~1 h 40 min in production; the brain logs each one as "no
        /// numbers in the reply", and each one counts.
        case empty
        /// DataDome's challenge (its body names DataDome or its captcha host): never counted. The
        /// read maps it to a block first (`CpRead.twoHundredMayBeDataDome`); this is the backstop.
        case dataDome
    }

    static func classify(_ body: String) -> Reply {
        if cpBodyIsDataDomeChallenge(Data(body.utf8)) { return .dataDome }
        guard let charging = cpChargingFrom(body) else { return .empty }
        return charging.powerKw == nil && charging.energyKwh == nil && charging.minutes == nil ? .empty : .numbers
    }

    /// What an empty reply looked like, for the journal and the log: fixed words, the place of each
    /// error key, the kind of its value and a short numeric code (QA-181). Never the body's text.
    static func emptyShape(_ body: String) -> String {
        // `try?`: a body that is not JSON is itself the answer here.
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else {
            return "not a JSON object"
        }
        let status = root["charging_status"] as? [String: Any]
        let errors = Self.errors(in: root, "the reply") + (status.map { Self.errors(in: $0, "charging_status") } ?? [])
        if !errors.isEmpty { return "an error in the reply: " + errors.joined(separator: "; ") }
        return status == nil ? "no charging_status" : "no numbers"
    }

    /// Whether the reply has an error key (missing, null or present) and whether energy and minutes came
    /// with it, for the log (QA-181). Never the error's words, a number or an id.
    static func errorAndNumbers(_ body: String) -> String {
        // `try?`: a body that is not JSON has neither.
        let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
        let status = root["charging_status"] as? [String: Any] ?? [:]
        let errors = [root, status].flatMap { place in ["error", "error_message"].compactMap { place[$0] } }
        let error = errors.isEmpty ? "missing" : errors.allSatisfy { $0 is NSNull } ? "null" : "present"
        func came(_ keys: String...) -> String {
            keys.contains { SessionPower.number(status[$0]) != nil } ? "yes" : "no"
        }
        return "error \(error) · energy \(came("energy_kwh")) · minutes \(came("session_time", "charging_time"))"
    }

    /// The code of each error in `charging_status` (QA-181, `EarlySignInPolicy`).
    static func statusErrorCodes(_ body: String) -> [Int] {
        // `try?`: a body that is not JSON has none.
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              let status = root["charging_status"] as? [String: Any] else { return [] }
        return ["error", "error_message"].compactMap { key in
            guard let value = status[key], !(value is NSNull) else { return nil }
            return Self.errorCode(value, in: status)
        }
    }

    /// Whether a reply has energy or minutes, whatever error stands beside them.
    static func hasEnergyOrMinutes(_ body: String) -> Bool {
        // `try?`: a body that is not JSON has neither.
        let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
        let status = root?["charging_status"] as? [String: Any] ?? [:]
        return ["energy_kwh", "session_time", "charging_time"].contains { SessionPower.number(status[$0]) != nil }
    }

    /// The session a reply names (`charging_status.session_id`, even beside an error); nil when it
    /// names none, which is never taken as another session's.
    static func namedSession(_ body: String) -> Int64? {
        // `try?`: a body that is not JSON names no session.
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any],
              let status = root["charging_status"] as? [String: Any],
              let id = (status["session_id"] as? NSNumber)?.int64Value, id > 0 else { return nil }
        return id
    }

    /// What a reason says without its clock time ("sign-ins held until 10:08 AM" -> "sign-ins
    /// held"): a hold whose end moves is the same reason, told once a spell.
    static func reasonKey(_ why: String) -> String {
        guard let cut = why.range(of: " until ") else { return why }
        return String(why[..<cut.lowerBound])
    }

    /// Whether a reply says something went wrong: an `error` or `error_message` with something in it (a
    /// key that is null, empty, 0 or false says nothing). QA-181: the words come with the first of these.
    static func saysError(_ body: String) -> Bool {
        // `try?`: a body that is not JSON says no error of ChargePoint's.
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return false }
        let places = [root, root["charging_status"] as? [String: Any]].compactMap { $0 }
        return places.contains { place in
            [place["error"], place["error_message"]].contains { value in
                switch value {
                case nil, is NSNull: false
                case let text as String: !text.isEmpty
                case let number as NSNumber: number.doubleValue != 0
                default: true
                }
            }
        }
    }

    /// "error in charging_status (object, code 401)", for each error key `object` has.
    private static func errors(in object: [String: Any], _ place: String) -> [String] {
        ["error", "error_message"].compactMap { key in
            guard let value = object[key], !(value is NSNull) else { return nil } // null is no error
            let code = Self.errorCode(value, in: object)
            return "\(key) in \(place) (\(Self.kind(of: value))\(code.map { ", code \($0)" } ?? ""))"
        }
    }

    /// The code an error names itself, else the one beside it in `object`.
    private static func errorCode(_ value: Any, in object: [String: Any]) -> Int? {
        Self.code(value) ?? Self.codeKeys.lazy.compactMap { object[$0].flatMap(Self.number) }.first
    }

    private static let codeKeys = ["error_code", "code", "status_code", "status"]

    private static func code(_ value: Any) -> Int? {
        guard let object = value as? [String: Any] else { return Self.number(value) }
        return Self.codeKeys.lazy.compactMap { object[$0].flatMap(Self.number) }.first
    }

    /// A whole number of at most five digits, or the text of one: a code, never an id or a time.
    private static func number(_ value: Any) -> Int? {
        let found: Int? = switch value {
        case let text as String: Int(text)
        case let number as NSNumber where !Self.isBool(number): Int(exactly: number.doubleValue)
        default: nil
        }
        // Never `abs`: it traps on Int.min.
        return found.flatMap { (-99_999...99_999).contains($0) ? $0 : nil }
    }

    private static func isBool(_ number: NSNumber) -> Bool {
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
    }

    private static func kind(of value: Any) -> String {
        switch value {
        case let text as String: text.isEmpty ? "empty text" : "text"
        case let number as NSNumber: Self.isBool(number) ? "true or false" : "number"
        case let object as [String: Any]: object.isEmpty ? "empty object" : "object"
        default: "list"
        }
    }

    /// Whether this reading is CHARGING in the rule's sense: a live session in a run, not ending.
    static func charging(_ identity: CpObservedIdentity, runActive: Bool) -> Bool {
        runActive && identity.sessionID != nil && !finishingStates.contains(identity.phase)
    }

    /// The session's line when its numbers cannot be had: the honest words, then the move-by time
    /// and the other port's use as the usual line has them (`cpChargingPortNote`'s wording).
    static func unavailableNote(moveBy: String?, otherPortInUse: Bool) -> CpPortNote {
        let nbsp = "\u{00A0}"
        var text = unavailableLine
        if let moveBy { text += " · move\(nbsp)by\(nbsp)\(moveBy.replacingOccurrences(of: " ", with: nbsp))" }
        if otherPortInUse { text += " · other\(nbsp)port\(nbsp)in\(nbsp)use" }
        return CpPortNote(text, slowed: false)
    }
}

/// The account's last stale-triggered sign-in (stale-sign-in.json, F-67): its wall-clock time and
/// the system's uptime then. A wall clock that steps forward does not end it early while the uptime
/// (same boot) says less than `signInEvery` has passed; one ahead of the clock counts from now.
struct StaleSignInMark: Codable, Sendable, Equatable {
    static let currentVersion = 1
    var version = currentVersion
    let at: Date
    /// `ProcessInfo.systemUptime` at the sign-in; nil when not known (a fail-safe mark at boot).
    let uptime: TimeInterval?

    /// Whether it still holds at `now`, with the system's `uptime` now.
    func holds(at now: Date, uptime: TimeInterval) -> Bool {
        if now < at + StaleNumbersPolicy.signInEvery { return true }
        guard let since = self.uptime, uptime >= since else { return false }
        return uptime - since < StaleNumbersPolicy.signInEvery
    }

    /// A mark later than `now` (made on a clock that ran ahead) counts from `now`, so it neither
    /// holds for ever nor ends early; an uptime from before this boot is dropped.
    func normalized(at now: Date, uptime: TimeInterval) -> StaleSignInMark {
        let since = self.uptime.flatMap { uptime >= $0 ? $0 : nil }
        return StaleSignInMark(at: min(at, now), uptime: since)
    }
}

/// The empty replies of one session, in memory (a restart counts again; the sign-in it spent is
/// kept in stale-sign-in.json).
struct StaleNumbersWatch: Sendable, Equatable {
    /// The next step after a fresh detail reply.
    enum Step: Equatable, Sendable {
        /// Nothing to tell or do.
        case none
        /// The first stale spell of this stretch: tell it, then decide.
        case stale
        /// Stale again or still (after a sign-in, or past the threshold): decide again.
        case stillStale
        /// The numbers are back after a stale spell.
        case back
    }

    private(set) var sessionId: Int64?
    private(set) var emptyInARow = 0
    private(set) var firstEmptyAt: Date?
    /// A stale spell was reached since the numbers were last seen.
    private(set) var spell = false
    /// The reasons told in this spell, by `StaleNumbersPolicy.reasonKey` (why it cannot sign in
    /// now, another session's reply): each is journaled once, however often it recurs or
    /// alternates. Cleared when the numbers come back or a new session is watched.
    var told: Set<String> = []
    /// "Not signing in again" was told in this spell.
    var unavailableTold = false
    /// The early sign-in for one exact reply (QA-181); starts again as `told` does.
    var early = EarlySignInStep.none

    /// After a fresh 200 detail reply for `sessionId` at `now`.
    mutating func after(_ reply: StaleNumbersPolicy.Reply, sessionId: Int64, at now: Date) -> Step {
        if self.sessionId != sessionId { self = StaleNumbersWatch(sessionId: sessionId) }
        switch reply {
        case .dataDome:
            restartCount()
            return .none
        case .numbers:
            let wasStale = spell
            self = StaleNumbersWatch(sessionId: sessionId)
            return wasStale ? .back : .none
        case .empty:
            if emptyInARow == 0 { firstEmptyAt = now }
            emptyInARow += 1
            guard emptyInARow >= StaleNumbersPolicy.emptyRepliesForStale, let first = firstEmptyAt,
                  now.timeIntervalSince(first) >= StaleNumbersPolicy.shortestStaleSpell else { return .none }
            if spell { return .stillStale }
            spell = true
            return .stale
        }
    }

    /// The count starts again (a failed reply, a new session signed in).
    mutating func restartCount() {
        emptyInARow = 0
        firstEmptyAt = nil
    }

    /// Not charging (no run, in line, held, finishing, or no session): nothing is counted.
    mutating func reset() { self = StaleNumbersWatch() }

    private init(sessionId: Int64?) { self.sessionId = sessionId }
    init() {}
}

/// Whether the surfaces say `StaleNumbersPolicy.unavailableLine` (QA-181): from the first reply that
/// says an error, or the second in a row with no numbers (one alone is how a healthy charge can start:
/// "Reading pending"), until the numbers come. A read that failed changes nothing. Apart from the
/// sign-in's watch: true with or without a run, whatever is decided about signing in.
struct ChargingNumbersWords: Sendable, Equatable {
    private var sessionId: Int64?
    private var blankBefore = false
    private var said = false

    mutating func after(_ reply: StaleNumbersPolicy.Reply, saysError: Bool, sessionId: Int64) {
        if self.sessionId != sessionId { self = ChargingNumbersWords(sessionId: sessionId) }
        switch reply {
        case .dataDome: return
        case .numbers: self = ChargingNumbersWords(sessionId: sessionId)
        case .empty:
            said = said || saysError || blankBefore
            blankBefore = true
        }
    }

    func unavailable(for sessionId: Int64) -> Bool { said && self.sessionId == sessionId }

    private init(sessionId: Int64) { self.sessionId = sessionId }
    init() {}
}
