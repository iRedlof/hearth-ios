import Foundation

/// The words on Home's rows, as Android says them: a row's subtitle gives useful detail and leaves
/// the state to its pill, and every Every day row reads "<On/Off> · <detail>".
public enum HomeRowText {
    public static let separator = " · "
    public static let haNotSetUp = "Needed by most widgets"
    public static let cpNotSetUp = "Only for the ChargePoint widget"
    public static let signedIn = "Signed in"
    public static let paused = "Paused"
    public static let needsHomeAssistant = "Needs Home Assistant"
    public static let notificationsOff = "Notifications off · Turn on"
    public static let pausedCard = "Paused · sign in"
    public static let justNow = "just now"
    static let on = "On"
    static let off = "Off"
    static let goodnightDetail = "close, lights off, lock, arm"
    static let routinesDetail = "shows what you repeat"
    static let leaveByDetail = "reminds you before events"
    static let travelDetail = "reminds you at 8 PM before a trip"
    static let safetyDetail = "when a close, lock or arm fails"
    /// More names than this in the paused line fold into "and N more", so the banner stays short.
    static let pausedNamesShown = 4
}

/// "2 min ago", "3 h ago", "just now": how long ago `since` was.
public func homeAgoText(since: Date, now: Date) -> String {
    let minutes = Int(max(0, now.timeIntervalSince(since)) / 60)
    if minutes < 1 { return HomeRowText.justNow }
    if minutes < 60 { return "\(minutes) min ago" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours) h ago" }
    let days = hours / 24
    return days == 1 ? "1 day ago" : "\(days) days ago"
}

/// The Home Assistant row's subtitle: the home's name and how fresh its data is when connected,
/// since when the widgets are paused when sign-in is needed, and what it is for when not set up.
public func haConnectionSubtitle(_ status: HaConnectionStatus, homeName: String?, lastContact: Date?,
                                 pausedSince: Date?, now: Date, locale: Locale = .current) -> String {
    switch status {
    case .notSetUp:
        return HomeRowText.haNotSetUp
    case .needsSignIn:
        guard let pausedSince else { return HomeRowText.paused }
        return "Paused since \(HearthTimeFormatter.shortTime(pausedSince, locale: locale))"
    case .connected:
        let name = homeName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [name?.isEmpty == false ? name : nil,
                     lastContact.map { "updated \(homeAgoText(since: $0, now: now))" }].compactMap { $0 }
        return parts.isEmpty ? HomeRowText.signedIn : parts.joined(separator: HomeRowText.separator)
    }
}

/// The ChargePoint row's subtitle: the site and its free plugs when connected ("Office · 8 of 43
/// plugs free"), what it is for when not set up. Sign-in needed keeps its words (the pill agrees).
public func cpConnectionSubtitle(_ status: CpConnectionStatus, site: String?, plugsFree: String?) -> String {
    switch status {
    case .notSetUp:
        return HomeRowText.cpNotSetUp
    case .needsSignIn:
        return status.label
    case .connected:
        let site = site?.trimmingCharacters(in: .whitespacesAndNewlines)
        let plugs = plugsFree.map(cpPlugsPhrase)
        let parts = [site?.isEmpty == false ? site : nil, plugs].compactMap { $0 }
        return parts.isEmpty ? HomeRowText.signedIn : parts.joined(separator: HomeRowText.separator)
    }
}

/// "8 of 43 free" → "8 of 43 plugs free".
func cpPlugsPhrase(_ plugsFree: String) -> String {
    let suffix = " free"
    guard plugsFree.hasSuffix(suffix), !plugsFree.contains("plug") else { return plugsFree }
    return String(plugsFree.dropLast(suffix.count)) + " plugs free"
}

private func onOff(_ enabled: Bool, _ detail: String) -> String {
    (enabled ? HomeRowText.on : HomeRowText.off) + HomeRowText.separator + detail
}

/// "On · from Shortcuts, 9 PM–5 AM" (its hours) / "Off · close, lights off, lock, arm".
public func goodnightRowSubtitle(enabled: Bool, hours: String) -> String {
    enabled ? onOff(true, "from Shortcuts, " + hours) : onOff(false, HomeRowText.goodnightDetail)
}

/// "On · 2 learned" / "On · shows what you repeat" / "Off · shows what you repeat".
public func routinesRowSubtitle(enabled: Bool, learned: Int) -> String {
    enabled && learned > 0 ? onOff(true, "\(learned) learned") : onOff(enabled, HomeRowText.routinesDetail)
}

/// "On · 20 min before events" / "Off · reminds you before events".
public func leaveByRowSubtitle(enabled: Bool, minutes: Int) -> String {
    enabled ? onOff(true, "\(minutes) min before events") : onOff(false, HomeRowText.leaveByDetail)
}

/// "<On/Off> · reminds you at 8 PM before a trip".
public func travelDaysRowSubtitle(enabled: Bool) -> String {
    onOff(enabled, HomeRowText.travelDetail)
}

/// Safety alerts: the amber "Notifications off · Turn on" when they are on but cannot be delivered.
public func safetyAlertsRowSubtitle(enabled: Bool, notificationsAllowed: Bool) -> (text: String, warn: Bool) {
    if enabled && !notificationsAllowed { return (HomeRowText.notificationsOff, true) }
    return (onOff(enabled, HomeRowText.safetyDetail), false)
}

