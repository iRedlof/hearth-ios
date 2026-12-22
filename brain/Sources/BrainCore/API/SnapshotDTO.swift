import Foundation
import HearthCore

// The API's wire shapes. `SnapshotJSON` has every key of ha-dashboard's `BrainSnapshot`
// (src/pages/brain/brainTypes.ts), none renamed, plus `health`, `watchOnly`, `clockSynced`
// (carry-forward item 5), `alert`, `nextSignInAt`, `signInHeldUntil`, `storeProblem` (ruling
// R17) and, from phase 2, `location` (with its `plugs`), `acceptMode`, `run`, `target`, `phone` (ruling R22; its `display` keeps HearthCore's own encoding), `capabilities` and `settings`. Every other optional is written as an explicit `null`, never left out; every date is ISO-8601
// with the HA time zone's numeric offset (`2026-12-08T09:00:00-08:00`, `+00:00` in UTC, never
// `Z`), set on the encoder by `BrainJSON.encoder(timeZone:)`; request ids are lowercase.

/// The JSON encoder every API reply uses.
enum BrainJSON {
    static func encoder(timeZone: TimeZone) -> JSONEncoder {
        let calendar = calendar(in: timeZone)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(format(date, calendar: calendar))
        }
        return encoder
    }

    /// `yyyy-MM-ddTHH:mm:ss±HH:MM` in `zone`, whole seconds (truncated). Built by hand because
    /// `ISO8601FormatStyle` writes `Z` for a zero offset.
    static func format(_ date: Date, calendar: Calendar) -> String {
        let zone = calendar.timeZone
        let whole = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: whole)
        let offset = zone.secondsFromGMT(for: whole)
        let sign = offset < 0 ? "-" : "+"
        let minutes = abs(offset) / 60
        return "\(pad(c.year ?? 0, 4))-\(pad(c.month ?? 0))-\(pad(c.day ?? 0))T\(pad(c.hour ?? 0)):"
            + "\(pad(c.minute ?? 0)):\(pad(c.second ?? 0))\(sign)\(pad(minutes / 60)):\(pad(minutes % 60))"
    }

    static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func pad(_ value: Int, _ width: Int = 2) -> String {
        let text = String(value)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }
}

/// `BrainSnapshot`, from the runtime's `BrainSnapshotDTO`.
struct SnapshotJSON: Encodable {
    let dto: BrainSnapshotDTO

    private enum CodingKeys: String, CodingKey {
        case now, spot, sessionStart, watchOnlySince, runDevice, totals, signIn, calls, requests
        case health, watchOnly, clockSynced, alert, nextSignInAt, signInHeldUntil, storeProblem
        case location, acceptMode, run, phone, target
        case capabilities, settings
        case lastReadAt, account, clients, stopTarget
        case push
        case excludedChargers, stations
        case readingAfter, corrected, refreshed
    }

    /// `{queued, excludedQueued}`: how many chargers ChargePoint's waitlist names, and how many of
    /// them are excluded (0.3.6).
    private struct Stations: Encodable {
        let queued: Int
        let excludedQueued: Int
    }

