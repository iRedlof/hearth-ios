import Foundation

// Morning commute's "When" (ported from Android `CommuteWindow.kt`): the mornings and the time
// window Hearth acts in. Drive time is Home Assistant's: its commute sensors already say when the
// car is about 30 / 45 minutes from work, so there are no drive-time pickers and no Maps key here.

/// Minutes after midnight (Android's defaults: 8:45 to 10:00).
public let COMMUTE_DEFAULT_START_MIN = 8 * 60 + 45
public let COMMUTE_DEFAULT_END_MIN = 10 * 60
/// `Calendar` weekdays (1 = Sunday … 7 = Saturday): Monday to Friday.
public let COMMUTE_WEEKDAYS: Set<Int> = [2, 3, 4, 5, 6]
/// The pickers' times: every 15 minutes, 5:00 to 13:00 (Android `COMMUTE_TIME_CHOICES`).
public let COMMUTE_TIME_CHOICES: [Int] = Array(stride(from: 5 * 60, through: 13 * 60, by: 15))

/// Morning commute's window, kept on the phone.
public struct CommuteWindow: Sendable, Equatable {
    public var startMin: Int
    public var endMin: Int
    public var days: Set<Int>

    public init(startMin: Int = COMMUTE_DEFAULT_START_MIN, endMin: Int = COMMUTE_DEFAULT_END_MIN,
                days: Set<Int> = COMMUTE_WEEKDAYS) {
        self.startMin = startMin; self.endMin = endMin; self.days = days
    }
}

/// Anything stored that can't work goes back to its default: end after start, at least one day
/// (Android `commuteSanitize`).
public func commuteSanitize(_ window: CommuteWindow) -> CommuteWindow {
    let defaults = CommuteWindow()
    let start = (0..<(24 * 60)).contains(window.startMin) ? window.startMin : defaults.startMin
    let end: Int
    if (1...(24 * 60)).contains(window.endMin), window.endMin > start {
        end = window.endMin
    } else {
        end = defaults.endMin > start ? defaults.endMin : min(start + 60, 24 * 60)
    }
    let days = window.days.filter { (1...7).contains($0) }
    return CommuteWindow(startMin: start, endMin: end, days: days.isEmpty ? defaults.days : days)
}

/// Whether `date` is inside the window: one of its days, from Starts up to (not including) Ends,
/// in the calendar's time zone (never UTC).
public func commuteInWindow(_ date: Date, window: CommuteWindow, calendar: Calendar = .current) -> Bool {
    let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
    guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute,
          window.days.contains(weekday) else { return false }
    let minutes = hour * 60 + minute
    return minutes >= window.startMin && minutes < window.endMin
}

/// "8:45", "13:00", "24:00" (Android `commuteClockText`).
public func commuteClockText(_ minutes: Int) -> String {
    if minutes >= 24 * 60 { return "24:00" }
    return String(format: "%d:%02d", minutes / 60, minutes % 60)
}

/// "Weekdays", "Every day", "Weekends", else "Mon, Wed, Fri" in the week's order from Monday.
public func commuteDaysLabel(_ days: Set<Int>, locale: Locale = .current) -> String {
    if days == COMMUTE_WEEKDAYS { return "Weekdays" }
    if days == Set(1...7) { return "Every day" }
    if days == [1, 7] { return "Weekends" }
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    let symbols = calendar.shortWeekdaySymbols
    return commuteWeekOrder.filter(days.contains).map { symbols[$0 - 1] }.joined(separator: ", ")
}

/// Monday first, as Android's `DayOfWeek` (Calendar weekday numbers).
public let commuteWeekOrder: [Int] = [2, 3, 4, 5, 6, 7, 1]

/// "Weekdays · 8:45–10:00".
public func commuteWhenText(_ window: CommuteWindow, locale: Locale = .current) -> String {
    "\(commuteDaysLabel(window.days, locale: locale)) · \(commuteClockText(window.startMin))–\(commuteClockText(window.endMin))"
}

/// Morning commute's drive-time line: iOS reads Home Assistant's commute sensors (built on its
/// travel-time sensor), so there is no drive-time picker and no Google Maps key.
public let commuteDriveTimeNote = "Drive time comes from Home Assistant's travel-time sensor: "
    + "Hearth joins when you're about \(COMMUTE_JOIN_MINUTES) min away and asks you to sign in at about \(COMMUTE_SIGN_IN_MINUTES) min."
