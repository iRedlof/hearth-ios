import Foundation

/// A trip requiring travel-day notification
public struct Trip: Sendable, Equatable {
    public let title: String
    public let startDate: Date
    public let notifyAt: Date

    public init(title: String, startDate: Date, notifyAt: Date) {
        self.title = title
        self.startDate = startDate
        self.notifyAt = notifyAt
    }
}

/// What Travel days takes for a trip, as its page says it.
public let travelTripDefinition = "A trip is an event of two days or more with a place, in the next 7 days."

extension LeaveByEvent {
    /// An event with a place that covers two calendar days or more and isn't declined or cancelled. One with times must also
    /// last 24 hours (a dinner past midnight is no trip) and not be marked free. For all-day events "free" says nothing: a
    /// calendar may set it by itself. Holidays and birthdays have no place.
    func isTrip(calendar: Calendar) -> Bool {
        guard !isDeclined, !isCancelled,
              isAllDay || (!isFree && endDate.timeIntervalSince(startDate) >= 24 * 3600),
              let location, !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        // An all-day event ends at 23:59:59 of its last day or at the next midnight; that midnight's day doesn't count.
        let lastMoment = max(startDate, endDate.addingTimeInterval(-1))
        return !calendar.isDate(startDate, inSameDayAs: lastMoment)
    }
}

/// Compute travel-day notifications for upcoming trips
///
/// Trips (`LeaveByEvent.isTrip`) starting within the next 7 days get a notification at 8 PM the day before.
///
/// - Parameters:
///   - events: Calendar events to check
///   - now: Current time (for filtering)
///   - calendar: Calendar instance with the desired timezone for days and for 8 PM
/// - Returns: Trips sorted by startDate ascending
public func travelTrips(
    events: [LeaveByEvent],
    now: Date,
    calendar: Calendar
) -> [Trip] {
    let sevenDaysFromNow = now.addingTimeInterval(7 * 24 * 3600)

    let trips = events.compactMap { event -> Trip? in
        guard event.isTrip(calendar: calendar) else {
            return nil
        }

        // Must start within next 7 days
        guard event.startDate > now && event.startDate <= sevenDaysFromNow else {
            return nil
        }

        // Compute notifyAt: 8 PM (20:00) on the day before startDate
        let dayBefore = calendar.date(byAdding: .day, value: -1, to: event.startDate)!
        guard let notifyAt = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: dayBefore) else {
            return nil
        }

        // Exclude if notifyAt is in the past
        guard notifyAt > now else {
            return nil
        }

        return Trip(
            title: event.title,
            startDate: event.startDate,
            notifyAt: notifyAt
        )
    }

    // Sort by startDate ascending
    return trips.sorted { $0.startDate < $1.startDate }
}
