import Foundation
import HearthCore

// The phone view (ruling R22): the brain builds the SAME HearthCore view models the iPhone draws —
// `CpState` and its `CpSnapshot` — with the iPhone's own mapping, and serves them as the
// snapshot's `phone`. One mapping, so the brain and the phone can never disagree.
//
// The replies are mapped by `cpOwnedObservation`, exactly as the iPhone's owned read maps its own
// (`CpOwnedRuntime.fetch`); the state is assembled as `CpStoreSnapshot.viewState` assembles it and
// drawn by `cpSnapshot`, with `displaySnapshot`'s Auto rule (a chosen Auto stays visible).

/// The last map read's replies, mapped. Kept in memory only.
struct PhoneReading: Sendable, Equatable {
    let provider: CpProviderReading
    /// Which entry the reading is (what the acting preflight compares a target with).
    let identity: CpObservedIdentity
    /// `cpHasActionableQueue`: a live entry naming a charger.
    let actionable: Bool
    let observedAt: Date
}

/// What the brain keeps for the phone view: the last mapped reading, and whether a later map
/// read failed to give a new one (the view then says it is stale).
struct PhoneEvidence: Sendable, Equatable {
    let reading: PhoneReading
    let stale: Bool

    func markedStale() -> PhoneEvidence { PhoneEvidence(reading: reading, stale: true) }
}

/// The snapshot's `phone`: `{version, state, display, observedAt}`.
public struct BrainPhoneView: Sendable, Equatable {
    /// The shape's version; an app refuses a version it does not know.
    public static let version = 1

    public let state: CpState
    public let display: CpSnapshot
    /// When the reading the view is drawn from was made.
    public let observedAt: Date
}

/// The pure half of the phone view: the reads to make, and the mapping.
enum BrainPhone {
    /// The phases whose snoozes left are read (the iPhone's allowance read).
    static let allowancePhases: Set<String> = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"]

    /// The extra replies a map read gathers for the view, beside `user_status`.
    struct Replies: Sendable {
        var inline: String?
        /// The offer token the snoozes left were read for, and the reply.
        var allowance: (token: String, json: String)?
        /// The live session the charging detail was read for, and the reply.
        var charging: (sessionId: Int64, json: String)?
        /// The public station map at the saved location; nil when it was not read.
        var stations: [CpStation]?
    }

    /// The token to read snoozes left for, as the iPhone decides: an offered or held charger.
    static func allowanceToken(_ initial: CpObservation) -> String? {
        guard let token = initial.identity.token, allowancePhases.contains(initial.identity.phase) else { return nil }
        return token
    }

    /// The replies mapped as the iPhone maps them (`CpOwnedRuntime.fetch`). Throws when the
    /// replies do not map (a malformed body, or an offer that changed between the reads).
    static func reading(statusJson: String, replies: Replies, location: CpLocation?, at now: Date) throws
        -> PhoneReading {
        var available: CpNow?
        var floors: [CpFloor] = []
        if let location, let stations = replies.stations {
            if stations.contains(where: { location.deviceIds.contains($0.deviceId) }) {
                available = cpLocationNow(location, stations)
            }
            floors = cpFloorsFrom(location, stations)
        }
        let details = CpDetailEvidence(
            allowanceToken: replies.allowance?.token, allowanceJson: replies.allowance?.json,
            chargingSessionID: replies.charging?.sessionId, chargingJson: replies.charging?.json)
        let observation = try cpOwnedObservation(statusJson: statusJson, inlineJson: replies.inline,
                                                 details: details, availability: available, floors: floors)
        return PhoneReading(provider: observation.provider, identity: observation.identity,
                            actionable: cpHasActionableQueue(observation), observedAt: now)
    }

