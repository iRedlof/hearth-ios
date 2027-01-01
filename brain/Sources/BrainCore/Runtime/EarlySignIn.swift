import Foundation
import HearthCore

// QA-181: the stale numbers' sign-in, made early for one exact reply. On an old session ChargePoint
// answers the charging detail with an error (code 100) and neither energy nor minutes, and goes on so
// until a new sign-in; the usual rule (`StaleNumbersPolicy`) waits about 8 minutes for it. Here the
// numbers are read once more after 30 s, and the same reply again makes that sign-in, then a read at
// once. It is the usual rule's own sign-in: one per account in 12 h, under the same cap and holds.
//
// Anything else leaves the usual rule as it is: the extra read is not counted by it and does not move
// its reads, and an early sign-in that may not go is not asked for again here.

enum EarlySignInPolicy {
    /// The session must be older than this. Sessions of about 9 h and more had no numbers; new ones had
    /// them for up to 3 h 50 min.
    static let oldAfter: TimeInterval = 4 * 3600
    /// The code beside the error in `charging_status`.
    static let errorCode = 100
    /// The extra read comes this long after the first such reply: with the run's next status reading.
    static let readAgainAfter: TimeInterval = 30
    /// No numbers right after the sign-in: one more read this long after it.
    static let secondReadAfter: TimeInterval = 60

    /// Why it does not start, in the journal: fixed words.
    static let ageNotKnown = "the session's age is not known"
    static let notOld = "the session is under 4 h old"
    static let spent = "one was made in the last 12 h"
    static let otherReply = "the second reply was another one"

    /// The exact reply: an error of code 100 in `charging_status`, neither energy nor minutes.
    static func matches(_ body: String) -> Bool {
        StaleNumbersPolicy.statusErrorCodes(body).contains(errorCode) && !StaleNumbersPolicy.hasEnergyOrMinutes(body)
    }
}

/// How far the early sign-in is in the charging session watched (`StaleNumbersWatch.early`).
enum EarlySignInStep: Sendable, Equatable {
    /// No such reply yet.
    case none
    /// One such reply, read at `since` (its pace's start). `extraRead`: the extra read is still to come.
    case waiting(since: Date, extraRead: Bool)
    /// Signed in. `secondRead`: one more quick read may follow.
    case signedIn(secondRead: Bool)
    /// Decided for this charge: the usual rule alone goes on.
    case over
}

extension AccountRuntime {
    /// After a reply without numbers that the usual rule asked nothing for. True: signed in, and the
    /// numbers are to be read again at once.
    func earlySignInStep(_ body: String, sessionId: Int64) async -> Bool {
        switch staleNumbers.early {
        case .none:
            guard EarlySignInPolicy.matches(body) else { return false }
            if let why = earlySignInRuledOut(at: clock.now()) {
                endEarlySignIn(why)
                return false
            }
            guard let since = phone.charging.pacedAt else { return false }
            staleNumbers.early = .waiting(since: since, extraRead: true)
            phone.charging = phone.charging.pulled(sessionId, to: since + EarlySignInPolicy.readAgainAfter)
            return false
        case .waiting:
            guard EarlySignInPolicy.matches(body) else {
                endEarlySignIn(EarlySignInPolicy.otherReply)
                return false
            }
            // Never inside an owner's command, as the usual rule: the loop's next read decides.
            guard GateAct.current == nil else { return false }
            return await signInEarly(sessionId)
        case .signedIn(let secondRead):
            guard secondRead, let since = phone.charging.pacedAt else { return false }
            staleNumbers.early = .signedIn(secondRead: false)
            phone.charging = phone.charging.pulled(sessionId, to: since + EarlySignInPolicy.secondReadAfter)
            return false
        case .over:
            return false
        }
    }

    /// Whether the read just made was the extra one; the next read is then back at the time it had
    /// without it, so the usual rule's reads are where they were.
    func takeEarlyExtraRead(_ sessionId: Int64) -> Bool {
        guard case .waiting(let since, extraRead: true) = staleNumbers.early, staleNumbers.sessionId == sessionId else {
            return false
        }
        staleNumbers.early = .waiting(since: since, extraRead: false)
        phone.charging = phone.charging.pulled(sessionId, to: since + LiveReadPolicy.chargingDetailEvery)
        return true
    }

    /// DataDome answered instead of ChargePoint: no early sign-in in this charge.
    func endEarlySignInWhenBlocked() {
        if case .waiting = staleNumbers.early { endEarlySignIn("DataDome") }
    }

    private func signInEarly(_ sessionId: Int64) async -> Bool {
        if let why = earlySignInRuledOut(at: clock.now()) {
            endEarlySignIn(why)
            return false
        }
        // Before anything waits: asked once in a charge, whatever comes of it.
        staleNumbers.early = .over
        let age = sessionAge(at: clock.now())
        if let why = await decideStaleSession() {
            tellEarlySignIn(no: why, age: age)
            return false
        }
        staleNumbers.early = .signedIn(secondRead: true)
        tellEarlySignIn(no: nil, age: age)
        phone.charging = phone.charging.pulled(sessionId, to: .distantPast)
        return true
    }

    private func earlySignInRuledOut(at now: Date) -> String? {
        guard let age = sessionAge(at: now) else { return EarlySignInPolicy.ageNotKnown }
        if age <= EarlySignInPolicy.oldAfter { return EarlySignInPolicy.notOld }
        return staleSignInSpent(at: now) ? EarlySignInPolicy.spent : nil
    }

    private func endEarlySignIn(_ why: String) {
        staleNumbers.early = .over
        tellEarlySignIn(no: why, age: sessionAge(at: clock.now()))
    }

    /// "Error 100 seen · session 213 h old · early sign-in: yes", or "no (why)". Fixed words, whole hours.
    private func tellEarlySignIn(no why: String?, age: TimeInterval?) {
        let hours = age.map { "session \(Int($0 / 3600)) h old" } ?? "session age not known"
        logChargeSession(ChargeSessionWords.earlySignIn, why: why ?? ChargeSessionWords.signedInEarly, age: age,
                         note: "Error \(EarlySignInPolicy.errorCode) seen · \(hours) · early sign-in: "
                             + (why.map { "no (\($0))" } ?? "yes"))
    }
}
