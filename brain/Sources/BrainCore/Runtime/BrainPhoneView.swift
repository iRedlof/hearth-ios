import Foundation
import HearthCore

// The phone view (ruling R22): the brain builds the SAME HearthCore view models the iPhone draws —
// `CpState` and its `CpSnapshot` — with the iPhone's own mapping, and serves them as the
// snapshot's `phone`. One mapping, so the brain and the phone can never disagree.
//
// The replies are mapped by `cpOwnedObservation`, exactly as the iPhone's owned read maps its own
// (`CpOwnedRuntime.fetch`); the state is `cpViewState` (what `CpStoreSnapshot.viewState` calls),
// drawn by `cpSnapshot` with `cpApplyReadingOverlays` (what `displaySnapshot` calls: an aged place,
// an elapsed offer, keys cleared while nothing is actionable) and `displaySnapshot`'s Auto rule.
//
// Any change to the wire of `CpProviderReading`, `CpState` or `CpSnapshot` bumps
// `BrainPhoneView.version`, and the fixtures in brain/Tests/BrainCoreTests/Fixtures/phone/ are
// written again (HearthCore's `BrainPhoneFixtureTests` decodes them).

/// The last map read's replies, mapped. Kept in memory only.
struct PhoneReading: Sendable, Equatable {
    /// The reading, and which entry it is (what the acting preflight compares a target with).
    let observation: CpObservation
    let observedAt: Date

    var kept: CpStoredReading { CpStoredReading(observation.provider, observedAt: observedAt) }
}

/// What the brain keeps for the phone view: the last mapped reading, and whether a later map
/// read failed to give a new one (the view then says it is stale).
struct PhoneEvidence: Sendable, Equatable {
    let reading: PhoneReading
    let stale: Bool

    func markedStale() -> PhoneEvidence { PhoneEvidence(reading: reading, stale: true) }
}

/// The phone view's memory in the runtime: the evidence, the side reads held back, and the side
/// replies kept between reads. During a run the map is read every few seconds; the side reads
/// are not: the snoozes left once per offer (shared with Auto, `AutoState.snoozes`), the
/// session's numbers and the plug counts at their own pace (`PacedRead`), and the place in line
/// as often as Auto reads it.
struct PhoneTrack: Sendable {
    /// A side-read host that answered 401, and the session it refused (by when that session
    /// began): its side read is skipped until another sign-in is adopted.
    struct Refusal: Sendable, Equatable {
        let sessionStart: Date?
        /// Whether a skip was logged for this refusal (once per session).
        var skipLogged = false
    }

    var evidence: PhoneEvidence?
    var refused: [CpHost: Refusal] = [:]
    /// The last place-in-line reply, used while Auto skips that read.
    var inline: String?
    /// The session's numbers, keyed by the session id.
    var charging = PacedRead<Int64, String>()
    /// The saved site's stations, keyed by the site.
    var stations = PacedRead<CpLocation, [CpStation]>()

    func markedStale() -> PhoneTrack {
        var copy = self
        copy.evidence = evidence?.markedStale()
        return copy
    }
}

/// How one side read went.
enum SideReply<Value: Sendable>: Sendable {
    case ok(Value)
    /// DataDome's bot check.
    case blocked
    /// Any other failure (refused, unreachable, or held back after a 401).
    case failed
}

/// One side read's pace, whatever the map's: every attempt is timed, and the next one waits the
/// full `ReadPolicy.mapEvery` after it, success or failure; after DataDome blocks, the wait grows
/// as the map's does (`ReadPolicy.mapBackoff`: 10, 20, 40, then 60 min). A good reply is kept
/// for its key (the session, the site) until the read is due again; a failed one keeps nothing.
struct PacedRead<Key: Sendable & Equatable, Value: Sendable>: Sendable {
    private(set) var key: Key?
    private(set) var value: Value?
    private(set) var attemptedAt: Date?
    private(set) var wait: TimeInterval = 0
    private(set) var blocks = 0

