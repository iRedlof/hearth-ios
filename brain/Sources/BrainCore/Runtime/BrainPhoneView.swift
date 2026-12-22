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
    /// What the card is drawn from: the observation's, or with an owner's checked plug counts.
    let provider: CpProviderReading

    init(observation: CpObservation, observedAt: Date, provider: CpProviderReading? = nil) {
        self.observation = observation
        self.observedAt = observedAt
        self.provider = provider ?? observation.provider
    }

    var kept: CpStoredReading { CpStoredReading(provider, observedAt: observedAt) }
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
    /// The site and time of the run's own last good plug read (an owner's check is not one).
    var runPlugRead: (location: CpLocation, at: Date)?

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

/// One side read's pace, whatever the map's: every attempt is timed, and the next one waits its
/// pace after it (`ReadPolicy.mapEvery`; a run's session numbers, `LiveReadPolicy.chargingDetailEvery`),
/// success or failure; after DataDome blocks, the wait grows
/// as the map's does (`ReadPolicy.mapBackoff`: 10, 20, 40, then 60 min). A good reply is kept
/// for its key (the session, the site) until the read is due again; a failed one keeps nothing
/// (`kept`). The last good reply and when it was read stay for the key across failed reads
/// (`lastGood`: the plug counts "as of" their read).
struct PacedRead<Key: Sendable & Equatable, Value: Sendable>: Sendable {
    private(set) var key: Key?
    private(set) var value: Value?
    private(set) var attemptedAt: Date?
    /// What the next attempt's wait is counted from: the attempt, or the start of the map read it
    /// followed (`AccountRuntime.paceTime`, QA-54).
    private(set) var pacedAt: Date?
    private(set) var wait: TimeInterval = 0
    private(set) var blocks = 0
    private(set) var good: Value? = nil
    private(set) var goodAt: Date? = nil

    /// The last good reply for `key` and when it was read, across failed reads since.
    func lastGood(_ key: Key) -> (value: Value, at: Date)? {
        guard self.key == key, let good, let goodAt else { return nil }
        return (good, goodAt)
    }

    /// Whether the last attempt was less than `seconds` before `now`.
    func attempted(within seconds: TimeInterval, of now: Date) -> Bool {
        guard let attemptedAt, now >= attemptedAt else { return false }
        return now.timeIntervalSince(attemptedAt) < seconds
    }

    /// Whether a read for `key` should be made at `now`. A new key is due at once, unless a block's
    /// back-off holds: that holds for every key (the host blocked the brain, not one key).
    func due(_ key: Key, at now: Date) -> Bool {
        guard let pacedAt else { return true }
        if blocks > 0, now < pacedAt || now.timeIntervalSince(pacedAt) < wait { return false }
        guard self.key == key, now >= pacedAt else { return true }
        return now.timeIntervalSince(pacedAt) >= wait
    }

    /// The pace pulled forward so the read for `key` is due at `now` (an owner's refresh); nil when
    /// it may not be: during a block's back-off, within `gap` of the last attempt, for another key,
    /// or when it is due already (nothing to pull).
    func pulledForward(_ key: Key, at now: Date, gap: TimeInterval) -> PacedRead? {
        guard let attemptedAt, let pacedAt, self.key == key, now >= attemptedAt, blocks == 0,
              !due(key, at: now) else { return nil }
        guard now.timeIntervalSince(attemptedAt) >= gap else { return nil }
        var next = self
        next.wait = now.timeIntervalSince(pacedAt)
        return next
    }

    /// The kept good reply for `key`, while its read is not due.
    func kept(_ key: Key) -> Value? { self.key == key ? value : nil }

    /// After an attempt for `key` at `now`; the next one waits `pace` from `pacedAt` (`now` when not
    /// given), or, after a block, its back-off from `now`.
    func after(_ reply: SideReply<Value>, for key: Key, at now: Date,
               pace: TimeInterval = ReadPolicy.mapEvery, pacedAt: Date? = nil) -> PacedRead {
        let sameKey = self.key == key
        // The block ladder survives a key change and a failure (a timeout); only a good reply resets it.
        var next = PacedRead(key: key, value: nil, attemptedAt: now, pacedAt: pacedAt ?? now, wait: pace, blocks: blocks,
                             good: sameKey ? good : nil, goodAt: sameKey ? goodAt : nil)
        switch reply {
        case .ok(let value):
            next.blocks = 0
            next.value = value
            next.good = value
            next.goodAt = now
        case .failed: break
        case .blocked:
            next.blocks = blocks + 1
            next.wait = ReadPolicy.mapBackoff(refusals: next.blocks)
            next.pacedAt = now
        }
        return next
    }
}

