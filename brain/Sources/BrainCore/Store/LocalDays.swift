import Foundation

/// Calendar days in the brain's configured time zone (the HA time zone), never UTC or the
/// process's zone. A day runs from local midnight to the next local midnight, so a DST day is
/// 23 or 25 hours long.
struct LocalDays: Sendable {
    private let calendar: Calendar

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    /// The local day containing `date`, as `yyyy-MM-dd` (the `day` column).
    func key(for date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return [(parts.year ?? 0, 4), (parts.month ?? 0, 2), (parts.day ?? 0, 2)]
            .map { value, width in
                let digits = String(value)
                return String(repeating: "0", count: max(0, width - digits.count)) + digits
            }
            .joined(separator: "-")
    }

    /// The first local time after `date` whose wall clock reads `hour`:00:00. On a DST day where
    /// that time does not exist, the first moment after the gap.
    func next(hour: Int, after date: Date) -> Date {
        let wanted = DateComponents(hour: hour, minute: 0, second: 0)
        return calendar.nextDate(after: date, matching: wanted, matchingPolicy: .nextTime)
            ?? bounds(for: date).end + TimeInterval(hour * 3600)
    }

    /// Local midnight starting the day that contains `date`, and the next local midnight.
    func bounds(for date: Date) -> (start: Date, end: Date) {
        guard let interval = calendar.dateInterval(of: .day, for: date) else {
            // Unreachable for a Gregorian calendar; fall back to a plain 24-hour day.
            let start = calendar.startOfDay(for: date)
            return (start, start + 86_400)
        }
        return (interval.start, interval.end)
    }
}