    /// The entry the owner is shown, as an acting command names it (`CommandTarget`): built from
    /// the same identity the preflight compares (`CommandTarget.matches`). Nil when nothing is
    /// actionable: not in line, no live entry naming a charger, or no part a target can name
    /// (more station ids than a command may carry, and no offered charger).
    static func target(_ reading: PhoneReading) -> CommandTarget? {
        let identity = reading.identity
        guard reading.actionable, identity.queued else { return nil }
        let ids = Array(Set(identity.stationIDs)).sorted()
        let stationIds = ids.count <= CommandTarget.maxStations ? ids : nil
        guard stationIds != nil || identity.deviceID != nil else { return nil }
        return CommandTarget(phase: identity.phase, stationIds: stationIds, deviceId: identity.deviceID)
    }

    /// The state as `CpStoreSnapshot.viewState` builds it from a kept reading. The brain's
    /// session is its password sign-in: live, or signed out.
    static func state(_ reading: PhoneReading, signedIn: Bool, location: CpLocation?, autoOn: Bool) -> CpState {
        let provider = reading.provider
        return CpState(signedOut: !signedIn, account: cpAccount(hasSession: signedIn, expired: false),
                       location: location, now: provider.availability, waitlist: provider.waitlist,
                       charging: provider.charging, autoOn: autoOn, floors: provider.floors,
                       snoozesLeft: provider.snoozesLeft)
    }

    /// The phone view at `now`. `email` names the account (only its local part is shown).
    static func view(_ evidence: PhoneEvidence, signedIn: Bool, email: String?, location: CpLocation?,
                     autoOn: Bool, now: Date) -> BrainPhoneView {
        let reading = evidence.reading
        let state = state(reading, signedIn: signedIn, location: location, autoOn: autoOn)
        var display = cpSnapshot(state, email: email, checkedAt: HearthTimeFormatter.shortTime(reading.observedAt),
                                 now: now)
        // `displaySnapshot`: a chosen Auto stays visible and pausable whatever the reading says.
        if autoOn {
            display.autoOn = true
            display.autoControl = .stop
        }
        display.stale = evidence.stale
        return BrainPhoneView(state: state, display: display, observedAt: reading.observedAt)
    }
}

extension BrainRuntime {
    /// The entry an acting command may name now; nil until a map read has been mapped, and
    /// while nothing is actionable.
    func currentTarget() -> CommandTarget? {
        phone.flatMap { BrainPhone.target($0.reading) }
    }

    /// The phone view now; nil until a map read has been mapped.
    func phoneView(at now: Date) -> BrainPhoneView? {
        phone.map {
            BrainPhone.view($0, signedIn: session.isLive, email: saved?.email, location: settings.location,
                            autoOn: runRecord?.run.armed ?? false, now: now)
        }
    }

    /// The reads the phone view needs beside `user_status` and the place in line, made after a
    /// map read answered: the snoozes left while a charger is offered or held, the session's
    /// numbers while charging, and the plug counts at the saved location while a run is active.
    /// Then the replies are mapped; a map that fails keeps the last view, marked stale.
    func observePhone(statusJson: String, inline: String?) async {
        guard let initial = try? cpOwnedObservation(statusJson: statusJson) else {
            // `try?`: the reason is not needed (its text could quote the body); it is logged plainly.
            await log.warning("phone view: ChargePoint's reply did not map; the last view is kept")
            phone = phone?.markedStale()
            return
        }
        var replies = BrainPhone.Replies(inline: inline)
        if let token = BrainPhone.allowanceToken(initial), CpActionCall.isPathSafe(token),
           case .ok(_, let body) = await read(.snoozeDetail(offerToken: token)) {
            replies.allowance = (token, body)
        }
        if let id = initial.identity.sessionID, case .ok(_, let body) = await read(.chargingDetail(sessionId: id)) {
            replies.charging = (id, body)
        }
        let location = settings.location
        if runRecord != nil, let location {
            replies.stations = await readPublicStations(location.bounds)
        }
        do {
            let reading = try BrainPhone.reading(statusJson: statusJson, replies: replies, location: location,
                                                 at: clock.now())
            phone = PhoneEvidence(reading: reading, stale: false)
        } catch {
            await log.warning("phone view: ChargePoint's replies did not map (\(type(of: error))); the last view is kept")
            phone = phone?.markedStale()
        }
    }
}
