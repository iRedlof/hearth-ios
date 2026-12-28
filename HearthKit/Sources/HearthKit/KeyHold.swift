import Foundation

/// Placeholder for the tests: nothing is held yet.
public struct KeyHold: Codable, Sendable, Equatable {
    static let holds: TimeInterval = 180, holdsAfterTap: TimeInterval = 30, redraws: [TimeInterval] = [2, 10, 30, 60, 120]
    public func holds(at date: Date) -> Bool { false }
}

extension HaStateStore {
    @discardableResult public func noteAlarmKeys(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date = .now) throws -> KeyHold? { nil }
}

public func alarmWidgetCards(_ first: AlarmSnapshot, _ context: HaStoreSnapshot, hold: KeyHold? = nil, now: Date,
                             handedOver: Date? = nil) -> [(at: Date, card: AlarmSnapshot)] { [(now, first)] }