    private struct Totals: Encodable {
        let today: RequestTotals
        let week: RequestTotals
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(dto.now, forKey: .now)
        try c.encodeExplicitly(dto.spot.map(QueueSpotJSON.init), forKey: .spot)
        try c.encodeExplicitly(dto.sessionStart, forKey: .sessionStart)
        try c.encode(dto.watchOnlySince, forKey: .watchOnlySince)
        try c.encodeExplicitly(dto.runDevice, forKey: .runDevice)
        try c.encode(Totals(today: dto.totals.today, week: dto.totals.week), forKey: .totals)
        try c.encode(dto.signIn, forKey: .signIn)
        try c.encode(dto.calls, forKey: .calls)
        try c.encode(dto.requests.map(RequestJSON.init), forKey: .requests)
        try c.encodeExplicitly(dto.health?.rawValue, forKey: .health)
        try c.encode(dto.settings.watchOnly, forKey: .watchOnly)
        try c.encode(dto.clockSynced, forKey: .clockSynced)
        // Owner-facing text, e.g. "Sign-in rejected — update the password" (ruling R17).
        try c.encodeExplicitly(dto.alert, forKey: .alert)
        try c.encodeExplicitly(dto.nextSignInAt, forKey: .nextSignInAt)
        try c.encodeExplicitly(dto.signInHeldUntil, forKey: .signInHeldUntil)
        try c.encodeExplicitly(dto.storeProblem, forKey: .storeProblem)
        try c.encodeExplicitly(dto.settings.location.map { LocationJSON(location: $0, plugs: dto.plugs) },
                               forKey: .location)
        try c.encode(dto.settings.acceptMode.rawValue, forKey: .acceptMode)
        try c.encode(RunJSON(run: dto.run), forKey: .run)
        try c.encodeExplicitly(dto.phone.map(PhoneJSON.init), forKey: .phone)
        try c.encodeExplicitly(dto.target.map(TargetJSON.init), forKey: .target)
        try c.encodeExplicitly(dto.stopTarget.map { StopTargetJSON(sessionId: $0.sessionId) }, forKey: .stopTarget)
        try c.encodeExplicitly(dto.readingAfter?.uuidString.lowercased(), forKey: .readingAfter)
        try c.encodeExplicitly(dto.corrected.map(CorrectionJSON.init), forKey: .corrected)
        try c.encodeExplicitly(dto.refreshed.map(RefreshAnswerJSON.init), forKey: .refreshed)
        try c.encode(CapabilitiesJSON.current, forKey: .capabilities)
        try c.encode(SettingsSnapshotJSON(settings: dto.settings, historyDays: dto.historyDays, shared: dto.shared,
                                          fullSpeedEnabled: dto.fullSpeedEnabled),
                     forKey: .settings)
        try c.encodeExplicitly(dto.lastReadAt, forKey: .lastReadAt)
        try c.encode(AccountJSON(hint: dto.accountHint, paused: dto.accountPaused, idle: dto.accountIdle),
                     forKey: .account)
        try c.encode(ClientsJSON(reads: dto.clients), forKey: .clients)
        try c.encode(PushStatusJSON(dto.push), forKey: .push)
        try c.encode(dto.settings.excludedChargers, forKey: .excludedChargers)
        try c.encodeExplicitly(dto.stations.map { Stations(queued: $0.queued, excludedQueued: $0.excludedQueued) },
                               forKey: .stations)
    }
}

/// `stop`'s target: `{sessionId}`, the session ChargePoint lets this account stop. Kept apart
/// from the offer `target`, whose shape the iPhone decodes strictly.
struct StopTargetJSON: Encodable {
    let sessionId: Int64
}

/// The account: `{hint, paused, idle}`. `hint` is the saved email masked ("r•••@g•••.com"), null
/// with none saved; `paused` is the admin's pause, `idle` the 7-day rule (`DormancyPolicy`). Both
/// were added in 0.3 (older clients ignore them).
struct AccountJSON: Encodable {
    let hint: String?
    let paused: Bool
    let idle: Bool

    private enum CodingKeys: String, CodingKey { case hint, paused, idle }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeExplicitly(hint, forKey: .hint)
        try c.encode(paused, forKey: .paused)
        try c.encode(idle, forKey: .idle)
    }
}

/// `{iphone: {lastReadAt}, dashboard: {lastReadAt}}`: when each client last read the snapshot
/// (`GET /v1/snapshot?client=`), null before it has, since the brain started.
struct ClientsJSON: Encodable {
    let reads: [SnapshotClient: Date]

    private struct Read: Encodable {
        let at: Date?
        private enum CodingKeys: String, CodingKey { case lastReadAt }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeExplicitly(at, forKey: .lastReadAt)
        }
    }

    private enum CodingKeys: String, CodingKey { case iphone, dashboard }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Read(at: reads[.iphone]), forKey: .iphone)
        try c.encode(Read(at: reads[.dashboard]), forKey: .dashboard)
    }
}

/// The current actionable entry, in the shape `POST /v1/command`'s `target` takes:
/// `{"phase", "stationIds": [ids] | null, "deviceId": id | null, "port": n | null,
/// "startMs": ms | null}`. A null `stationIds` is not checked (too many to name); a null
/// `deviceId`, `port` or `startMs` means ChargePoint names none, and must still name none.
struct TargetJSON: Encodable {
    let target: CommandTarget

    private enum CodingKeys: String, CodingKey { case phase, stationIds, deviceId, port, startMs }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(target.phase, forKey: .phase)
        try c.encodeExplicitly(target.stationIds, forKey: .stationIds)
        try encode(target.deviceId, forKey: .deviceId, in: &c)
        try encode(target.port, forKey: .port, in: &c)
        try encode(target.startMs, forKey: .startMs, in: &c)
    }

    /// An unchecked part is left out; an absent one is an explicit null.
    private func encode<Value: Encodable>(_ part: TargetPart<Value>, forKey key: CodingKeys,
                                          in c: inout KeyedEncodingContainer<CodingKeys>) throws {
        switch part {
        case .unchecked: break
        case .absent: try c.encodeNil(forKey: key)
        case .value(let value): try c.encode(value, forKey: key)
        }
    }
}

