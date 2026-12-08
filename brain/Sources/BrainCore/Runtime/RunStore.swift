import Foundation
import HearthCore

/// The run the brain owns, in `/data/run.json` (0600, kept in backups): the shared engine's
/// `CpRun` in its wire form (`cpRunToWire`, as the iPhone keeps it), plus who started it.
/// No file means no run. A damaged, unreadable or newer file also means no run, so Auto is off
/// (`BrainRuntime.loadSettingsAndRun`): the next read shows the waitlist as seen, and nothing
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

    public init(run: CpRun, startedAt: Date, source: String, device: String?) {
        runWire = cpRunToWire(run)
        self.startedAt = startedAt
        self.source = source
        self.device = device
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
        return nil
    }

    private enum CodingKeys: String, CodingKey { case version, runWire, startedAt, source, device }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        runWire = try c.decode(String.self, forKey: .runWire)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        source = try c.decode(String.self, forKey: .source)
        device = try c.decodeIfPresent(String.self, forKey: .device)
        if let problem { throw KeptFileError(description: problem) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(runWire, forKey: .runWire)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(source, forKey: .source)
        try c.encodeExplicitly(device, forKey: .device)
    }
}

/// A run the brain refused to save (it would read back as damaged).
public struct RunRecordInvalid: Error, Equatable, Sendable {
    public let reason: String
}

/// Settings and the run are not loaded until the brain boots (after the clock is synchronized):
/// a change before then would overwrite the saved files from the in-memory defaults.
public struct BrainStarting: Error, Equatable, Sendable, CustomStringConvertible {
    public var description: String { "The brain is starting; try again shortly" }
}
