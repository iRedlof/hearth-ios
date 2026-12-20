import Foundation
import HearthCore

/// One offer an accept or snooze was sent for during the run (confirmed or not), by the parts of
/// the offer that do not change between readings: its charger, port and start (never the token,
/// which ChargePoint issues anew at every read). Auto never sends the same action for a matching
/// offer again, whatever phases come between (`matches`).
public struct AnsweredOffer: Codable, Sendable, Equatable {
    /// `accept` or `snooze`.
    public let action: String
    public let deviceId: Int64?
    public let port: Int?
    public let startMs: Int64?
    /// When an answer that names no start stops matching (an owner answer copied into a run, or
    /// the offer showing when that answer could not be read); nil: for the whole run.
    public let until: Date?

    static let actions: Set<String> = ["accept", "snooze"]
    /// At most this many are kept (the oldest go first).
    static let limit = 32

    public init(action: String, identity: CpObservedIdentity, until: Date? = nil) {
        self.action = action
        deviceId = identity.deviceID
        port = identity.port
        startMs = identity.startMs
        self.until = until
    }

    /// `offer` with its own expiry.
    init(action: String, offer: AnsweredOffer, until: Date?) {
        self.action = action
        deviceId = offer.deviceId
        port = offer.port
        startMs = offer.startMs
        self.until = until
    }

    /// Whether `identity` may be this offer: every part both know is the same. A part either one
    /// lacks (an offer shown without its window, say) cannot tell them apart, so it matches; an
    /// answer that names no start matches only until its `until` (at `now`, when given).
    public func matches(_ action: String, _ identity: CpObservedIdentity, at now: Date? = nil) -> Bool {
        if startMs == nil, let until, let now, now > until { return false }
        func same<T: Equatable>(_ a: T?, _ b: T?) -> Bool { a == nil || b == nil || a == b }
        return action == self.action && same(deviceId, identity.deviceID) && same(port, identity.port)
            && same(startMs, identity.startMs)
    }
}

/// The run the brain owns, in `/data/run.json` (0600, kept in backups): the shared engine's
/// `CpRun` in its wire form (`cpRunToWire`, as the iPhone keeps it), plus who started it.
/// No file means no run. A damaged, unreadable or newer file also means no run, so Auto is off
/// (`AccountRuntime.loadSettingsAndRun`): the next read shows the waitlist as seen, and nothing
/// acts on it.
public struct RunRecord: Codable, Sendable, Equatable {
    static let currentVersion = 1

    /// `cpRunToWire` of the run; always one `cpRunFromWire` reads back exactly.
    public let runWire: String
    public let startedAt: Date
    /// Who started the run: a request source (`StoreVocabulary.sources`).
    public let source: String
    /// The initiating device (the snapshot's `runDevice`); nil when not known.
    public let device: String?
    /// The offers this run already sent an accept or snooze for (`AnsweredOffer`), oldest first.
    public let answered: [AnsweredOffer]
    /// The initiating phone's install id (a command's `deviceId`): the only phone the run's pushes
    /// go to. Never a push token (those live only in push-tokens.json). nil: a run started off
    /// the phone, or by a phone before 0.2.5.
    public let deviceId: String?
    /// Android's run lifecycle fields (`RunTrack`, followed by `cpTrackPhase`). A file from before
    /// 0.2.16 has none: the next reading records the phase.
    public let track: RunTrack
    /// The Live Activity's latest brain time when it ran ahead of the clock (`LiveRevision`, 0.3.2):
    /// after a restart the next time is later than it. A file from before has none.
    public let liveStampedAt: Date?
    /// The run's lost Live Activity was started again by push (QA-08, `LiveRestorePolicy`): only
    /// once a run, across a restart too. A file from before 0.3.21 has none (false).
    public let liveRestored: Bool
    /// Something was pushed to the run's Live Activity (an update or a start, QA-49, 0.3.32): an end
    /// due with no activity token is owed after a restart too. A file from before has none (false).
    public let livePushed: Bool
    /// The sign-in lapsed with this run's Live Activity charging: the time of the last GOOD reading
    /// before it (the card's "Checked", F-98b), kept so the 60 min cap still counts from that read
    /// after a brain restart. nil: not lapsed, and in a file from before 0.3.40.
    public let lapseCheckedAt: Date?

    public init(run: CpRun, startedAt: Date, source: String, device: String?, answered: [AnsweredOffer] = [],
                deviceId: String? = nil, track: RunTrack = RunTrack(), liveStampedAt: Date? = nil,
                liveRestored: Bool = false, livePushed: Bool = false, lapseCheckedAt: Date? = nil) {
        runWire = cpRunToWire(run)
        self.startedAt = startedAt
        self.source = source
        self.device = device
        self.answered = Array(answered.suffix(AnsweredOffer.limit))
        self.deviceId = deviceId
        self.track = track
        self.liveStampedAt = liveStampedAt
        self.liveRestored = liveRestored
        self.livePushed = livePushed
        self.lapseCheckedAt = lapseCheckedAt
    }