/// Goodnight is on and an alarm is chosen, but iOS doesn't let Hearth show notifications; nil: nothing to say.
public func goodnightNotificationsLine(enabled: Bool, hasAlarm: Bool, notificationsAllowed: Bool) -> String? {
    enabled && hasAlarm && !notificationsAllowed ? "Notifications are off, so Hearth can't tell you if Goodnight stops or the alarm didn't arm." : nil
}

/// The placed widgets that read Home Assistant (all but ChargePoint), in the order the banner
/// names them: the house first, as Android lists them.
public func haWidgetKinds(_ kinds: [HomeWidgetKind]) -> [HomeWidgetKind] {
    let order: [HomeWidgetKind] = [.alarm, .thermostat, .lights, .car, .quick, .favourites, .activity, .battery]
    return order.filter(kinds.contains)
}

/// The short name a widget kind has in a list of kinds ("Quick", not "Quick actions").
public func homeWidgetShortName(_ kind: HomeWidgetKind) -> String {
    kind == .quick ? "Quick" : kind.displayName
}

/// "Alarm, Thermostat, Lights and Car are paused", by kind, at most four names then "N more".
public func pausedWidgetsLine(_ kinds: [HomeWidgetKind]) -> String? {
    let names = haWidgetKinds(kinds).map(homeWidgetShortName)
    guard !names.isEmpty else { return nil }
    let shown = HomeRowText.pausedNamesShown
    let listed: String
    if names.count == 1 {
        listed = names[0]
    } else if names.count <= shown {
        listed = names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    } else {
        listed = names.prefix(shown).joined(separator: ", ") + " and \(names.count - shown) more"
    }
    return listed + (names.count == 1 ? " is paused" : " are paused")
}

/// "5 widgets paused" / "1 widget paused".
public func pausedWidgetCount(_ count: Int) -> String {
    "\(count) \(count == 1 ? "widget" : "widgets") paused"
}

/// Card style's row: "<background> · <text size>", with "no small print" when it is off. iOS has
/// no corner setting, so where Android says "Glass · Round · Normal" iOS says "By state · Normal".
public func cardStyleRowSummary(_ style: CardStyle) -> String {
    let parts = [style.background.label, style.textSize.label, style.smallPrint ? nil : "no small print"]
    return parts.compactMap { $0 }.joined(separator: HomeRowText.separator)
}

/// Morning commute, state first, in Android's words (`cpCommuteRowText`): "On · joins for you about
/// 30 min from Office" / "Off · join the waitlist yourself". The 30 minutes are Home Assistant's
/// commute sensor's; `place` is the ChargePoint place's name.
public func commuteRowSubtitle(enabled: Bool, place: String? = nil) -> String {
    let work = place.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "work"
    return enabled ? "On · joins for you about \(COMMUTE_JOIN_MINUTES) min from \(work)" : "Off · join the waitlist yourself"
}

/// How far from work Home Assistant's `binary_sensor.commute_charge_now` turns on (its template's ETA).
public let COMMUTE_JOIN_MINUTES = 30
/// How far from work `binary_sensor.commute_signin_needed` turns on.
public let COMMUTE_SIGN_IN_MINUTES = 45

/// The ChargePoint Alerts row: how many are on in each part of a charge, "2 every charge · 3 while Auto runs".
public func cpAlertsRowSubtitle(_ prefs: CpAlertPrefs) -> String {
    let everyCharge = [prefs.offer, prefs.move].filter { $0 }.count
    let whileAuto = [prefs.accepted, prefs.snoozed, prefs.second].filter { $0 }.count
    if everyCharge + whileAuto == 0 { return "All off" }
    return "\(everyCharge) every charge · \(whileAuto) while Auto runs"
}

/// The ChargePoint Place row: the place and its street, so it is recognisable ("Office · 100 Example Street").
public func cpPlaceRowSubtitle(name: String, address: String) -> String {
    let street = address.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    return street.isEmpty ? name : name + " · " + street
}

/// "1 h 39 m" / "45 m": how long the ChargePoint sign-in is good for, for the hero.
public func cpSignInLeftText(minutesLeft: Int) -> String {
    let minutes = max(0, minutesLeft)
    return minutes < 60 ? "\(minutes) m" : "\(minutes / 60) h \(minutes % 60) m"
}

/// A calendar feature's master row (Leave-by, Travel days): off until the calendar can be read,
/// and saying it will ask, then "<On/Off> · <detail>".
public func calendarRowSubtitle(enabled: Bool, canRead: Bool, onDetail: String, offDetail: String) -> String {
    guard canRead else { return "Off · needs calendar access, asks when you turn it on" }
    return enabled ? "On · " + onDetail : "Off · " + offDetail
}

/// Home Assistant cannot be reached: the same words as the Home Assistant page's Offline hero,
/// "Can't reach home.example.com · last updated 7:12 AM".
public func haOfflineSubtitle(host: String, lastContact: Date?, locale: Locale = .current) -> String {
    let reach = "Can't reach " + (host.isEmpty ? "Home Assistant" : host)
    guard let lastContact else { return reach }
    return reach + HomeRowText.separator + "last updated " + HearthTimeFormatter.shortTime(lastContact, locale: locale)
}

/// Whether a failed check means Home Assistant could not be reached (not that it refused or failed).
public func haUnreachable(_ error: Error) -> Bool {
    error is URLError
}
