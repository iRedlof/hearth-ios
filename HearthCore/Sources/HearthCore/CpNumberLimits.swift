import Foundation

/// What a number from ChargePoint may be at all. A reply can hold any number, and Swift stops the whole
/// process on an integer overflow or an `Int(_:)` out of range, so each is checked where it is read: one
/// outside these is as good as missing.
public enum CpNumberLimits {
    /// The end of the year 9999, in epoch seconds.
    static let lastSecond: Int64 = 253_402_300_799
    /// No session lasts longer (366 days).
    static let longestSession: TimeInterval = 366 * 86_400

    /// Epoch seconds a date can be made of.
    public static func isEpoch(_ seconds: Double) -> Bool { seconds >= 0 && seconds <= Double(lastSecond) }

    /// A power, energy or distance.
    public static func reading(_ value: Double) -> Double? { value.magnitude < 1_000_000 ? value : nil }

    /// A session's length in seconds.
    public static func sessionLength(_ seconds: Double) -> Double? {
        seconds.magnitude <= longestSession ? seconds : nil
    }

    /// An offer's start and end (epoch milliseconds) from its start and length in seconds; 0: none.
    /// Nil when they are no times at all. A start sent in milliseconds is read as it always was: only
    /// what could overflow is refused.
    static func offerTimes(start: Int64, length: Int64) -> (startMs: Int64, untilMs: Int64)? {
        let times = 0...(lastSecond * 1000)
        guard times.contains(start), times.contains(length), times.contains(start + length) else { return nil }
        return (start * 1000, start > 0 && length > 0 ? (start + length) * 1000 : 0)
    }
}
