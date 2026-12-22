import Foundation

/// The brain's `phone` view (Phase 2 Task 6b): the same HearthCore `CpState` and `CpSnapshot` the
/// iPhone builds, made by the brain with the iPhone's own mapping, so the two never disagree.
public struct CpBrainPhoneView: Codable, Sendable, Equatable {
    /// The only shape this Hearth reads; any other shows `CpBrainText.updateHearth`.
    public static let supportedVersion = 1

    public let version: Int
    public let state: CpState
    public let display: CpSnapshot
    /// When the brain's reading was taken (the card's "Checked" time).
    public let observedAt: Date?
    /// The brain's time for the state the Live Activity shows (brain 0.3.2): the time its pushes of
    /// this state carry, so the phone's own update of it is ordered with them. nil from an older brain.
    public let updatedAt: Date?
    /// The offer is at an excluded charger and Auto lets it lapse (brain 0.3.7: `phone.offerExcluded`,
    /// left out for an ordinary offer). The brain's card already has no Accept; the phone's own Live
    /// Activity update must be built with it too. nil from an older brain.
    public let offerExcluded: Bool?
    /// The live session's power as the brain read it (brain 0.3.9 `phone.charging`; QA-73 reads its
    /// `kw`): the Live Activity's `sessionKw` when ChargePoint's own reading has none, so the
    /// phone's own update equals the brain's push. nil when not charging, or from an older brain.
    public let charging: Charging?
    /// The sign-in lapsed and no good reading since (brain 0.3.40, F-98b: `phone.signInLapsed`): the
    /// phone's own Live Activity update of a charging state carries the warning, as the brain's does.
    public let signInLapsed: Bool?
    /// Auto's snooze of the hold failed (brain 0.3.40, F-99a: `phone.autoSnoozeFailed`).
    public let autoSnoozeFailed: Bool?

    /// `phone.charging`, the part the phone reads.
    public struct Charging: Codable, Sendable, Equatable {
        public let kw: Double?
        public init(kw: Double?) { self.kw = kw }
    }

    public init(state: CpState, display: CpSnapshot, observedAt: Date?, updatedAt: Date? = nil,
                version: Int = Self.supportedVersion, offerExcluded: Bool? = nil, charging: Charging? = nil,
                signInLapsed: Bool? = nil, autoSnoozeFailed: Bool? = nil) {
        self.version = version; self.state = state; self.display = display; self.observedAt = observedAt
        self.updatedAt = updatedAt; self.offerExcluded = offerExcluded
        self.charging = charging; self.signInLapsed = signInLapsed; self.autoSnoozeFailed = autoSnoozeFailed
    }
}

/// What one `GET /api/hearth_brain/snapshot` body says about the phone view.
public enum CpBrainViewDecode: Sendable, Equatable {
    /// A v1 view, stamped with the brain's own `now`.
    case view(now: Date, CpBrainPhoneView)
    /// `phone` is null: the brain has not read ChargePoint yet.
    case notReadYet(now: Date)
    /// `phone.version` is not one this Hearth reads.
    case unsupportedVersion(now: Date)
    /// No `phone` key at all: a brain older than the phone view.
    case brainTooOld(now: Date)
    /// Not a snapshot this Hearth can read (no `now`, or a v1 view that does not decode).
    case malformed
}

public enum CpBrainViewDecoder {
    /// Decodes the snapshot's `now` and `phone`; every other key is the dashboard's and ignored.
    public static func decode(_ data: Data) -> CpBrainViewDecode {
        guard let head = try? decoder.decode(Head.self, from: data),
              head.now.timeIntervalSinceReferenceDate.isFinite else { return .malformed }
        switch head.phone {
        case .absent: return .brainTooOld(now: head.now)
        case .null: return .notReadYet(now: head.now)
        case .version(let version) where version != CpBrainPhoneView.supportedVersion:
            return .unsupportedVersion(now: head.now)
        case .version:
            guard let body = try? decoder.decode(Body.self, from: data) else { return .malformed }
            return .view(now: head.now, body.phone)
        }
    }

