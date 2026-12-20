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
    /// F-90a: the lease a joinAuto's confirmed join publishes before its confirm re-read (see
    /// `startProvisionalAutoLease`).
    static let provisional: TimeInterval = 30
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
    /// Why Auto would take no step now on `identity` (nil: it would act). It drives `autoMayStep`
    /// and is part of what is published (F-83a): an armed run confirmed by a reading, acts allowed
    /// (watch-only off), a live session, not paused, not dormant, and the queue at the saved
    /// location (or charging, which needs no location). These are exactly 0.3.34's step
    /// conditions: a DataDome hold is NOT among them (N1), since Auto's acts still go in a hold
    /// (the gate lets an act through), and what Auto sends must not change.
    func autoWouldActSkip(_ identity: CpObservedIdentity?, at now: Date) async -> String? {
        guard let record = runRecord, record.run.armed else { return "Auto is off" }
        // A restored run not yet borne out by a reading takes no step.
        guard auto.verifiedRun == record.startedAt else { return "the run is not confirmed by a reading yet" }
        if !actsAllowed { return "watch-only is on" }
        if !session.isLive { return "not signed in" }
        if context.pause.isOn { return "the account is paused" }
        if isDormant(at: now) { return "the account is dormant" }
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

    /// Whether a lease may stand now (F-83a, F-90): the brain would act, no DataDome hold stops it,
    /// AND its latest reading is in line or charging. The last is the lease's alone (Auto's steps
    /// stay 0.3.34's, N1): a join whose re-read shows NOT_QUEUED (empty stations count as the saved
    /// location) never publishes an owner, not even until the "didn't take" correction ends its run.
    /// F-90a: a joinAuto's provisional lease stands without that reading (the join's confirmed
    /// reply stands in for it until the confirm re-read; `startProvisionalAutoLease`).
    ///
    /// F-90b: a provisional lease is decided on the join's own preflight reading
    /// (`provisionalIdentity`), not the brain's latest: the sandbox reads nothing without a run, so
    /// at a joinAuto it may have no reading of its own (0.3.38 live: no owner until the re-read).
    func autoLeaseMayStand(at now: Date) async -> Bool {
        if autoLeaseProvisional {
            // The join's preflight was taken before the join, so it no longer describes the queue.
            // That is safe: it is NOT_QUEUED with no session (`cpPermits(.join)`), whose empty
            // stations pass the location rule, and the join targets only the saved site's chargers
            // (`joinLocation`), so the place a confirmed join made is at the saved site. The
            // confirm re-read replaces it.
            guard await autoWouldActSkip(provisionalIdentity, at: now) == nil else { return false }
            return !(await autoLeaseHeld(at: now))
        }
        let onTheLine = auto.lastIdentity.map { $0.queued || Self.charging($0) } ?? false
        guard onTheLine, await autoWouldAct(at: now) else { return false }
        return !(await autoLeaseHeld(at: now))
    }

    /// F-90a: a joinAuto's join was confirmed by ChargePoint's own reply (an F-87 2xx: neither a
    /// challenge nor delivery unknown) and its run is armed. The owner is published at once, on a
    /// provisional lease of `AutoLeasePolicy.provisional` (30 s), and announced, instead of after
    /// the confirm re-read and its place-in-line read (8 s later on the sandbox's pacing, past
    /// Android's first look). That re-read then renews the lease as any map read does, or clears it
    /// at once and announces, when it shows NOT_QUEUED or anything else `autoLeaseMayStand` refuses.
    ///
    /// Why it is safe: the owner only makes Android stand down. A provisional owner on a join that
    /// didn't take makes Android yield on an account that has no place in line, so no offer to act
    /// on, for 30 s at most; and every other rule still holds (Auto would act, no DataDome hold).
    /// The dangerous direction, an owner while the brain would not act on an offer, cannot arise:
    /// Auto's steps (`autoWouldActSkip`) are unchanged and need a reading at the saved site.
    ///
    /// F-90b: `preflight` is the join's own preflight reading (NOT_QUEUED with no session, by
    /// `cpPermits(.join)`), the one the act already keeps. It decides the provisional owner until
    /// the confirm re-read replaces it, and is never stored as the brain's latest reading, so Auto's
    /// steps and what they read are unchanged. No preflight reading: nothing provisional.
    func startProvisionalAutoLease(at now: Date, preflight: CpObservedIdentity?) async {
        guard let preflight else { return }
        autoLeaseProvisional = true
        provisionalIdentity = preflight
        if await autoLeaseMayStand(at: now) {
            let until = now + AutoLeasePolicy.provisional
            autoLeaseUntil = until
            watchProvisionalExpiry(until)
        } else {
            autoLeaseProvisional = false
            provisionalIdentity = nil
            autoLeaseUntil = nil
        }
        await announceAutoLeaseIfChanged()
    }

    /// When the provisional lease runs out with nothing replacing it (a confirm re-read still in
    /// flight past its 30 s, say), its clear is announced then, not left to HA's poll.
    private func watchProvisionalExpiry(_ until: Date) {
        provisionalExpiry?.cancel()
        let clock = self.clock
        provisionalExpiry = Task { [weak self] in
            // Cancelled: a read or the act's end replaced the lease first; nothing to do.
            guard (try? await clock.sleep(until: until)) != nil, !Task.isCancelled else { return }
            await self?.expireProvisionalAutoLease(until)
        }
    }

    /// The provisional lease that ran to `until` is still the one standing: it ends.
    func expireProvisionalAutoLease(_ until: Date) async {
        guard autoLeaseProvisional, autoLeaseUntil == until else { return }
        await endProvisionalAutoLease()
    }

    /// Ends a provisional lease (F-90a), if one stands: cleared, and the clear announced.
    func endProvisionalAutoLease() async {
        provisionalExpiry?.cancel()
        provisionalExpiry = nil
        guard autoLeaseProvisional else { return }
        autoLeaseProvisional = false
        provisionalIdentity = nil
        autoLeaseUntil = nil
        await announceAutoLeaseIfChanged()
    }

    /// A DataDome hold now: the brain-wide gate's IP hold, or the sign-in's own. It only stops the
    /// PUBLISHED owner (F-83a I1): reads are held, so the brain cannot vouch for itself.
    func autoLeaseHeld(at now: Date) async -> Bool {
        if signInState?.machine.heldUntil(at: now) != nil { return true }
        guard let gate = context.admission as? any CallGate, let hold = await gate.ipHold else { return false }
        return hold.until > now
    }

    /// A map read (the loop's, or a command's re-read) produced `identity`, and its next read is
    /// planned: a usable reading (an owned observation with a known phase) makes the lease
    /// candidate the next planned read + 60 s (F-83a I3, M3). A read that produced none leaves the
    /// candidate as it was, so it runs out on the old plan. Taken from the read's own result, never
    /// by comparing two clock readings (N2).
    func noteLeaseRead(_ identity: CpObservedIdentity?, at now: Date) {
        guard identity?.queueKnown == true, let next = schedule?.nextMap else { return }
        autoLeaseCandidate = max(next, now) + AutoLeasePolicy.grace
    }

    /// Applies the candidate while a lease may stand (`autoLeaseMayStand`); otherwise there is no
    /// lease. Called after each map read (a command's re-read included, QA-72), after Auto's step
    /// (`advanceRun`), where a restored run is first borne out (N3), and after a joinAuto arms its
    /// run (`leaseAfterArming`). Then any change of the owner is announced.
    func renewAutoLease(at now: Date) async {
        if autoLeaseProvisional { // a read replaces a provisional lease (F-90a)
            autoLeaseProvisional = false
            provisionalIdentity = nil
            provisionalExpiry?.cancel()
            provisionalExpiry = nil
        }
        if await autoLeaseMayStand(at: now) {
            autoLeaseUntil = autoLeaseCandidate
        } else {
            autoLeaseUntil = nil
        }
        await announceAutoLeaseIfChanged()
    }

    /// QA-72 (F-90): Home Assistant hears each change of the published owner, set or cleared, at
    /// once (`leaseEvents`), so it polls this instance then. A renewal is no change. Called where
    /// the lease is applied (`renewAutoLease`) and at the end of each command and loop step; any
    /// clear it misses (a hold from another account, say) HA's 3 s poll sees, since it polls fast
    /// while the owner is published. The send never holds the act up (`AutoLeaseEvents`).
    func announceAutoLeaseIfChanged() async {
        let owner = await publishedAutoLease(at: clock.now()).owner
        guard owner != announcedAutoOwner else { return }
        announcedAutoOwner = owner
        guard let leaseEvents else {
            await log.info("Auto owner \(owner ? "published" : "cleared")")
            return
        }
        await log.info("Auto owner \(owner ? "published" : "cleared"); telling Home Assistant")
        leaseEvents.leaseChanged(account: id, owner: owner)
    }

    /// The account was reset (forgotten, new credentials): no lease until a new reading.
    func forgetAutoLease() {
        autoLeaseUntil = nil
        autoLeaseCandidate = nil
        autoLeaseProvisional = false
        provisionalIdentity = nil
        provisionalExpiry?.cancel()
        provisionalExpiry = nil
    }

    /// The owner and the lease as published (F-83a I1, I2): the owner only while a lease may stand
    /// (`autoLeaseMayStand`) AND the lease is set and in the future, so the two fields
    /// never disagree. Otherwise the lease is cut at once (a lease from before never comes back).
    func publishedAutoLease(at now: Date) async -> (owner: Bool, until: Date?) {
        guard await autoLeaseMayStand(at: now) else {
            autoLeaseUntil = nil
            return (false, nil)
        }
        guard let until = autoLeaseUntil, until > now else { return (false, autoLeaseUntil) }
        return (true, until)
    }
}
