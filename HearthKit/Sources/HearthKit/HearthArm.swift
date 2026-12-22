import Foundation

/// The last Arm Hearth sent by itself, not from a person's tap: when it left, and how its request ended.
/// It is written in the same locked step that looks for the person's command, so either the Arm sees their
/// Disarm and never leaves, or their Disarm sees the Arm and is sent after it (QA-206).
public struct HearthArm: Codable, Sendable, Equatable {
    /// How the request ended, not the panel. `unknown`: its reply was lost, so it may have arrived.
    public enum Ending: String, Codable, Sendable { case accepted, refused, unknown }

    public let id: String
    public let entityID: String
    public let sentAt: Date
    /// nil: on its way, or iOS ended Hearth meanwhile.
    public var ending: Ending?

    /// A request ends within its 10 s timeout. Nothing waits longer for one, so a run iOS ended holds nobody up.
    static let expires: TimeInterval = 10
    /// By then even an ending written late is there.
    static let surelyOver: TimeInterval = 15
    /// How long a lost Arm may still arm a panel that reads disarmed.
    static let lostFor: TimeInterval = 60

    /// Within so many seconds of leaving. false after a clock change that puts it in the future.
    private func within(_ seconds: TimeInterval, _ now: Date) -> Bool { (0..<seconds).contains(now.timeIntervalSince(sentAt)) }

    func onItsWay(now: Date) -> Bool { ending == nil && within(Self.expires, now) }
    func isLost(now: Date) -> Bool { ending == .unknown && within(Self.lostFor, now) }
    func isOver(now: Date) -> Bool { ending != nil || !within(Self.surelyOver, now) }
}