    /// The snapshot's `target`: the offer the owner is shown, for acting commands to name. nil
    /// when it is null, left out (a brain before targets) or not a target the brain would take.
    /// The snapshot's `capabilities.stop`: whether this brain takes `stop`. False when it is
    /// missing (a brain before Stop) or not a boolean.
    /// The snapshot's `corrected` (brain 0.3.12); nil when none or malformed.
    public static func corrected(_ data: Data) -> CpBrainCorrection? {
        struct Body: Decodable {
            struct Item: Decodable { let id: String; let note: String }
            let corrected: Item?
        }
        guard let item = (try? decoder.decode(Body.self, from: data))?.corrected,
              item.note.count <= CpBrainRequestRow.maxNoteLength else { return nil }
        return CpBrainCorrection(requestId: item.id, note: item.note)
    }

    /// The snapshot's `readingAfter` (brain 0.3.12): the request whose re-read still runs.
    public static func readingAfter(_ data: Data) -> String? {
        struct Body: Decodable { let readingAfter: String? }
        return (try? decoder.decode(Body.self, from: data))?.readingAfter
    }

    public static func canStop(_ data: Data) -> Bool {
        (try? decoder.decode(CapabilitiesBody.self, from: data))?.capabilities?.stop == true
    }

    /// The snapshot's `capabilities.widgetPush` (brain 0.3.2): the brain takes the phone's widget
    /// push token in a registration and pushes the widgets. False when missing (an older brain,
    /// which refuses the key) or not a boolean.
    public static func takesWidgetToken(_ data: Data) -> Bool {
        (try? decoder.decode(CapabilitiesBody.self, from: data))?.capabilities?.widgetPush == true
    }

    /// The snapshot's `capabilities.joinAuto` (brain 0.3.11): the brain takes Join + Auto as one
    /// `joinAuto` command. False when missing (an older brain, which refuses the word).
    public static func takesJoinAuto(_ data: Data) -> Bool {
        (try? decoder.decode(CapabilitiesBody.self, from: data))?.capabilities?.joinAuto == true
    }

    /// The snapshot's `capabilities.leaveTarget` (QA-183): the brain takes Leave's target. False
    /// when missing (an older brain, which refuses it).
    public static func takesLeaveTarget(_ data: Data) -> Bool {
        (try? decoder.decode(CapabilitiesBody.self, from: data))?.capabilities?.leaveTarget == true
    }

    private struct CapabilitiesBody: Decodable {
        struct Capabilities: Decodable {
            let stop: Bool?
            let widgetPush: Bool?
            let joinAuto: Bool?
            let leaveTarget: Bool?

            private enum Keys: String, CodingKey { case stop, widgetPush, joinAuto, leaveTarget }

            /// Each flag on its own: a damaged one never hides the other.
            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: Keys.self)
                stop = try? container.decodeIfPresent(Bool.self, forKey: .stop)
                widgetPush = try? container.decodeIfPresent(Bool.self, forKey: .widgetPush)
                joinAuto = try? container.decodeIfPresent(Bool.self, forKey: .joinAuto)
                leaveTarget = try? container.decodeIfPresent(Bool.self, forKey: .leaveTarget)
            }
        }
        let capabilities: Capabilities?

        private enum Keys: String, CodingKey { case capabilities }

        init(from decoder: any Decoder) throws {
            capabilities = try? decoder.container(keyedBy: Keys.self).decodeIfPresent(Capabilities.self, forKey: .capabilities)
        }
    }

    public static func target(_ data: Data) -> HaBrainTarget? {
        (try? decoder.decode(TargetBody.self, from: data))?.target
    }

    /// The snapshot's `location.plugs.checkedAt`: when the brain last read the plug counts. nil
    /// with no location, counts never read, or a body this Hearth cannot read.
    public static func plugsCheckedAt(_ data: Data) -> Date? {
        (try? decoder.decode(PlugsBody.self, from: data))?.location?.plugs?.checkedAt
    }

    private struct PlugsBody: Decodable {
        struct Location: Decodable { let plugs: Plugs? }
        struct Plugs: Decodable { let checkedAt: Date }
        let location: Location?
    }

    private struct TargetBody: Decodable {
        let target: HaBrainTarget?

        private enum Keys: String, CodingKey { case target }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            target = try? container.decodeIfPresent(HaBrainTarget.self, forKey: .target)
        }
    }

    /// The brain writes every date as ISO-8601 with the Home Assistant zone's numeric offset
    /// (`2026-12-08T09:00:00-08:00`), whole seconds; `Z` and fractions are read too.
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = parseDate(text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "not an ISO-8601 date"))
        }
        return decoder
    }()

    static func parseDate(_ text: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text) { return date }
        return try? Date.ISO8601FormatStyle().parse(text)
    }

    private enum PhoneHead { case absent, null, version(Int) }

    private struct Head: Decodable {
        let now: Date
        let phone: PhoneHead

        private enum Keys: String, CodingKey { case now, phone }
        private struct Versioned: Decodable { let version: Int }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            now = try container.decode(Date.self, forKey: .now)
            if !container.contains(.phone) {
                phone = .absent
            } else if try container.decodeNil(forKey: .phone) {
                phone = .null
            } else {
                phone = .version(try container.decode(Versioned.self, forKey: .phone).version)
            }
        }
    }

    private struct Body: Decodable { let phone: CpBrainPhoneView }
}

