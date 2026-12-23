import Foundation

/// The last command a person gave a device from Hearth: a card, a widget or a control. Their newer
/// command wins (F-61b): Goodnight, and an Arm's retry, send that device nothing more. Hearth's own
/// sends never write one.
public struct PersonCommand: Codable, Sendable, Equatable {
    /// `AlarmAction`, `LockAction` or `DoorAction`.
    public let action: String
    /// When it was tapped.
    public let at: Date

    static let keptFor: TimeInterval = 24 * 3600
}

extension [String: PersonCommand] {
    func adding(_ action: String, to entityID: String, at now: Date) -> Self {
        filter { now.timeIntervalSince($0.value.at) < PersonCommand.keptFor }
            .merging([entityID: PersonCommand(action: action, at: now)]) { _, new in new }
    }
}
