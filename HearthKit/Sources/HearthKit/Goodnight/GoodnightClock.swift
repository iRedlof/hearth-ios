import Foundation

/// A Goodnight run's age (F-61b), from when iOS started the action: the earliest time Hearth can see.
/// It counts on a continuous clock, which runs while iOS has the process paused, and on the wall
/// clock; either one past a limit, or a wall clock moved back, blocks the send.
public struct GoodnightClock: Sendable {
    /// The first step starts within this long, or none does.
    public static let startLimit: TimeInterval = 120
    /// Nothing is sent after this.
    public static let runLimit: TimeInterval = 300

    public let startedAt: Date
    private let start: ContinuousClock.Instant
    private let read: @Sendable () -> (Date, ContinuousClock.Instant)

    public init(now: @escaping @Sendable () -> (Date, ContinuousClock.Instant) = { (Date(), ContinuousClock().now) }) {
        read = now
        (startedAt, start) = now()
    }

    public var now: Date { read().0 }

    /// The larger of the two clocks' ages.
    public var age: TimeInterval { max(ages.wall, ages.continuous) }

    public func within(_ limit: TimeInterval) -> Bool {
        let ages = ages
        return ages.wall >= -widgetDispatchSkewTolerance && max(ages.wall, ages.continuous) <= limit
    }

    /// One step's own clock, from now: sent at most 15 s from here and 5 s after its read (F-61).
    func step() -> WidgetDispatchClock {
        let (date, instant) = read()
        return WidgetDispatchClock(tap: date, now: read, start: instant)
    }

    private var ages: (wall: TimeInterval, continuous: TimeInterval) {
        let (date, instant) = read()
        let elapsed = start.duration(to: instant).components
        return (date.timeIntervalSince(startedAt), Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }
}