/// The saved site's plug counts from the public map, and when they were read: from an owner's
/// check (`checkPlugs`) or a run's reads.
public struct PlugCounts: Sendable, Equatable {
    /// Nil when the reply named none of the site's chargers.
    public let now: CpNow?
    public let floors: [CpFloor]
    public let checkedAt: Date

    /// As the iPhone counts them (`CpOwnedRuntime.fetch`).
    static func from(_ stations: [CpStation], at location: CpLocation, checkedAt: Date) -> PlugCounts {
        let mine = stations.contains { location.deviceIds.contains($0.deviceId) }
        return PlugCounts(now: mine ? cpLocationNow(location, stations) : nil,
                          floors: cpFloorsFrom(location, stations), checkedAt: checkedAt)
    }
}

/// The snapshot's `phone`: `{version, state, display, observedAt, updatedAt}`.
public struct BrainPhoneView: Sendable, Equatable {
    /// The shape's version; an app refuses a version it does not know. `updatedAt` (0.3.2) is an
    /// addition an older app ignores, so the version stays 1.
    public static let version = 1

    public let state: CpState
    public private(set) var display: CpSnapshot
    /// When the reading the view is drawn from was made.
    public let observedAt: Date
    /// The brain's time for the state the Live Activity content shows (`LiveRevision`); nil only in
    /// a view not yet stamped (`BrainPhone.view`).
    public var updatedAt: Date?
    /// The offer is for an excluded charger and Auto lets it lapse (0.3.7, `excludingOffer`).
    public private(set) var offerExcluded = false
    /// The offered charger's other port and sharing (0.3.9, `withPortSpeed`); nil without an offer.
    public private(set) var offerPort: OfferPort?
    /// The live session's power, move-by and slowdown (0.3.9, `withPortSpeed`); nil unless charging.
    public private(set) var chargingPower: ChargingPower?
    /// Every charger at the saved site is excluded (0.3.9, `withZeroIncluded`).
    public private(set) var zeroIncluded = false
    /// Charging, and ChargePoint gives no numbers even after the session's one refresh, or while
    /// it cannot be made (QA-45, 0.3.29): the card's and the Live Activity's line says so.
    public private(set) var chargingNumbersUnavailable = false
    /// The sign-in lapsed and no good reading has come since (F-98a/b): a charging Live Activity
    /// says so (`CpLiveContent.signInLapsed`), and the phone builds its own update with it.
    public private(set) var signInLapsed = false
    /// Auto's snooze of the hold shown failed (F-99a, `cpAutoSnoozeFailed`): the card puts "Snooze
    /// now" first (`cpSnoozeNowFirst`), as the phone's own card does, and the Live Activity says so.
    public private(set) var autoSnoozeFailed = false

    init(state: CpState, display: CpSnapshot, observedAt: Date, updatedAt: Date? = nil) {
        self.state = state; self.display = display; self.observedAt = observedAt; self.updatedAt = updatedAt
    }

    /// The Live Activity content of this view, without the keys' origin or a time (what `LiveRevision` orders).
    var liveContent: CpLiveContent? {
        cpLiveContent(state, checkedAt: observedAt, offerExcluded: offerExcluded, portNote: display.portNote,
                      sessionKw: sessionKw, signInLapsed: signInLapsed, autoSnoozeFailed: autoSnoozeFailed)
    }

    /// This view with Auto's failed snooze known (F-99a): the one key rule, the one input.
    func withAutoSnoozeFailed(_ failed: Bool) -> BrainPhoneView {
        guard failed else { return self }
        var copy = self
        copy.autoSnoozeFailed = true
        copy.display.keys = cpSnoozeNowFirst(copy.display.keys)
        return copy
    }

    /// This view with the sign-in's lapse known (F-98b). It applies ONLY while charging (F-98a):
    /// signed out in line, nothing is live and an owed end is paid as before.
    func withSignInLapsed(_ lapsed: Bool) -> BrainPhoneView {
        var copy = self
        copy.signInLapsed = lapsed && copy.liveContent?.phase == .charging
        return copy
    }

    /// The session's power the brain read itself (0.3.9, `chargingPower`): the Live Activity's
    /// `sessionKw` when ChargePoint's own reading has none (QA-73).
    var sessionKw: Double? { chargingPower?.kw }

    /// This view when its offer is at one of `excluded` and Auto is on (`autoOn`): Auto lets it
    /// lapse, so the card invites no Accept and says "Excluded charger · letting it lapse"; the
    /// Live Activity's content carries the same (`CpLiveContent.offerExcluded`). With Auto off the
    /// owner may still take it: drawn as any offer.
    func excludingOffer(_ excluded: [Int64], autoOn: Bool) -> BrainPhoneView {
        guard autoOn, case let .inLine(_, "ACCEPT_PENDING", _, offer?, _) = state.waitlist,
              Set(excluded).contains(offer.deviceId) else { return self }
        var copy = self
        copy.offerExcluded = true
        copy.display.keys.removeAll { $0.command == "accept" }
        copy.display.statusLine = cpExcludedOfferLine
        copy.display.offerExcluded = true
        return copy
    }