    /// Whether a read for `key` should be made at `now` (a new key is always due).
    func due(_ key: Key, at now: Date) -> Bool {
        guard self.key == key, let attemptedAt, now >= attemptedAt else { return true }
        return now.timeIntervalSince(attemptedAt) >= wait
    }

    /// The kept good reply for `key`, while its read is not due.
    func kept(_ key: Key) -> Value? { self.key == key ? value : nil }

    /// After an attempt for `key` at `now`.
    func after(_ reply: SideReply<Value>, for key: Key, at now: Date) -> PacedRead {
        var next = PacedRead(key: key, value: nil, attemptedAt: now, wait: ReadPolicy.mapEvery, blocks: 0)
        switch reply {
        case .ok(let value): next.value = value
        case .failed: break
        case .blocked:
            next.blocks = blocks + 1
            next.wait = ReadPolicy.mapBackoff(refusals: next.blocks)
        }
        return next
    }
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
    /// The phases whose card shows no floors (an assigned charger; `cpSnapshot`'s list), where
    /// the plug counts are not read.
    static let floorlessPhases: Set<String> = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN",
                                               "CHARGING_FAULT", "DIB_PLUG_OUT", "PENDING_PLUG_OUT",
                                               "OVER_STAYED", "BLOCKED", "CHARGING"]

    /// Whether the card drawn from this reading can show the site's floors and plug counts.
    static func showsFloors(_ initial: CpObservation) -> Bool {
        guard initial.provider.charging == nil else { return false }
        if case let .inLine(_, state, _, _, _) = initial.provider.waitlist { return !floorlessPhases.contains(state) }
        return true
    }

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

    /// A snoozes-left reply carrying only the count, for an offer whose count is already known
    /// (its token changes on every read; the count does not).
    static func allowanceJSON(_ left: Int) -> String { #"{"response":{"remainingSnoozeCount":\#(left)}}"# }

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
        return PhoneReading(observation: observation, observedAt: now)
    }

    /// The entry the owner is shown, as an acting command names it (`CommandTarget`): built from
    /// the same identity the preflight compares (`CommandTarget.matches`), with the charger, port
    /// and offer start always named (null when ChargePoint names none). Nil when nothing is
    /// actionable: not in line, or no live entry naming a charger. More station ids than a
    /// command may carry are not named (null).
    static func target(_ reading: PhoneReading) -> CommandTarget? {
        let identity = reading.observation.identity
        guard identity.queued, cpHasActionableQueue(reading.observation) else { return nil }
        let ids = Array(Set(identity.stationIDs)).sorted()
        return CommandTarget(phase: identity.phase, stationIds: ids.count <= CommandTarget.maxStations ? ids : nil,
                             deviceId: TargetPart(identity.deviceID), port: TargetPart(identity.port),
                             startMs: TargetPart(identity.startMs))
    }

    /// The phone view at `now`, drawn as `displaySnapshot` draws the app's card. The brain's
    /// session is its password sign-in: live, or signed out. `email` names the account (only its
    /// local part is shown).
    static func view(_ evidence: PhoneEvidence, signedIn: Bool, email: String?, location: CpLocation?,
                     autoOn: Bool, now: Date) -> BrainPhoneView {
        let reading = evidence.reading
        let state = cpViewState(reading: reading.observation.provider, signedIn: signedIn, hasCredential: signedIn,
                                expired: false, joinExpired: false, location: location, autoOn: autoOn)
        var display = cpSnapshot(state, email: email, checkedAt: HearthTimeFormatter.shortTime(reading.observedAt),
                                 now: now)
        if signedIn {
            display = cpApplyReadingOverlays(display, reading: reading.kept, failure: nil,
                providerActionable: cpReadingActionable(reading.observation, hasLocation: location != nil),
                operationPending: false, autoArmed: autoOn, signedIn: signedIn, now: now)
            display.stale = display.stale || evidence.stale
        }
        // `displaySnapshot`: a chosen Auto stays visible and pausable whatever the reading says.
        if autoOn {
            display.autoOn = true
            display.autoControl = .stop
        }
        return BrainPhoneView(state: state, display: display, observedAt: reading.observedAt)
    }
}
