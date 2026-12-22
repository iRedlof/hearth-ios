import Foundation

/// The last Arm Hearth sent by itself, not from a person's tap: when it left, and how its request ended.
/// It is written in the same locked step that looks for the person's command, so either the Arm sees their
/// Disarm and never leaves, or their Disarm sees the Arm and is sent after it (QA-206).
public struct HearthArm: Codable, Sendable, Equatable {
    /// How the request ended, not the panel. `unknown`: its reply was lost, so it may have arrived.
    public enum Ending: String, Codable, Sendable { case accepted, refused, unknown }

    public let id: String
    public let entityID: String
    /// The state it asks for: `armed_night` or `armed_home`.
    public let target: String
    public let sentAt: Date
    /// nil: on its way, or iOS ended Hearth meanwhile.
    public var ending: Ending?

    /// A request ends within its 10 s timeout. Nothing waits longer for one, so a run iOS ended holds nobody up.
    static let expires: TimeInterval = 10
    /// How long it may still arm a panel that reads disarmed: on its way, its reply lost, or taken by Home
    /// Assistant and not shown by the panel yet.
    static let mayLandFor: TimeInterval = 60

    /// Within so many seconds of leaving. false after a clock change that puts it in the future.
    private func within(_ seconds: TimeInterval, _ now: Date) -> Bool { (0..<seconds).contains(now.timeIntervalSince(sentAt)) }

    func onItsWay(now: Date) -> Bool { ending == nil && within(Self.expires, now) }
    func mayLand(now: Date) -> Bool { ending != .refused && within(Self.mayLandFor, now) }
}