/// The last brain answer, shared through the App Group: the app writes it on every fetch, the
/// widget extension and the Live Activity read it. Scoped to one Home Assistant account.
public struct CpBrainViewRecord: Codable, Sendable, Equatable {
    public static let currentVersion = 2
    /// How long a received answer may drive the Live Activity (Review: an old answer must never
    /// start one).
    public static let liveFreshness: TimeInterval = 10 * 60

    public let version: Int
    public let scope: String
    /// The brain's `now` for this answer: the order of answers (newer wins).
    public let brainNow: Date
    /// When the brain's reading was taken; nil when the answer had none.
    public let observedAt: Date?
    /// nil when the answer had no view (not read yet, or an unknown shape).
    public let state: CpState?
    /// What the card draws for this answer.
    public let display: CpSnapshot
    /// Device time the request went out: an answer asked for before the latest move into brain
    /// mode belongs to an earlier stint (`CpBrainVerdict.enteredAt`).
    public let requestedAt: Date
    /// Device time the answer arrived.
    public let receivedAt: Date
    /// Device time of a failed read after this answer; nil while the last read worked.
    public let failedAt: Date?
    /// The offer this answer shows, as the snapshot's `target` names it: what a key drawn from it
    /// sends with accept, snooze, rejoin, still and done. nil when nothing is actionable (and in a
    /// record written before commands went through the brain).
    public let target: HaBrainTarget?
    /// When the brain last read the location's plug counts (`location.plugs.checkedAt`); nil when
    /// it never has (and in a record written before the counts were read on request).
    public let plugsCheckedAt: Date?
    /// The answer's `capabilities.stop`: Stop goes to this brain. nil in a record written before
    /// it was read (read as no).
    public let canStop: Bool?
    /// The session Stop names (the answer's `stopTarget`); nil when none is stoppable.
    public let stopTarget: HaBrainStopTarget?
    /// The brain's accept mode setting from the snapshot; nil in older cached records or when the
    /// snapshot has no account settings.
    public let acceptMode: CpAcceptMode?
    /// The brain's time for the state the Live Activity shows (`CpBrainPhoneView.updatedAt`), the
    /// Live Activity's order and ActivityKit timestamp. nil from a brain before 0.3.2, and in a
    /// record written before it was read.
    public let liveUpdatedAt: Date?
    /// The saved site's chargers a join leaves out (the snapshot's `settings.excludedChargers`,
    /// brain 0.3.6), for the Join step's count; nil from an older brain or record (none excluded).
    public let excludedChargers: [Int64]?
    /// The offer shown is at an excluded charger and Auto lets it lapse (`CpBrainPhoneView
    /// .offerExcluded`, brain 0.3.7): the Live Activity draws no Accept. nil: an ordinary offer, or
    /// an older brain or record.
    public let offerExcluded: Bool?
    /// The request whose re-read the brain is still running (the snapshot's `readingAfter`, brain
    /// 0.3.12): its confirm step says "Finding your place…". nil otherwise, and from older brains.
    public let readingAfter: String?
    /// The snapshot's `corrected` (brain 0.3.12): a confirmed request its re-read did not bear out.
    public let corrected: CpBrainCorrection?
    /// The brain's own read of the live session's power (`CpBrainPhoneView.charging.kw`): the Live
    /// Activity's `sessionKw` when ChargePoint's reading has none (QA-73, F-98b). nil otherwise.
    public let sessionKw: Double?
    /// The sign-in lapsed and no good reading since (`CpBrainPhoneView.signInLapsed`, F-98b).
    public let signInLapsed: Bool?
    /// Auto's snooze of the hold failed (`CpBrainPhoneView.autoSnoozeFailed`, F-99a).
    public let autoSnoozeFailed: Bool?