    /// The same run with `lapseCheckedAt` kept (F-98b).
    func with(lapseCheckedAt: Date?) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run with `liveStampedAt` kept.
    func with(liveStampedAt: Date?) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run, its lost Live Activity started again (`liveRestored`).
    func restoringLive() -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt, liveRestored: true,
                  livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run, its Live Activity pushed to (`livePushed`).
    func pushingLive() -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt, liveRestored: liveRestored,
                  livePushed: true, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run with `run` as its engine run.
    func with(run: CpRun) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run with `track` as its lifecycle.
    func with(track: RunTrack) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run with `offer` answered too.
    func answering(_ offer: AnsweredOffer) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered + [offer],
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run without the newest `offer` (a step that, after all, sent nothing).
    func unanswering(_ offer: AnsweredOffer) -> RunRecord {
        var kept = answered
        if let index = kept.lastIndex(of: offer) { kept.remove(at: index) }
        return RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: kept,
                         deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                         liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run, given to the phone `deviceId` (a run started off the phone), its source kept.
    func tied(to deviceId: String) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: source, device: device, answered: answered,
                  deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// The same run, now the phone `deviceId`'s (a Join from another phone took it over).
    func taken(by deviceId: String) -> RunRecord {
        RunRecord(run: run, startedAt: startedAt, source: BrainRequestSource.iphone.rawValue, device: device,
                  answered: answered, deviceId: deviceId, track: track, liveStampedAt: liveStampedAt,
                  liveRestored: liveRestored, livePushed: livePushed, lapseCheckedAt: lapseCheckedAt)
    }

    /// Whether `action` was already sent for an offer that may be `identity`.
    func hasAnswered(_ action: String, _ identity: CpObservedIdentity, at now: Date? = nil) -> Bool {
        answered.contains { $0.matches(action, identity, at: now) }
    }

    /// The engine's run.
    public var run: CpRun { cpRunFromWire(runWire) }

    /// What makes the record unusable, or nil when it is sound. Names no contents.
    var problem: String? {
        // `cpRunFromWire` reads anything it cannot parse as a fresh, unarmed run: a wire that does
        // not come back unchanged is not one the engine wrote.
        if cpRunToWire(cpRunFromWire(runWire)) != runWire { return "not a run" }
        if !StoreVocabulary.sources.contains(source) { return "unknown source" }
        if let device, device.isEmpty { return "empty device" }
        if let deviceId, UUID(uuidString: deviceId)?.uuidString.lowercased() != deviceId { return "bad device id" }
        if answered.count > AnsweredOffer.limit || answered.contains(where: { !AnsweredOffer.actions.contains($0.action) }) {
            return "bad answered offers"
        }
        return nil
    }

    private enum CodingKeys: String, CodingKey {
        case version, runWire, startedAt, source, device, answered, deviceId, track, liveStampedAt, liveRestored
        case livePushed, lapseCheckedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        runWire = try c.decode(String.self, forKey: .runWire)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        source = try c.decode(String.self, forKey: .source)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        // A file from before answered offers were kept has none.
        answered = try c.decodeIfPresent([AnsweredOffer].self, forKey: .answered) ?? []
        // A file from before 0.2.5 names no phone.
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        // A file from before 0.2.16 has no lifecycle.
        track = try c.decodeIfPresent(RunTrack.self, forKey: .track) ?? RunTrack()
        // A file from before 0.3.2 has no Live Activity time.
        liveStampedAt = try c.decodeIfPresent(Date.self, forKey: .liveStampedAt)
        // A file from before 0.3.21 has no restore mark.
        liveRestored = try c.decodeIfPresent(Bool.self, forKey: .liveRestored) ?? false
        // A file from before 0.3.32 has no push mark.
        livePushed = try c.decodeIfPresent(Bool.self, forKey: .livePushed) ?? false
        // A file from before 0.3.40 has no lapse.
        lapseCheckedAt = try c.decodeIfPresent(Date.self, forKey: .lapseCheckedAt)
        if let problem { throw KeptFileError(description: problem) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(runWire, forKey: .runWire)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(source, forKey: .source)
        try c.encodeExplicitly(device, forKey: .device)
        try c.encode(answered, forKey: .answered)
        try c.encodeExplicitly(deviceId, forKey: .deviceId)
        try c.encode(track, forKey: .track)
        try c.encodeIfPresent(liveStampedAt, forKey: .liveStampedAt)
        // Left out until set, so a run without a restore reads and writes as before.
        if liveRestored { try c.encode(liveRestored, forKey: .liveRestored) }
        if livePushed { try c.encode(livePushed, forKey: .livePushed) }
        try c.encodeIfPresent(lapseCheckedAt, forKey: .lapseCheckedAt) // left out unless lapsed (F-98b)
    }
}

/// A run the brain refused to save (it would read back as damaged).
public struct RunRecordInvalid: Error, Equatable, Sendable {
    public let reason: String
}

/// The offer the owner sent an accept or snooze for while the brain had no run, in
/// `/data/owner-answer.json` (0600; no secret): a run started before `until` counts it as
/// answered, across a restart too. Dropped once a run has it, or once `until` has passed.
public struct OwnerAnswer: Codable, Sendable, Equatable {
    static let currentVersion = 1

    public let answered: [AnsweredOffer]
    /// The offer's deadline plus the late-accept grace (`CP_ACCEPT_LATE_GRACE_MS`).
    public let until: Date

    public init(answered: [AnsweredOffer], until: Date) {
        self.answered = answered
        self.until = until
    }

    private enum CodingKeys: String, CodingKey { case version, answered, until }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        answered = try c.decode([AnsweredOffer].self, forKey: .answered)
        until = try c.decode(Date.self, forKey: .until)
        guard answered.count <= AnsweredOffer.limit, answered.allSatisfy({ AnsweredOffer.actions.contains($0.action) })
        else { throw KeptFileError(description: "bad answered offers") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(answered, forKey: .answered)
        try c.encode(until, forKey: .until)
    }
}