    /// This view with the offer's port and its speed line (0.3.9, `withPortSpeed`).
    func withOffer(_ port: OfferPort, note: CpPortNote?) -> BrainPhoneView {
        var copy = self
        copy.offerPort = port
        copy.display.portNote = note
        return copy
    }

    /// This view with the session's power and its line (0.3.9, `withPortSpeed`).
    func withPower(_ power: ChargingPower, note: CpPortNote?) -> BrainPhoneView {
        var copy = self
        copy.chargingPower = power
        copy.display.portNote = note
        return copy
    }

    /// This view with "Charging numbers unavailable from ChargePoint" known (QA-45).
    func withNumbersUnavailable(_ unavailable: Bool) -> BrainPhoneView {
        var copy = self
        copy.chargingNumbersUnavailable = unavailable
        return copy
    }

    /// Every charger at the saved site is excluded (0.3.9): where the card would offer Join, it
    /// says "Every charger is excluded" and its one key opens the Excluded chargers page instead.
    /// No Join, and no Join + Auto.
    func withZeroIncluded(_ zero: Bool) -> BrainPhoneView {
        guard zero, display.actionLabel == "Join" else { return self }
        var copy = self
        copy.zeroIncluded = true
        copy.display.zeroIncluded = true
        copy.display.actionLabel = cpExcludedChargersActionLabel
        copy.display.statusLine = cpZeroIncludedLine
        copy.display.keys.removeAll { $0.command == "join" }
        copy.display.setPrimaryAction(.excludedChargers) // QA-73: the one action, by kind
        if copy.display.autoControl == .join { copy.display.autoControl = .disabled }
        return copy
    }

    func stamped(_ time: Date) -> BrainPhoneView {
        var copy = self
        copy.updatedAt = time
        return copy
    }
}

/// The offered charger's other port and sharing, as the phone view carries them (0.3.9).
public struct OfferPort: Sendable, Equatable {
    /// `otherPortDetail.status` of the offer's notification detail; nil when not known.
    public let otherPort: CpOtherPort?
    /// True: shared (any source); false: known not shared; nil: not known.
    public let shared: Bool?
    /// The charger's own per-port power, kW; nil when not known.
    public let portKw: Double?
}

/// The live session's power as the phone view carries it (0.3.9).
public struct ChargingPower: Sendable, Equatable {
    /// The session's power now, kW; nil before a read.
    public let kw: Double?
    /// Session start + the site's longest charge; nil when the limit is not known.
    public let moveBy: Date?
    /// The session slowed down (`SlowdownRule`) at `slowedKw`.
    public let slowed: Bool
    public let slowedKw: Double?
    /// F-66 (0.3.41): the session is not drawing power (`PowerRules.notDrawingSince`).
    public var notDrawing = false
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

