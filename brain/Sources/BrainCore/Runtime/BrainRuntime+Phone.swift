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
    func observePhone(statusJson: String, inline: String?) async {
        guard let initial = try? cpOwnedObservation(statusJson: statusJson) else {
            // `try?`: the reason is not needed (its text could quote the body); it is logged plainly.
            await log.warning("phone view: ChargePoint's reply did not map; the last view is kept")
            phone = phone.markedStale()
            return
        }
        var replies = BrainPhone.Replies(inline: inline)
        if let token = BrainPhone.allowanceToken(initial) {
            if !CpActionCall.isPathSafe(token) {
                await log.warning("phone view: snoozes left not read; the offer token is not usable in a request")
            } else if let body = await sideRead(.snoozeDetail(offerToken: token)) {
                replies.allowance = (token, body)
            }
        }
        if let id = initial.identity.sessionID, let body = await sideRead(.chargingDetail(sessionId: id)) {
            replies.charging = (id, body)
        }
        let location = settings.location
        if runRecord != nil, let location, BrainPhone.showsFloors(initial) {
            replies.stations = await plugCounts(at: location)
        }
        do {
            let reading = try BrainPhone.reading(statusJson: statusJson, replies: replies, location: location,
                                                 at: clock.now())
            phone.evidence = PhoneEvidence(reading: reading, stale: false)
        } catch {
            await log.warning("phone view: ChargePoint's replies did not map (\(type(of: error))); the last view is kept")
            phone = phone.markedStale()
        }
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

    /// The saved site's plug counts from the public map. After a DataDome block the next read
    /// is skipped.
    private func plugCounts(at location: CpLocation) async -> [CpStation]? {
        if phone.stationsBlocked {
            phone.stationsBlocked = false
            await log.info("phone view: plug counts skipped this read; the last one was blocked by DataDome")
            return nil
        }
        switch await publicStations(location.bounds) {
        case .stations(let stations): return stations
        case .blocked:
            phone.stationsBlocked = true
            return nil
        case .failed: return nil
        }
    }
}
