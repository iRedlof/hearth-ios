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

    public init(state: CpState, display: CpSnapshot, observedAt: Date?, version: Int = Self.supportedVersion) {
        self.version = version; self.state = state; self.display = display; self.observedAt = observedAt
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
    public static let currentVersion = 1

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

    public init(scope: String, brainNow: Date, state: CpState?, display: CpSnapshot, observedAt: Date? = nil) {
        version = Self.currentVersion
        self.scope = scope; self.brainNow = brainNow; self.state = state; self.display = display
        self.observedAt = observedAt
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
}

/// Newer-wins between the app and the widget extension, which both fetch (Review Focus 3).
public enum CpBrainViewRule {
    /// No fetch is outrun by more than this (request timeouts are far shorter); an answer this
    /// much older than the cached one means the brain's clock went back, and the answer is taken.
    public static let clockRewindTolerance: TimeInterval = 5 * 60

    /// Whether `cached` stays in force over `incoming`.
    public static func keeps(_ cached: CpBrainViewRecord?, over incoming: CpBrainViewRecord) -> Bool {
        guard let cached, cached.scope == incoming.scope else { return false }
        let lead = cached.brainNow.timeIntervalSince(incoming.brainNow)
        return lead > 0 && lead <= clockRewindTolerance
    }
}

/// The App Group record of the last brain answer (`CpBrainViewRecord`).
public struct CpBrainViewStore: Sendable {
    /// The view carries floors, keys and stats: a few kilobytes; far larger is not ours.
    public static let maximumBytes = 256 * 1024
    public static let recordName = "cp-brain-view"

    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// This account's last answer; nil when there is none, it is unreadable or another account's.
    public func current(scope: String) -> CpBrainViewRecord? {
        guard let record = Self.decode(try? storage.read()), record.scope == scope else { return nil }
        return record
    }

    /// Stores `incoming` unless a newer answer is already stored; returns the answer in force.
    @discardableResult
    public func apply(_ incoming: CpBrainViewRecord) throws -> CpBrainViewRecord {
        var result = incoming
        try storage.update { data in
            let cached = Self.decode(data)
            if CpBrainViewRule.keeps(cached, over: incoming), let cached {
                result = cached
                return nil
            }
            return try JSONEncoder().encode(incoming)
        }
        return result
    }

    public func clear() throws { try storage.remove() }

    private static func decode(_ data: Data?) -> CpBrainViewRecord? {
        guard let data, let record = try? JSONDecoder().decode(CpBrainViewRecord.self, from: data),
              record.version == CpBrainViewRecord.currentVersion,
              record.brainNow.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return record
    }
}
