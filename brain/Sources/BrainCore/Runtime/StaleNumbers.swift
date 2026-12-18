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
    /// A refusal ending within this long is a short wait (a new session, a sign-in under way, the
    /// gate's spacing): the surfaces keep their usual line meanwhile.
    static let shortWait: TimeInterval = 300
    /// What every surface shows instead of a blank once the numbers cannot be had.
    static let unavailableLine = "Charging numbers unavailable from ChargePoint"
    /// The waitlist states of a session that is ending (the Live Activity's `done`): not charging.
    static let finishingStates: Set<String> = ["PENDING_PLUG_OUT", "OVER_STAYED"]

    /// What a 200 detail reply says about the numbers.
    enum Reply: Equatable, Sendable {
        case numbers
        /// No `charging_status`, or one with none of kW, kWh and minutes.
        case empty
        /// Not a JSON object, or an `error`/`error_message` (a transient failure): never counted.
        case error
    }

    static func classify(_ body: String) -> Reply {
        // `try?`: a body that is not JSON is a transient failure here, not an empty reply.
        guard let root = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else {
            return .error
        }
        if Self.hasError(root) { return .error }
        if let status = root["charging_status"] as? [String: Any], Self.hasError(status) { return .error }
        guard let charging = cpChargingFrom(body) else { return .empty }
        return charging.powerKw == nil && charging.energyKwh == nil && charging.minutes == nil ? .empty : .numbers
    }

    private static func hasError(_ object: [String: Any]) -> Bool {
        object["error"] != nil || object["error_message"] != nil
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
    /// The surfaces say `StaleNumbersPolicy.unavailableLine`.
    var unavailable = false
    /// Told once per spell: why it cannot sign in now, and "not signing in again".
    var heldTold = false
    var unavailableTold = false

    /// After a fresh 200 detail reply for `sessionId` at `now`.
    mutating func after(_ reply: StaleNumbersPolicy.Reply, sessionId: Int64, at now: Date) -> Step {
        if self.sessionId != sessionId { self = StaleNumbersWatch(sessionId: sessionId) }
        switch reply {
        case .error:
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

    /// The count starts again (a failed reply, an error body, a new session signed in); what the
    /// surfaces say is kept until the numbers come back.
    mutating func restartCount() {
        emptyInARow = 0
        firstEmptyAt = nil
    }

    /// Not charging (no run, in line, held, finishing, or no session): nothing is counted or shown.
    mutating func reset() { self = StaleNumbersWatch() }

    /// Whether the surfaces should say the numbers are unavailable for this session.
    func unavailable(for sessionId: Int64) -> Bool { unavailable && self.sessionId == sessionId }

    private init(sessionId: Int64?) { self.sessionId = sessionId }
    init() {}
}
