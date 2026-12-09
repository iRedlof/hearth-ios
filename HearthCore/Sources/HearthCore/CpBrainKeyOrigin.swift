import Foundation

// In HearthCore (not HearthKit) because it is a wire contract with Hearth Brain: the brain writes
// this origin into the Live Activity content it pushes, and the iPhone's keys read it back.

/// What a brain-mode key carries in place of the phone's rendered origin: the Home Assistant
/// account the card was drawn for, the offer it showed (the snapshot's `target`), and whether that
/// brain could stop a charge (`capabilities.stop`, with its `stopTarget`; nil from a key drawn
/// before they were read).
public struct CpBrainKeyOrigin: Codable, Sendable, Equatable {
    public static let prefix = "hearth-brain-v1:"
    /// The longest origin read, as the phone's own origin.
    static let maximumBytes = 4_096

    public let scope: String
    public let target: HaBrainTarget?
    public let canStop: Bool?
    /// The session the card showed, for Stop (the snapshot's `stopTarget`).
    public let stopTarget: HaBrainStopTarget?

    public init(scope: String, target: HaBrainTarget?, canStop: Bool? = nil, stopTarget: HaBrainStopTarget? = nil) {
        self.scope = scope; self.target = target; self.canStop = canStop; self.stopTarget = stopTarget
    }

    /// Stop goes to this brain, for this session.
    public var stopIsLive: Bool { canStop == true && stopTarget != nil }

    /// Sorted keys: one origin is always one string, so content carrying it (the Live Activity's)
    /// compares equal from one read to the next. Readers parse it, so the order is not a format.
    public var encoded: String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return nil }
        let value = Self.prefix + String(decoding: data, as: UTF8.self)
        return value.utf8.count <= Self.maximumBytes ? value : nil
    }

    public static func decode(_ value: String) -> CpBrainKeyOrigin? {
        guard value.utf8.count <= maximumBytes, value.hasPrefix(prefix) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: Data(value.dropFirst(prefix.count).utf8))
    }
}
