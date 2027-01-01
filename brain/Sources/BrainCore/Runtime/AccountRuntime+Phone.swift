import Foundation
import HearthCore

// The phone view's reads (ruling R22), made after a map read answered.
extension AccountRuntime {
    /// The entry an acting command may name now; nil until a map read has been mapped, and
    /// while nothing is actionable.
    func currentTarget() -> CommandTarget? {
        phone.evidence.flatMap { BrainPhone.target($0.reading) }
    }

    /// The session `stop` may name now; nil unless a stoppable session was read.
    func currentStopTarget() -> StopTarget? {
        phone.evidence.flatMap { BrainPhone.stopTarget($0.reading) }
    }

    /// The phone view now; nil until a map read has been mapped.
    /// Stamped with the brain's time for the state its Live Activity content shows
    /// (`liveRevision`): the snapshot and the pushes of one state carry the same `updatedAt`.
    func phoneView(at now: Date) -> BrainPhoneView? {
        let plugs = plugCounts().flatMap { PlugCheckPolicy.shown($0, at: now) ? $0 : nil }
        guard let view = phone.evidence.map({
            BrainPhone.view($0, signedIn: session.isLive, email: saved?.email, location: settings.location,
                            autoOn: runRecord?.run.armed ?? false, passSpent: runRecord?.run.snoozeUsed ?? false,
                            now: now, plugs: plugs)
        }) else { return nil }
        let drawn = withPortSpeed(view.excludingOffer(effectiveExcluded(), autoOn: runRecord?.run.armed ?? false), at: now)
            .withZeroIncluded(sharedSiteView().zeroIncluded)
            .withSignInLapsed(!session.isLive || signInLapsedSinceRead) // charging only (`withSignInLapsed`)
            .withAutoSnoozeFailed(runRecord.map { cpAutoSnoozeFailed(run: $0.run, waitlist: view.state.waitlist) } ?? false)
        return drawn.stamped(liveRevision.stamp(drawn.liveContent, at: now))
    }

    /// A new brain time for "nothing shown" (the run's end, a phone that left): an `end` pushed
    /// with it is later than every update before it, so ActivityKit never drops it as old.
    func endStamp(at now: Date) -> Date {
        liveRevision.stamp(nil, at: now)
    }

    /// The saved site's last good plug counts (an owner's check or a run's read), with when they
    /// were read; nil before any, or for another site.
    func plugCounts() -> PlugCounts? {
        guard let location = settings.location, let last = phone.stations.lastGood(location) else { return nil }
        return PlugCounts.from(last.value, at: location, checkedAt: last.at)
    }

    /// The reads the phone view needs beside `user_status` and the place in line: the snoozes left
    /// while a charger is offered or held, the session's numbers while charging, and the plug
    /// counts at the saved location while a run is in line and the card can show them
    /// (`BrainPhone.runReadsPlugs`; not in line, as while idle, only `checkPlugs` reads them, on
    /// demand). Then the replies are mapped; a map that fails keeps the last view, marked stale.
    func observePhone(statusJson: String, inline: String?, placeSkipped: Bool = false) async {
        guard let initial = try? cpOwnedObservation(statusJson: statusJson) else {
            // `try?`: the reason is not needed (its text could quote the body); it is logged plainly.
            await log.warning("phone view: ChargePoint's reply did not map; the last view is kept")
            phone = phone.markedStale()
            return
        }
        let now = clock.now()
        if !placeSkipped { phone.inline = inline }
        var replies = BrainPhone.Replies(inline: placeSkipped ? phone.inline : inline)
        replies.allowance = await allowanceReply(initial)
        await endPowerIfNoSession(initial.identity)
        resetChargingNumbersWatch(initial.identity)
        noteChargeSeen(initial.identity, at: now)
        if let id = initial.identity.sessionID, let charging = await chargingReply(id, at: now) {
            replies.charging = (charging.sessionId, charging.json)
            // QA-181: signed in early for them, so they are read again at once, on the new session.
            if await takeCharging(charging, identity: initial.identity, at: now),
               let again = await chargingReply(id, at: clock.now()), again.fresh {
                replies.charging = (again.sessionId, again.json)
                _ = await takeCharging(again, identity: initial.identity, at: clock.now())
            }
        }
        let location = settings.location
        if runRecord != nil, let location, BrainPhone.runReadsPlugs(initial) {
            replies.stations = await plugCounts(at: location, now: now)
        }
        do {
            let reading = try BrainPhone.reading(statusJson: statusJson, replies: replies, location: location,
                                                 at: now)
            phone.evidence = PhoneEvidence(reading: reading, stale: false)
        } catch {
            await log.warning("phone view: ChargePoint's replies did not map (\(type(of: error))); the last view is kept")
            phone = phone.markedStale()
        }
    }

    /// What a charging reply tells the power track and the numbers' watch. True: read again at once
    /// (`watchChargingNumbers`).
    private func takeCharging(_ charging: (sessionId: Int64, json: String, fresh: Bool), identity: CpObservedIdentity,
                              at now: Date) async -> Bool {
        await trackPower(charging.sessionId, body: charging.json, identity: identity,
                         readAt: phone.charging.attemptedAt ?? now)
        // QA-45: only a reply read now counts (never the one kept between reads).
        guard charging.fresh else { return false }
        noteChargeReply(charging.json, sessionId: charging.sessionId)
        wordChargingNumbers(charging.json, sessionId: charging.sessionId, identity: identity)
        return await watchChargingNumbers(charging.json, sessionId: charging.sessionId, identity: identity)
    }

