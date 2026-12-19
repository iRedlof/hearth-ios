import Crypto
import Foundation
import HearthCore

// QA-32, rulings F-83 and F-83a: one Auto actor per ChargePoint account, and the brain wins. The
// brain says whether it owns Auto now, until when that holds with no further read, and a pseudonym
// for the ChargePoint account, so Android (reading the HA account Status sensor) can defer to it.
//
// ONE predicate, `autoWouldActSkip`, decides both Auto's steps (`autoMayStep`) and what is
// published, so the two can never drift: never a published owner while the brain would not act.
enum AutoLeasePolicy {
    /// How far past the brain's next planned read the lease runs (F-83a): a brain that stops
    /// reading is noticed within this long of the read it missed.
    static let grace: TimeInterval = 60
    /// The salt of `accountKey` (versioned: Android computes the same).
    static let keyPrefix = "hearth-cp-account:v1:"
    static let keyHexDigits = 16

    /// The first 16 hex of SHA-256(`keyPrefix` + the ChargePoint userId, in decimal). It is a
    /// pseudonym, NOT a privacy boundary: a numeric userId can be brute-forced from it. It only
    /// lets Android match the account; only the owner's HA users can read it. Never the userId or
    /// the email, never logged. nil with no userId (no session yet).
    static func accountKey(userId: Int64?) -> String? {
        guard let userId else { return nil }
        let digest = SHA256.hash(data: Data((keyPrefix + String(userId)).utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(keyHexDigits))
    }

    /// The lease on the wire: UTC with a "Z" (`yyyy-MM-ddTHH:mm:ssZ`), whatever the brain's zone.
    static func wireTime(_ date: Date) -> String { date.formatted(.iso8601) }

    static func fromWire(_ text: String) -> Date? { try? Date(text, strategy: .iso8601) }
}

extension AccountRuntime {
    /// Why Auto would take no step now on `identity` (nil: it would act). The single source of
    /// truth for Auto's steps and for the published owner (F-83a): an armed run confirmed by a
    /// reading, acts allowed (watch-only off), a live session, not paused, not dormant, no
    /// DataDome hold (the brain-wide gate's or the sign-in's), and the queue at the saved location
    /// (or charging, which needs no location).
    func autoWouldActSkip(_ identity: CpObservedIdentity?, at now: Date) async -> String? {
        guard let record = runRecord, record.run.armed else { return "Auto is off" }
        // A restored run not yet borne out by a reading takes no step.
        guard auto.verifiedRun == record.startedAt else { return "the run is not confirmed by a reading yet" }
        if !actsAllowed { return "watch-only is on" }
        if !session.isLive { return "not signed in" }
        if context.pause.isOn { return "the account is paused" }
        if isDormant(at: now) { return "the account is dormant" }
        if await dataDomeHeld(at: now) { return "a DataDome hold" }
        guard let identity else { return "no reading yet" }
        if !Self.charging(identity), !(settings.location.map { Self.withinLocation(identity, $0) } ?? false) {
            // Charging needs no location: the engine's only step then is `.done` (no call).
            return "the queue is not at the saved location"
        }
        return nil
    }

    /// Whether the brain would act on this account's offers and holds now, on its latest reading.
    func autoWouldAct(at now: Date) async -> Bool {
        await autoWouldActSkip(auto.lastIdentity, at: now) == nil
    }

    /// A DataDome hold now: the brain-wide gate's IP hold, or the sign-in's own.
    private func dataDomeHeld(at now: Date) async -> Bool {
        if signInState?.machine.heldUntil(at: now) != nil { return true }
        guard let gate = context.admission as? any CallGate, let hold = await gate.ipHold else { return false }
        return hold.until > now
    }

    /// After each map read, once its next read is planned: a usable read (a good reply mapped to
    /// an owned observation with a known phase) renews the lease to the next planned read + 60 s
    /// while the brain would act; when it would not, there is none.
    func renewAutoLease(after outcome: CpReadOutcome, readAt now: Date) async {
        guard await autoWouldAct(at: now) else { autoLeaseUntil = nil; return }
        guard case .ok = outcome, auto.lastIdentityAt == now, auto.lastIdentity?.queueKnown == true,
              let next = schedule?.nextMap else { return }
        autoLeaseUntil = max(next, now) + AutoLeasePolicy.grace
    }

    /// The owner and the lease as published (F-83a I2): the owner only while the brain would act
    /// AND the lease is set and in the future, so the two fields can never disagree. When the brain
    /// would not act the lease is cut at once (a lease from before never comes back).
    func publishedAutoLease(at now: Date) async -> (owner: Bool, until: Date?) {
        guard await autoWouldAct(at: now) else { autoLeaseUntil = nil; return (false, nil) }
        guard let until = autoLeaseUntil, until > now else { return (false, autoLeaseUntil) }
        return (true, until)
    }
}
