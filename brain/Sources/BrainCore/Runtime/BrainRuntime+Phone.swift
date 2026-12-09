import Foundation
import HearthCore

// The phone view's reads (ruling R22), made after a map read answered.
extension BrainRuntime {
    /// The entry an acting command may name now; nil until a map read has been mapped, and
    /// while nothing is actionable.
    func currentTarget() -> CommandTarget? {
        phone.evidence.flatMap { BrainPhone.target($0.reading) }
    }

    /// Drops the phone view and its held-back side reads: they belong to an account whose
    /// credentials are no longer the saved ones.
    func forgetPhoneView() {
        phone = PhoneTrack()
    }

    /// The phone view now; nil until a map read has been mapped.
    func phoneView(at now: Date) -> BrainPhoneView? {
        phone.evidence.map {
            BrainPhone.view($0, signedIn: session.isLive, email: saved?.email, location: settings.location,
                            autoOn: runRecord?.run.armed ?? false, now: now)
        }
    }

    /// The reads the phone view needs beside `user_status` and the place in line: the snoozes left
    /// while a charger is offered or held, the session's numbers while charging, and the plug
    /// counts at the saved location while a run is active and the card can show them. Then the
    /// replies are mapped; a map that fails keeps the last view, marked stale.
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
        if let id = initial.identity.sessionID { replies.charging = await chargingReply(id, at: now) }
        let location = settings.location
        if runRecord != nil, let location, BrainPhone.showsFloors(initial) {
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
        guard CpActionCall.isPathSafe(token) else {
            await log.warning("phone view: snoozes left not read; the offer token is not usable in a request")
            return nil
        }
        let body = await sideRead(.snoozeDetail(offerToken: token))
        if body != nil || phone.refused[.portal] == nil {
            auto.snoozes = AutoState.ForTarget(target: offer, value: cpSnoozesFrom(body))
        }
        return body.map { (token, $0) }
    }

    /// The live session's numbers: read at most every `ReadPolicy.mapEvery`.
    private func chargingReply(_ sessionId: Int64, at now: Date) async -> (sessionId: Int64, json: String)? {
        if let kept = phone.charging, kept.sessionId == sessionId, now >= kept.readAt,
           now.timeIntervalSince(kept.readAt) < ReadPolicy.mapEvery {
            return (sessionId, kept.json)
        }
        guard let body = await sideRead(.chargingDetail(sessionId: sessionId)) else { return nil }
        phone.charging = PhoneTrack.Charging(sessionId: sessionId, json: body, readAt: now)
        return (sessionId, body)
    }

    /// One side read (portal or driver host). A 401 never lapses the session and never signs in:
    /// it is recorded once, and that host's side read is skipped until another sign-in is adopted
    /// (the next map read finds out whether the session itself has ended).
    private func sideRead(_ read: CpRead) async -> String? {
        let what = "\(read.host.rawValue) host · \(read.name)"
        let sessionStart = signInState?.machine.sessionStartedAt
        if let refusal = phone.refused[read.host], refusal.sessionStart == sessionStart {
            await log.info("phone view: \(what) skipped; the host refused this session")
            return nil
        }
        let outcome = await self.read(read)
        switch outcome {
        case .ok(_, let body):
            phone.refused[read.host] = nil
            return body
        case .unauthorized:
            phone.refused[read.host] = PhoneTrack.Refusal(sessionStart: sessionStart)
            let note = "\(what): refused the session (401); skipped until the next sign-in"
            await log.warning(note)
            await record(.error(note), at: clock.now())
            return nil
        case .blocked, .refused, .unreachable, .cancelled:
            return nil
        }
    }

    /// The saved site's plug counts from the public map: read at most every `ReadPolicy.mapEvery`.
    /// After a DataDome block the next read is skipped.
    private func plugCounts(at location: CpLocation, now: Date) async -> [CpStation]? {
        if let kept = phone.stations, kept.location == location, now >= kept.readAt,
           now.timeIntervalSince(kept.readAt) < ReadPolicy.mapEvery {
            return kept.stations
        }
        if phone.stationsBlocked {
            phone.stationsBlocked = false
            await log.info("phone view: plug counts skipped this read; the last one was blocked by DataDome")
            return nil
        }
        switch await publicStations(location.bounds) {
        case .stations(let stations):
            phone.stations = PhoneTrack.Stations(location: location, stations: stations, readAt: now)
            return stations
        case .blocked:
            phone.stationsBlocked = true
            return nil
        case .failed: return nil
        }
    }
}