    /// The brain time the phone's own Live Activity update of this answer carries (its order, and
    /// ActivityKit's `timestamp`): the brain's time for the state (0.3.2), else, from an older
    /// brain, the answer's own time. That is no earlier than the state it shows and on the brain's
    /// clock, the clock 0.3.1 stamps its pushes with at sending, so a push of a newer state still
    /// wins, and one sent before this answer no longer loses to the phone's own now.
    public var liveStateTime: Date { liveUpdatedAt ?? brainNow }

    public init(scope: String, brainNow: Date, state: CpState?, display: CpSnapshot, observedAt: Date? = nil,
                requestedAt: Date, receivedAt: Date, failedAt: Date? = nil, target: HaBrainTarget? = nil,
                plugsCheckedAt: Date? = nil, canStop: Bool? = nil, stopTarget: HaBrainStopTarget? = nil,
                acceptMode: CpAcceptMode? = nil, liveUpdatedAt: Date? = nil, excludedChargers: [Int64]? = nil,
                offerExcluded: Bool? = nil, readingAfter: String? = nil, corrected: CpBrainCorrection? = nil,
                sessionKw: Double? = nil, signInLapsed: Bool? = nil, autoSnoozeFailed: Bool? = nil) {
        version = Self.currentVersion
        self.sessionKw = sessionKw
        self.signInLapsed = signInLapsed
        self.autoSnoozeFailed = autoSnoozeFailed
        self.readingAfter = readingAfter
        self.corrected = corrected
        self.scope = scope; self.brainNow = brainNow; self.state = state; self.display = display
        self.observedAt = observedAt; self.requestedAt = requestedAt; self.receivedAt = receivedAt
        self.failedAt = failedAt; self.target = target; self.plugsCheckedAt = plugsCheckedAt; self.canStop = canStop
        self.stopTarget = stopTarget; self.acceptMode = acceptMode
        self.liveUpdatedAt = liveUpdatedAt; self.excludedChargers = excludedChargers
        self.offerExcluded = offerExcluded
    }

    /// This answer with the excluded list a Save just set (the rest as the brain sent it).
    func excluding(_ ids: [Int64]) -> CpBrainViewRecord {
        CpBrainViewRecord(scope: scope, brainNow: brainNow, state: state, display: display, observedAt: observedAt,
                          requestedAt: requestedAt, receivedAt: receivedAt, failedAt: failedAt, target: target,
                          plugsCheckedAt: plugsCheckedAt, canStop: canStop, stopTarget: stopTarget,
                          acceptMode: acceptMode, liveUpdatedAt: liveUpdatedAt, excludedChargers: ids,
                          offerExcluded: offerExcluded, sessionKw: sessionKw, signInLapsed: signInLapsed,
                          autoSnoozeFailed: autoSnoozeFailed)
    }

    func failed(at date: Date) -> CpBrainViewRecord {
        CpBrainViewRecord(scope: scope, brainNow: brainNow, state: state, display: display, observedAt: observedAt,
                          requestedAt: requestedAt, receivedAt: receivedAt, failedAt: date, target: target,
                          plugsCheckedAt: plugsCheckedAt, canStop: canStop, stopTarget: stopTarget,
                          acceptMode: acceptMode, liveUpdatedAt: liveUpdatedAt, excludedChargers: excludedChargers,
                          offerExcluded: offerExcluded, sessionKw: sessionKw, signInLapsed: signInLapsed,
                          autoSnoozeFailed: autoSnoozeFailed)
    }

    /// When the widget should next ask: just past the view's deadline when one is coming, the
    /// armed pace while in line or charging, else the idle pace (`cpNextReload`'s intervals).
    public func nextReload(now: Date) -> Date {
        var wait = CP_RELOAD_IDLE_SECONDS
        if let state, state.charging != nil || state.waitlist != .notQueued { wait = CP_RELOAD_ARMED_SECONDS }
        if let deadline = display.deadline, deadline > now {
            wait = min(wait, deadline.timeIntervalSince(now) + CP_WAKE_SLACK_SECONDS)
        }
        return now.addingTimeInterval(max(wait, CP_WAKE_SLACK_SECONDS))
    }

    /// Whether this answer may drive the Live Activity at `now`: received within
    /// `liveFreshness` (and not from the future) with no failed read since. Otherwise an activity
    /// is never started from it, and one already showing is marked stale.
    public func drivesLiveActivity(now: Date) -> Bool {
        let age = now.timeIntervalSince(receivedAt)
        return failedAt == nil && age >= -CpBrainViewRule.clockRewindTolerance && age <= Self.liveFreshness
    }
}