    /// Whether a run at this reading reads the plugs at its own pace: in line, in a phase whose
    /// card shows the floors. Not in line (a lapsed hold, say) it reads none (the owner's
    /// no-idle-polling rule); an owner's check reads them, on demand.
    static func runReadsPlugs(_ initial: CpObservation) -> Bool {
        guard case .inLine = initial.provider.waitlist else { return false }
        return showsFloors(initial)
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

    /// The entry the owner is shown, as an acting command names it (`CommandTarget`, exactly the
    /// five keys of 0.2.3 that the iPhone's `HaBrainTarget` reads): built from the same identity
    /// the preflight compares (`CommandTarget.matches`), with the charger, port and offer start
    /// always named (null when ChargePoint names none). Nil when nothing is actionable: not in
    /// line, or no live entry naming a charger. More station ids than a command may carry are not
    /// named (null). A session is never part of it (`stopTarget`).
    static func target(_ reading: PhoneReading) -> CommandTarget? {
        let identity = reading.observation.identity
        guard identity.queued, cpHasActionableQueue(reading.observation) else { return nil }
        let ids = Array(Set(identity.stationIDs)).sorted()
        return CommandTarget(phase: identity.phase, stationIds: ids.count <= CommandTarget.maxStations ? ids : nil,
                             deviceId: TargetPart(identity.deviceID), port: TargetPart(identity.port),
                             startMs: TargetPart(identity.startMs))
    }

    /// The session `stop` may name (`stopTarget`): one ChargePoint lets this account stop.
    static func stopTarget(_ reading: PhoneReading) -> StopTarget? {
        guard let session = reading.observation.identity.sessionID,
              reading.observation.provider.charging?.canStop == true else { return nil }
        return StopTarget(sessionId: session)
    }

    /// ChargePoint's waitlist state the view draws once a snooze has ended (`snoozeEnded`).
    static let backInLineState = "WAITING"

    /// A snooze whose back-in-line time has passed is drawn back in line (2026-12-11, final live
    /// test of 0.3.3): ChargePoint went on reporting `PASS` for 1.5 min after the end, and the
    /// card, the widget and the Live Activity read "Snoozed · — · Time elapsed" until the next
    /// offer. The place is kept, so it is in line again; the next reading says what follows.
    /// Only what is drawn: Auto reads ChargePoint's own state (`auto.lastIdentity`).
    static func snoozeEnded(_ reading: PhoneReading, at now: Date) -> PhoneReading {
        let provider = reading.provider
        guard case let .inLine(place, "PASS", stations, offer?, auto) = provider.waitlist, offer.untilMs > 0,
              now.timeIntervalSince1970 * 1000 >= Double(offer.untilMs) else { return reading }
        let back = CpProviderReading(waitlist: .inLine(place: place, state: backInLineState, stations: stations,
                                                       offer: nil, auto: auto),
                                     charging: provider.charging, availability: provider.availability,
                                     floors: provider.floors, snoozesLeft: provider.snoozesLeft)
        return PhoneReading(observation: reading.observation, observedAt: reading.observedAt, provider: back)
    }

    /// The reading with the checked plug counts in it, when its card shows them (the app's idle
    /// reading carries them) and it has none of its own, or the counts were read after it (an
    /// owner's check during a run, between the run's map reads).
    static func withPlugs(_ reading: PhoneReading, _ plugs: PlugCounts?) -> PhoneReading {
        let provider = reading.provider
        guard let plugs, showsFloors(reading.observation) else { return reading }
        let ownCounts = provider.availability != nil || !provider.floors.isEmpty
        guard !ownCounts || plugs.checkedAt > reading.observedAt else { return reading }
        let merged = CpProviderReading(waitlist: provider.waitlist, charging: provider.charging,
                                       availability: plugs.now, floors: plugs.floors,
                                       snoozesLeft: provider.snoozesLeft)
        return PhoneReading(observation: reading.observation, observedAt: reading.observedAt, provider: merged)
    }

    /// The phone view at `now`, drawn as `displaySnapshot` draws the app's card. The brain's
    /// session is its password sign-in: live, or signed out. `email` names the account (only its
    /// local part is shown).
    /// `plugs`: the site's counts from an owner's check (`checkPlugs`), shown as the app shows its
    /// own idle reading's when this reading has none and the card can show them. The card's
    /// "Checked" time is then the counts' own, as the app stamps the public counts it shows
    /// (`displaySnapshot`), so counts read hours before the last map read are not passed off as new.
    /// `passSpent`: the run's pass is spent (`CpRun.snoozeUsed`), so snoozed shows 0 snoozes left,
    /// as the app's own store does (`cpViewState`).
    /// `timeZone`: the zone its times are worded in ("By 9:15 AM"), the account's own as the alerts'
    /// (QA-90), never the machine's.
    static func view(_ evidence: PhoneEvidence, signedIn: Bool, email: String?, location: CpLocation?,
                     autoOn: Bool, passSpent: Bool = false, now: Date, plugs: PlugCounts? = nil,
                     timeZone: TimeZone) -> BrainPhoneView {
        HearthTimeFormatter.$zone.withValue(timeZone) {
            worded(evidence, signedIn: signedIn, email: email, location: location, autoOn: autoOn,
                   passSpent: passSpent, now: now, plugs: plugs)
        }
    }

    private static func worded(_ evidence: PhoneEvidence, signedIn: Bool, email: String?, location: CpLocation?,
                               autoOn: Bool, passSpent: Bool, now: Date, plugs: PlugCounts?) -> BrainPhoneView {
        let base = snoozeEnded(evidence.reading, at: now)
        let reading = withPlugs(base, plugs)
        // The card draws something from the checked counts (the merged reading differs).
        let drawsCounts = reading.provider != base.provider
        let state = cpViewState(reading: reading.provider, signedIn: signedIn, hasCredential: signedIn,
                                expired: false, joinExpired: false, location: location, autoOn: autoOn,
                                passSpent: passSpent)
        let checked = drawsCounts ? (plugs?.checkedAt ?? reading.observedAt) : reading.observedAt
        var display = cpSnapshot(state, email: email, checkedAt: HearthTimeFormatter.shortTime(checked), now: now)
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