    /// The snoozes left while a charger is offered or held: read once per offer, in the cache Auto
    /// keeps (`AutoState.snoozes`), so neither reads it twice. A read that failed is not repeated
    /// for the offer (as Auto does); one the host refused (401) is left for Auto, whose own read
    /// signs in again.
    private func allowanceReply(_ initial: CpObservation) async -> (token: String, json: String)? {
        guard let token = BrainPhone.allowanceToken(initial) else { return nil }
        let offer = initial.identity.sameTargetKey
        if let kept = auto.snoozes, kept.target == offer {
            return kept.value.map { (token, BrainPhone.allowanceJSON($0)) }
        }
        guard let segment = cpTokenPathSegment(token) else {
            await log.warning("phone view: snoozes left not read; the offer token is not usable in a request")
            return nil
        }
        let reply = await sideRead(.snoozeDetail(encodedToken: segment))
        if case .ok(let body) = reply {
            noteOfferDetail(body, for: initial.identity)
            let left = cpSnoozesFrom(body)
            if left == nil { await logUncountedDetail(body, by: "phone view") }
            auto.snoozes = AutoState.ForTarget(target: offer, value: left)
            return (token, body)
        }
        if phone.refused[.portal] == nil {
            auto.snoozes = AutoState.ForTarget(target: offer, value: nil)
        }
        return nil
    }

    /// The live session's numbers, at their own pace (`PacedRead`): every 2.5 min during a run
    /// (`LiveReadPolicy.chargingDetailEvery`), every 5 min without one; an owner's refresh may pull
    /// the pace forward (`pullRunReadForward`). A first reading of the session reads them at once (a new
    /// key is due). A 401 is skipped until the next sign-in, as before. `fresh`: read now, not kept.
    private func chargingReply(_ sessionId: Int64, at now: Date) async -> (sessionId: Int64, json: String, fresh: Bool)? {
        let paced = paceTime(at: now)
        guard phone.charging.due(sessionId, at: paced) else {
            return phone.charging.kept(sessionId).map { (sessionId, $0, false) }
        }
        let reply = await sideRead(.chargingDetail(sessionId: sessionId))
        let pace = runRecord == nil ? ReadPolicy.mapEvery : LiveReadPolicy.chargingDetailEvery
        phone.charging = phone.charging.after(reply, for: sessionId, at: now, pace: pace, pacedAt: paced)
        guard case .ok(let body) = reply else {
            // QA-45: a reply that failed says nothing about the numbers; the empty count starts again.
            // A DataDome check (a 403, or its page sent with 200) is never counted, and is said.
            if case .blocked = reply { noteChargingDetailBlocked() } else {
                restartChargingNumbersCount(becauseOf: "the detail read failed", sessionId: sessionId)
            }
            return nil
        }
        await log.info("Charging detail: \(Self.chargingNumbers(body))")
        return (sessionId, body, true)
    }

    /// The session's numbers for the log (kW, kWh, minutes; no names), so a slow charging card can be
    /// told apart from numbers ChargePoint did not move.
    static func chargingNumbers(_ body: String) -> String {
        guard StaleNumbersPolicy.classify(body) == .numbers, let charging = cpChargingFrom(body) else {
            return "no numbers in the reply (\(StaleNumbersPolicy.emptyShape(body)) · \(StaleNumbersPolicy.errorAndNumbers(body)))"
        }
        func number(_ value: Double?, _ unit: String) -> String {
            value.map { String(format: "%.2f \(unit)", $0) } ?? "— \(unit)"
        }
        let minutes = charging.minutes.map { "\($0) min" } ?? "— min"
        return "\(number(charging.powerKw, "kW")) · \(number(charging.energyKwh, "kWh")) · \(minutes)"
    }

    /// One side read (portal or driver host). A 401 never lapses the session and never signs in:
    /// it is recorded once, and that host's side read is skipped until another sign-in is adopted
    /// (the next map read finds out whether the session itself has ended).
    private func sideRead(_ read: CpRead) async -> SideReply<String> {
        let what = "\(read.host.rawValue) host · \(read.name)"
        let sessionStart = signInState?.machine.sessionStartedAt
        if var refusal = phone.refused[read.host], refusal.sessionStart == sessionStart {
            if !refusal.skipLogged {
                refusal.skipLogged = true
                phone.refused[read.host] = refusal
                await log.info("phone view: \(what) skipped until the next sign-in; the host refused this session")
            }
            return .failed
        }
        let outcome = await self.read(read)
        switch outcome {
        case .ok(_, let body):
            phone.refused[read.host] = nil
            return .ok(body)
        case .unauthorized:
            phone.refused[read.host] = PhoneTrack.Refusal(sessionStart: sessionStart)
            let note = "\(what): refused the session (401); skipped until the next sign-in"
            await log.warning(note)
            await record(.error(note), at: clock.now())
            return .failed
        case .blocked:
            return .blocked
        case .refused, .unreachable, .cancelled:
            return .failed
        }
    }

    /// The saved site's plug counts from the public map, at their own pace (`PacedRead`), under
    /// the public map's guard (`PublicMapGuard`: no call during a block's back-off, for any site).
    private func plugCounts(at location: CpLocation, now: Date) async -> [CpStation]? {
        guard phone.stations.due(location, at: now) else { return phone.stations.kept(location) }
        let reply: SideReply<[CpStation]>
        switch await publicStations(location.bounds) {
        case .stations(let stations): reply = .ok(stations)
        case .heldBack: return phone.stations.kept(location)
        case .blocked, .failed: reply = .failed
        }
        phone.stations = phone.stations.after(reply, for: location, at: now)
        guard case .ok(let stations) = reply else { return nil }
        phone.runPlugRead = (location, now)
        return stations
    }
}