/// The phone view (ruling R22): `version` (1), `state` (HearthCore's `CpState` wire), `display`
/// (HearthCore's `CpSnapshot`, in its own Codable shape: an unset optional is left out) and
/// `observedAt`, and `updatedAt` (0.3.2). The iPhone decodes `state` and `display` with HearthCore itself.
struct PhoneJSON: Encodable {
    let view: BrainPhoneView

    private enum CodingKeys: String, CodingKey {
        case version, state, display, observedAt, updatedAt, offerExcluded
        case offerOtherPort, offerShared, offerKw, charging, zeroIncluded, chargingNumbersUnavailable, signInLapsed, autoSnoozeFailed
    }

    /// `{kw, moveBy, slowed}` while charging (0.3.9): the session's live power (null before a
    /// read), when the site's limit says to move (null when unknown), and whether it slowed down.
    private struct Charging: Encodable {
        let power: ChargingPower
        private enum CodingKeys: String, CodingKey { case kw, moveBy, slowed, slowedKw, notDrawing }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeExplicitly(power.kw, forKey: .kw)
            try c.encodeExplicitly(power.moveBy, forKey: .moveBy)
            try c.encode(power.slowed, forKey: .slowed)
            try c.encodeIfPresent(power.slowedKw, forKey: .slowedKw)
            // 0.3.41 (F-66): left out unless the session is not drawing power.
            if power.notDrawing { try c.encode(true, forKey: .notDrawing) }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(BrainPhoneView.version, forKey: .version)
        try c.encode(view.state, forKey: .state)
        try c.encode(view.display, forKey: .display)
        try c.encode(view.observedAt, forKey: .observedAt)
        // The Live Activity's order (0.3.2): the same time the pushes of this state carry.
        try c.encodeIfPresent(view.updatedAt, forKey: .updatedAt)
        // An excluded charger's offer, let lapse (0.3.7): left out otherwise.
        if view.offerExcluded { try c.encode(true, forKey: .offerExcluded) }
        // 0.3.9, each left out when not known or not so.
        try c.encodeIfPresent(view.offerPort?.otherPort?.rawValue, forKey: .offerOtherPort)
        try c.encodeIfPresent(view.offerPort?.shared, forKey: .offerShared)
        try c.encodeIfPresent(view.offerPort?.portKw, forKey: .offerKw)
        try c.encodeIfPresent(view.chargingPower.map(Charging.init), forKey: .charging)
        if view.zeroIncluded { try c.encode(true, forKey: .zeroIncluded) }
        // 0.3.29 (QA-45): ChargePoint gives no numbers for the session; left out otherwise. The card's
        // `display.portNote` and the Live Activity's `portNote` carry the words.
        if view.chargingNumbersUnavailable { try c.encode(true, forKey: .chargingNumbersUnavailable) }
        // 0.3.40 (F-98b): the sign-in lapsed and no good reading since; left out otherwise. The
        // phone's own Live Activity update of a charging state is built with it.
        if view.signInLapsed { try c.encode(true, forKey: .signInLapsed) }
        // 0.3.40 (F-99a): Auto's snooze of the hold failed; left out otherwise.
        if view.autoSnoozeFailed { try c.encode(true, forKey: .autoSnoozeFailed) }
    }
}

/// What this brain supports, so a client enables a control only when the brain has it. Older
/// brains send no `capabilities`, which a client reads as none.
struct CapabilitiesJSON: Encodable, Equatable {
    /// Auto: `autoOn` / `autoOff` arm and disarm the run (Phase 2 Task 5).
    let auto: Bool
    /// `stop` ends the charging session (the widgets' Stop).
    let stop: Bool
    /// Since 0.3.2: a registration may carry `widgetToken`, and the brain pushes the phone's
    /// widgets (WidgetKit push) on every change that matters. A brain before it refuses the key.
    let widgetPush: Bool
    /// Since 0.3.11: `joinAuto` joins and arms Auto as one command. A brain before it refuses the
    /// word ("Unknown command"), so a phone sends it only when this says so.
    let joinAuto: Bool
    /// Since 0.3.30 (QA-47): a registration may carry `clearTokens` (the token fields it clears on
    /// purpose; a field left out or null is kept). A brain before it refuses the key, so a phone
    /// sends it only when this says so.
    let clearTokens: Bool
    /// Since 0.3.42 (QA-183): a `leave` may carry the snapshot's `target`, what the owner was shown. A
    /// brain before it refuses one, so a phone sends it only when this says so.
    let leaveTarget: Bool

