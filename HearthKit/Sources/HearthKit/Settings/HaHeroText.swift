import Foundation

/// Formats the Home Assistant hero detail string for the connection status display.
/// - Parameters:
///   - host: The Home Assistant host URL (may be empty)
///   - deviceCount: Optional count of discovered devices
///   - widgetCount: Optional count of widgets configured
/// - Returns: A formatted detail string ("Not connected", bare host, or "N devices · M widgets")
public func haHeroDetail(host: String, deviceCount: Int?, widgetCount: Int?) -> String {
    let trimmed = host.trimmingCharacters(in: .whitespaces)

    // If no host, show "Not connected"
    if trimmed.isEmpty {
        return "Not connected"
    }

    // If we have counts, show them
    if let devices = deviceCount, let widgets = widgetCount {
        let deviceText = devices == 1 ? "device" : "devices"
        let widgetText = widgets == 1 ? "widget" : "widgets"
        return "\(devices) \(deviceText) · \(widgets) \(widgetText)"
    }

    // Otherwise, show just the host
    return trimmed
}

/// The Home Assistant page's fixed words (Android's, with iOS's own widget list).
public enum HaPageText {
    public static let product = "Home Assistant"
    public static let usedBy = "Used by Alarm, Thermostat, Lights, Car and the other home widgets."
    public static let lastReading = "They show their last reading until you sign in."
    public static let setUpNote = "Type its address, then sign in."
    public static let offlineNote = "Nothing to fix if you're away from home."
    public static let addressHelper = "The address you use for Home Assistant, at home or away"
    public static let searchCaption = "Only changes the address if you pick a result."
    public static let nothingFound = "No Home Assistant found on this Wi-Fi"
    public static let signInNeeded = "Needs sign-in · tap to sign in again"
    public static let loginRenews = "Home Assistant login · renews by itself"
    public static let accessToken = "Access token"
    public static let notSignedIn = "Not signed in"
}

/// The Sign-in row's subtitle, from the same status as the hero, so it can never say "renews by
/// itself" while the hero says "Needs sign-in".
public func haSignInRowSubtitle(status: HaConnectionStatus, usesLogin: Bool) -> String {
    switch status {
    case .needsSignIn: return HaPageText.signInNeeded
    case .notSetUp: return HaPageText.notSignedIn
    case .connected: return usesLogin ? HaPageText.loginRenews : HaPageText.accessToken
    }
}

/// "How Hearth talks to Our Home" (the home's name when known).
public func haSignInSheetSubtitle(homeName: String?) -> String {
    "How Hearth talks to " + (homeName ?? "Home Assistant")
}

/// Under Sign out: what it will do ("Pauses 5 widgets"); nil when nothing would pause.
public func haSignOutConsequence(pausesCount: Int) -> String? {
    guard pausesCount > 0 else { return nil }
    return "Pauses \(pausesCount) \(pausesCount == 1 ? "widget" : "widgets")"
}

/// A readings page's one freshness line: "Last check Tue, Oct 20 · 9:41 AM" (no year, no seconds).
public func readingsLastCheckLine(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
    var day = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone)
    day = day.weekday(.abbreviated).month(.abbreviated).day()
    let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone)
    return "Last check \(date.formatted(day)) · \(date.formatted(time))"
}

/// A reading row's notes folded into one dim line (Android's readings pages): "Last known · changed
/// 10:23 PM". The check time is left out when it is the page's own "Last check" (same minute), so
/// it is said once; a stamp from another day carries its date. Nil when there is nothing to say.
public func readingNoteLine(state: String?, unitMissing: Bool = false, checkedAt: Date?, changedAt: Date?,
                            pageCheck: Date?, failure: String? = nil, now: Date,
                            locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    func stamp(_ date: Date) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
        if calendar.isDate(date, inSameDayAs: now) { return time }
        var day = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, timeZone: timeZone)
        day = day.month(.abbreviated).day()
        return "\(date.formatted(day)), \(time)"
    }
    func sameMinute(_ a: Date, _ b: Date?) -> Bool {
        guard let b else { return false }
        return calendar.isDate(a, equalTo: b, toGranularity: .minute)
    }
    var parts: [String] = []
    if let state { parts.append(state) }
    if unitMissing { parts.append("Unit not reported") }
    if let checkedAt, !sameMinute(checkedAt, pageCheck) { parts.append("checked \(stamp(checkedAt))") }
    if let changedAt { parts.append("changed \(stamp(changedAt))") }
    if let failure { parts.append("check failed · \(failure)") }
    guard !parts.isEmpty else { return nil }
    let line = parts.joined(separator: " · ")
    return line.prefix(1).uppercased() + line.dropFirst()
}