/// Newer-wins between the app and the widget extension, which both fetch (Review Focus 3).
public enum CpBrainViewRule {
    /// How far the brain's clock may run ahead of this device before a stored answer is taken as
    /// written by a brain clock that has since gone back.
    public static let clockRewindTolerance: TimeInterval = 5 * 60

    /// Whether `cached` stays in force over `incoming`: always when it is newer by the brain's
    /// clock, unless its time is ahead of this device's by more than the tolerance (the brain's
    /// clock went back, so the incoming answer is the real present).
    public static func keeps(_ cached: CpBrainViewRecord?, over incoming: CpBrainViewRecord, deviceNow: Date) -> Bool {
        guard let cached, cached.scope == incoming.scope, cached.brainNow > incoming.brainNow else { return false }
        return cached.brainNow.timeIntervalSince(deviceNow) <= clockRewindTolerance
    }
}

/// The App Group record of the last brain answer (`CpBrainViewRecord`).
public struct CpBrainViewStore: Sendable {
    /// The view carries floors, keys and stats: a few kilobytes; far larger is not ours.
    public static let maximumBytes = 256 * 1024
    public static let recordName = "cp-brain-view"

    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// This account's last answer from the current brain-mode stint (asked for at or after
    /// `since`); nil when there is none, it is unreadable, another account's or older.
    public func current(scope: String, since: Date?) -> CpBrainViewRecord? {
        Self.usable(Self.decode(try? storage.read()), scope: scope, since: since)
    }

    /// Stores `incoming` unless a newer answer of this stint is already stored; returns the answer
    /// in force.
    @discardableResult
    public func apply(_ incoming: CpBrainViewRecord, since: Date?, deviceNow: Date) throws -> CpBrainViewRecord {
        var result = incoming
        try storage.update { data in
            let cached = Self.usable(Self.decode(data), scope: incoming.scope, since: since)
            if CpBrainViewRule.keeps(cached, over: incoming, deviceNow: deviceNow), let cached {
                result = cached
                return nil
            }
            return try JSONEncoder().encode(incoming)
        }
        return result
    }

    /// Notes a failed read on this account's stored answer (it stops driving the Live Activity).
    public func markFailed(scope: String, at date: Date) throws {
        try storage.update { data in
            guard let cached = Self.decode(data), cached.scope == scope, date >= cached.receivedAt else { return nil }
            return try JSONEncoder().encode(cached.failed(at: date))
        }
    }

    /// After a Save of the excluded chargers: this account's stored answer takes the new list, so
    /// the Join step counts the included chargers before the brain is read again.
    public func setExcludedChargers(_ ids: [Int64], scope: String) throws {
        try storage.update { data in
            guard let cached = Self.decode(data), cached.scope == scope else { return nil }
            return try JSONEncoder().encode(cached.excluding(ids))
        }
    }

    public func clear() throws { try storage.remove() }

    private static func usable(_ record: CpBrainViewRecord?, scope: String, since: Date?) -> CpBrainViewRecord? {
        guard let record, record.scope == scope else { return nil }
        if let since, record.requestedAt < since { return nil }
        return record
    }

    private static func decode(_ data: Data?) -> CpBrainViewRecord? {
        guard let data, let record = try? JSONDecoder().decode(CpBrainViewRecord.self, from: data),
              record.version == CpBrainViewRecord.currentVersion,
              record.brainNow.timeIntervalSinceReferenceDate.isFinite,
              record.receivedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return record
    }
}

public extension CpBrainViewRecord {
    /// The Live Activity content the phone builds from this answer (the controller's `CpLiveRead`):
    /// every input the brain's push of the same state uses (F-98b), so the two are equal: the
    /// reading's time, the brain's state time, the excluded offer, the port line, the brain's own
    /// session power and the lapse. nil without a state.
    func liveContent(origin: String, now: Date? = nil) -> CpLiveContent? {
        guard let state else { return nil }
        return cpLiveContent(state, origin: origin, checkedAt: observedAt ?? brainNow, updatedAt: liveStateTime,
                             offerExcluded: offerExcluded == true, portNote: display.portNote,
                             sessionKw: sessionKw, signInLapsed: signInLapsed == true,
                             autoSnoozeFailed: autoSnoozeFailed == true, now: now)
    }
}