    static let current = CapabilitiesJSON(auto: true, stop: true, widgetPush: true, joinAuto: true, clearTokens: true,
                                          leaveTarget: true)
}

/// The saved location: what the card calls it (the owner's label, else ChargePoint's name), its
/// full address, how many chargers it has, and its last plug counts (`plugs`, null until read).
struct LocationJSON: Encodable {
    let location: CpLocation
    let plugs: PlugCounts?

    private enum CodingKeys: String, CodingKey { case name, address, chargers, plugs }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(location.title, forKey: .name)
        try c.encode(location.fullAddress, forKey: .address)
        try c.encode(location.deviceIds.count, forKey: .chargers)
        try c.encodeExplicitly(plugs.map(PlugsJSON.init), forKey: .plugs)
    }
}

/// The site's plug counts: `{free, inUse, offline, total, floors: [{level, free, total}],
/// checkedAt}`, so a client can say "as of 7:42 PM". The location's `plugs` is null only until a
/// read: a read that named none of the site's chargers is all zeros (`total` 0).
struct PlugsJSON: Encodable {
    let now: CpNow
    let floors: [CpFloor]
    let checkedAt: Date

    init(_ plugs: PlugCounts) {
        now = plugs.now ?? CpNow(free: 0, inUse: 0, offline: 0, stations: 0)
        floors = plugs.floors; checkedAt = plugs.checkedAt
    }

    private enum CodingKeys: String, CodingKey { case free, inUse, offline, total, floors, checkedAt }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(now.free, forKey: .free)
        try c.encode(now.inUse, forKey: .inUse)
        try c.encode(now.offline, forKey: .offline)
        try c.encode(now.total, forKey: .total)
        try c.encode(floors, forKey: .floors)
        try c.encode(checkedAt, forKey: .checkedAt)
    }
}

/// Every setting the phone can change, in one object: `{acceptMode, alerts{offer, accepted,
/// snoozed, second, move}, location{id, name} | null, watchOnly, excludedChargers}`, and from 0.3.9
/// `avoidShared`, `includeShared`, `fullSpeedOnly` (settings) with `sharedExcluded`,
/// `sharedCheckedAt` and `zeroIncluded` (read-only, what they mean at the saved site now). `location.id` is the saved
/// site's stable id (the one a search offers for it). `PUT /v1/settings` takes an id only while
/// the search that offered it is recent (`LocationPolicy.offerLifetime`, 1 h, and not across a
/// restart), so a client compares it with a fresh search's ids; it is not a lasting handle.
struct SettingsSnapshotJSON: Encodable {
    let settings: BrainSettings
    /// The add-on's `retention_days` (read-only: an add-on option, not a PUT setting).
    let historyDays: Int
    var shared = SharedSiteView.none
    /// F-44: `fullSpeedOnly` is left out while the feature is disabled.
    var fullSpeedEnabled = FullSpeedPolicy.fullSpeedEnabled

    private enum CodingKeys: String, CodingKey {
        case acceptMode, alerts, location, watchOnly, historyDays, excludedChargers
        case avoidShared, includeShared, fullSpeedOnly, sharedExcluded, sharedCheckedAt, zeroIncluded
    }
    private struct Site: Encodable { let id: String; let name: String }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(settings.acceptMode.rawValue, forKey: .acceptMode)
        try c.encode(settings.alerts, forKey: .alerts)
        try c.encodeExplicitly(settings.location.map { Site(id: OfferedLocation(location: $0).id, name: $0.title) },
                               forKey: .location)
        try c.encode(settings.watchOnly, forKey: .watchOnly)
        try c.encode(historyDays, forKey: .historyDays)
        try c.encode(settings.excludedChargers, forKey: .excludedChargers)
        try c.encode(settings.avoidShared, forKey: .avoidShared)
        try c.encode(settings.includeShared, forKey: .includeShared)
        if fullSpeedEnabled { try c.encode(settings.fullSpeedOnly, forKey: .fullSpeedOnly) }
        try c.encode(shared.autoExcluded, forKey: .sharedExcluded)
        try c.encodeExplicitly(shared.checkedAt, forKey: .sharedCheckedAt)
        try c.encode(shared.zeroIncluded, forKey: .zeroIncluded)
    }
}

