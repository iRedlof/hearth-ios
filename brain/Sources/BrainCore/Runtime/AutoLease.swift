import Crypto
import Foundation

// QA-32, ruling F-83: one Auto actor per ChargePoint account, and the brain wins. The brain says
// whether it owns Auto now, until when that holds with no further read, and a pseudonymous key for
// the ChargePoint account, so Android (reading the HA account Status sensor) can defer to it. This
// only publishes; the brain's own Auto is unchanged.
enum AutoLeasePolicy {
    /// How long one active-run read vouches for the brain: 3 × the 60 s snoozed floor (reads near
    /// a deadline are 10 s apart, in line 30 s).
    static let lease: TimeInterval = 180
    /// The salt of `accountKey` (versioned: Android computes the same).
    static let keyPrefix = "hearth-cp-account:v1:"
    static let keyHexDigits = 16

    /// The first 16 hex of SHA-256(`keyPrefix` + the ChargePoint userId): pseudonymous, never the
    /// userId or the email. nil with no userId (no session yet).
    static func accountKey(userId: Int64?) -> String? {
        guard let userId else { return nil }
        let digest = SHA256.hash(data: Data((keyPrefix + String(userId)).utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(keyHexDigits))
    }
}

extension AccountRuntime {
    /// Whether the brain will act on this account's offers and holds now: Auto armed, acts
    /// allowed (watch-only off), a live session, not paused and not dormant.
    var autoOwner: Bool {
        (runRecord?.run.armed ?? false) && actsAllowed && session.isLive && !context.pause.isOn
            && !isDormant(at: clock.now())
    }

    /// After each map read: an active run's good read renews the lease to `now + lease` while the
    /// brain owns Auto; otherwise there is none.
    func renewAutoLease(after outcome: CpReadOutcome, readAt now: Date) {
        guard autoOwner else { autoLeaseUntil = nil; return }
        if case .ok = outcome, runRecord != nil { autoLeaseUntil = now + AutoLeasePolicy.lease }
    }

    /// The lease as published: null at once whenever the brain does not own Auto (disarmed,
    /// watch-only, paused, signed out, dormant), and a lease from before never comes back.
    func publishedAutoLease() -> Date? {
        guard autoOwner else { autoLeaseUntil = nil; return nil }
        return autoLeaseUntil
    }
}