/// The run: always present, `active` false and every other value an explicit null (or false)
/// with no run.
struct RunJSON: Encodable {
    let run: RunStatus

    private enum CodingKeys: String, CodingKey { case active, startedAt, source, state, deadline, auto }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(run.active, forKey: .active)
        try c.encodeExplicitly(run.startedAt, forKey: .startedAt)
        try c.encodeExplicitly(run.source, forKey: .source)
        try c.encodeExplicitly(run.state, forKey: .state)
        try c.encodeExplicitly(run.deadline, forKey: .deadline)
        try c.encode(run.auto, forKey: .auto)
    }
}

/// `QueueSpot`. `position` is null until the first place-in-line read has answered.
struct QueueSpotJSON: Encodable {
    let spot: SeenSpot

    private enum CodingKeys: String, CodingKey {
        case position, building, chargers, joinedAt, state, offer
    }

    /// `{charger, offeredAt, until}`: the charger as the phone names it (null when ChargePoint
    /// names none, e.g. while snoozed), when the offer's window opened and when it runs out.
    private struct Offer: Encodable {
        let charger: String?
        let offeredAt: Date?
        let until: Date?
        private enum CodingKeys: String, CodingKey { case charger, offeredAt, until }
        func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encodeExplicitly(charger, forKey: .charger)
            try c.encodeExplicitly(offeredAt, forKey: .offeredAt)
            try c.encodeExplicitly(until, forKey: .until)
        }
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(spot.state, forKey: .state)
        let known = spot.offerCharger != nil || spot.offerUntil != nil
        try c.encodeExplicitly(known ? Offer(charger: spot.offerCharger, offeredAt: spot.offerStart,
                                             until: spot.offerUntil) : nil, forKey: .offer)
        try c.encodeExplicitly(spot.position, forKey: .position)
        try c.encode(spot.building, forKey: .building)
        try c.encode(spot.chargers, forKey: .chargers)
        // The brain cannot know when the line was joined; it is when the brain first saw it.
        try c.encode(spot.seenSince, forKey: .joinedAt)
    }
}

/// `BrainRequest`. A request still in flight (`received` or `started`) is `"running"` with a null
/// `durationMs` (ruling R16), so the dashboard never shows an outcome it has not had.
struct RequestJSON: Encodable {
    static let running = "running"

    let row: RequestRow

    private enum CodingKeys: String, CodingKey {
        case id, at, source, command, title, outcome, durationMs, note, steps
    }

    func encode(to encoder: any Encoder) throws {
        let inFlight = StoreVocabulary.inFlight.contains(row.outcome)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(row.id.uuidString.lowercased(), forKey: .id)
        try c.encode(row.at, forKey: .at)
        try c.encode(row.source, forKey: .source)
        try c.encode(row.command, forKey: .command)
        try c.encode(row.title, forKey: .title)
        try c.encode(inFlight ? Self.running : row.outcome, forKey: .outcome)
        try c.encodeExplicitly(inFlight ? nil : row.durationMs, forKey: .durationMs)
        try c.encode(row.note, forKey: .note)
        try c.encode(row.steps, forKey: .steps)
    }
}

/// `GET /v1/requests`: `{"requests": [BrainRequest]}`, newest first.
struct RequestsJSON: Encodable {
    let requests: [RequestJSON]
}

/// `GET /v1/health`.
struct HealthJSON: Encodable {
    let ok: Bool
    let version: String
}

/// `POST /v1/command`'s 202, with the id in lowercase.
struct AcceptedJSON: Encodable {
    let requestId: UUID

    private enum CodingKeys: String, CodingKey { case requestId }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(requestId.uuidString.lowercased(), forKey: .requestId)
    }
}

/// Every refusal with a body: `{"error": "..."}`. The text never carries anything the caller sent.
struct ErrorJSON: Encodable {
    let error: String
}

/// The snapshot's `corrected`: `{id, note}` (0.3.12).
struct CorrectionJSON: Encodable {
    let id: String
    let note: String

    init(_ correction: BrainCorrection) {
        id = correction.requestId.uuidString.lowercased()
        note = correction.note
    }
}

/// The snapshot's `refreshed`: `{id, readAt, note}` (0.3.42).
struct RefreshAnswerJSON: Encodable {
    let id: String
    let readAt: Date
    let note: String

    init(_ answer: RefreshAnswer) {
        id = answer.requestId.uuidString.lowercased()
        readAt = answer.readAt
        note = answer.note
    }
}
