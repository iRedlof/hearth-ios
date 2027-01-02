import Foundation
import Testing
@testable import HearthKit

@Suite("Home row words (settings-home convergence)")
struct HomeRowTextTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let locale = Locale(identifier: "en_US")

    @Test("ago text: just now, minutes, hours, days")
    func agoText() {
        #expect(homeAgoText(since: now.addingTimeInterval(-20), now: now) == "just now")
        #expect(homeAgoText(since: now.addingTimeInterval(-120), now: now) == "2 min ago")
        #expect(homeAgoText(since: now.addingTimeInterval(-3 * 3600), now: now) == "3 h ago")
        #expect(homeAgoText(since: now.addingTimeInterval(-26 * 3600), now: now) == "1 day ago")
        #expect(homeAgoText(since: now.addingTimeInterval(60), now: now) == "just now")
    }

    @Test("Home Assistant row never repeats its pill")
    func haSubtitle() {
        #expect(haConnectionSubtitle(.notSetUp, homeName: nil, lastContact: nil, pausedSince: nil, now: now)
                == "Needed by most widgets")
        #expect(haConnectionSubtitle(.connected, homeName: "Our Home", lastContact: now.addingTimeInterval(-120),
                                     pausedSince: nil, now: now) == "Our Home · updated 2 min ago")
        #expect(haConnectionSubtitle(.connected, homeName: " ", lastContact: nil, pausedSince: nil, now: now)
                == "Signed in")
        #expect(haConnectionSubtitle(.needsSignIn, homeName: "Our Home", lastContact: nil, pausedSince: nil, now: now)
                == "Paused")
        let since = haConnectionSubtitle(.needsSignIn, homeName: nil, lastContact: nil, pausedSince: now,
                                         now: now, locale: locale)
        #expect(since.hasPrefix("Paused since "))
        #expect(!since.contains("Needs sign-in"))
    }

    @Test("ChargePoint row: site and free plugs")
    func cpSubtitle() {
        #expect(cpConnectionSubtitle(.connected, site: "Office", plugsFree: "8 of 43 free") == "Office · 8 of 43 plugs free")
        #expect(cpConnectionSubtitle(.connected, site: "Office", plugsFree: nil) == "Office")
        #expect(cpConnectionSubtitle(.connected, site: nil, plugsFree: nil) == "Signed in")
        #expect(cpConnectionSubtitle(.notSetUp, site: nil, plugsFree: nil) == "Only for the ChargePoint widget")
        #expect(cpConnectionSubtitle(.needsSignIn, site: "Office", plugsFree: nil) == "Needs sign-in")
    }

    @Test("Every day rows read <On/Off> · <detail>")
    func everyDay() {
        #expect(goodnightRowSubtitle(enabled: true, hours: "9 PM–5 AM") == "On · from Shortcuts, 9 PM–5 AM")
        #expect(goodnightRowSubtitle(enabled: false, hours: "9 PM–5 AM").hasPrefix("Off · "))
        #expect(routinesRowSubtitle(enabled: true, learned: 2) == "On · 2 learned")
        #expect(routinesRowSubtitle(enabled: true, learned: 0) == "On · shows what you repeat")
        #expect(routinesRowSubtitle(enabled: false, learned: 3).hasPrefix("Off · "))
        #expect(leaveByRowSubtitle(enabled: false, minutes: 20) == "Off · reminds you before events")
        #expect(leaveByRowSubtitle(enabled: true, minutes: 20) == "On · 20 min before events")
        #expect(travelDaysRowSubtitle(enabled: false) == "Off · reminds you at 8 PM before a trip")
    }

    @Test("Safety alerts warn in amber when notifications are off")
    func safety() {
        let warning = safetyAlertsRowSubtitle(enabled: true, notificationsAllowed: false)
        #expect(warning.text == "Notifications off · Turn on")
        #expect(warning.warn)
        let fine = safetyAlertsRowSubtitle(enabled: true, notificationsAllowed: true)
        #expect(fine.text.hasPrefix("On · ") && !fine.warn)
        #expect(!safetyAlertsRowSubtitle(enabled: false, notificationsAllowed: false).warn)
    }

    @Test("paused line names kinds, house first, short")
    func pausedLine() {
        #expect(pausedWidgetsLine([.chargePoint]) == nil)
        #expect(pausedWidgetsLine([.car]) == "Car is paused")
        #expect(pausedWidgetsLine([.car, .alarm, .thermostat, .lights, .chargePoint])
                == "Alarm, Thermostat, Lights and Car are paused")
        #expect(pausedWidgetsLine([.car, .alarm, .thermostat, .quick, .lights, .favourites, .activity, .battery])
                == "Alarm, Thermostat, Lights, Car and 4 more are paused")
        #expect(pausedWidgetCount(5) == "5 widgets paused")
        #expect(pausedWidgetCount(1) == "1 widget paused")
    }

    @Test("Card style row: style and size")
    func cardStyle() {
        #expect(cardStyleRowSummary(.default) == "By state · Normal")
        let plum = CardStyle(background: .colour(.plum), textSize: .larger, smallPrint: false)
        #expect(cardStyleRowSummary(plum) == "Plum · Larger · no small print")
    }
}

@Suite("Home Assistant page words")
struct HaPageTextTests {
    @Test("the Sign-in row follows the hero's status")
    func signInRow() {
        #expect(haSignInRowSubtitle(status: .needsSignIn, usesLogin: true) == "Needs sign-in · tap to sign in again")
        #expect(!haSignInRowSubtitle(status: .needsSignIn, usesLogin: true).contains("renews"))
        #expect(haSignInRowSubtitle(status: .connected, usesLogin: true) == "Home Assistant login · renews by itself")
        #expect(haSignInRowSubtitle(status: .connected, usesLogin: false) == "Access token")
        #expect(haSignInRowSubtitle(status: .notSetUp, usesLogin: false) == "Not signed in")
    }

    @Test("sign-in sheet subtitle and sign-out consequence")
    func sheet() {
        #expect(haSignInSheetSubtitle(homeName: "Our Home") == "How Hearth talks to Our Home")
        #expect(haSignInSheetSubtitle(homeName: nil) == "How Hearth talks to Home Assistant")
        #expect(haSignOutConsequence(pausesCount: 5) == "Pauses 5 widgets")
        #expect(haSignOutConsequence(pausesCount: 1) == "Pauses 1 widget")
        #expect(haSignOutConsequence(pausesCount: 0) == nil)
    }
}

@Suite("Settings words for ChargePoint and the calendar sheets")
struct CpRowTextTests {
    @Test("offline Home Assistant row matches the page's Offline hero")
    func offline() {
        #expect(haOfflineSubtitle(host: "home.example.com", lastContact: nil) == "Can't reach home.example.com")
        #expect(haOfflineSubtitle(host: "home.example.com", lastContact: Date(timeIntervalSince1970: 0),
                                  locale: Locale(identifier: "en_US")).hasPrefix("Can't reach home.example.com · last updated "))
        #expect(haUnreachable(URLError(.cannotConnectToHost)))
        #expect(!haUnreachable(HaError("Home Assistant replied 500", code: 500)))
    }

    @Test("ChargePoint rows")
    func cpRows() {
        #expect(cpAlertsRowSubtitle(CpAlertPrefs()) == "2 every charge · 3 while Auto runs")
        #expect(cpAlertsRowSubtitle(CpAlertPrefs(offer: false, accepted: false, snoozed: false, second: false, move: false)) == "All off")
        #expect(cpPlaceRowSubtitle(name: "Office", address: "100 Example Street, Example city, WA") == "Office · 100 Example Street")
        #expect(cpPlaceRowSubtitle(name: "Office", address: "") == "Office")
        #expect(cpSignInLeftText(minutesLeft: 99) == "1 h 39 m")
        #expect(cpSignInLeftText(minutesLeft: 45) == "45 m")
        #expect(commuteRowSubtitle(enabled: false) == "Off · join the waitlist yourself")
        #expect(commuteRowSubtitle(enabled: true).hasPrefix("On · "))
    }

    @Test("calendar rows stay off and say they will ask until the calendar can be read")
    func calendarRows() {
        #expect(calendarRowSubtitle(enabled: true, canRead: false, onDetail: "x", offDetail: "y")
                == "Off · needs calendar access, asks when you turn it on")
        #expect(calendarRowSubtitle(enabled: true, canRead: true, onDetail: "20 min before events", offDetail: "y")
                == "On · 20 min before events")
        #expect(calendarRowSubtitle(enabled: false, canRead: true, onDetail: "x", offDetail: "reminds you")
                == "Off · reminds you")
    }
}

@Suite("Widget page words")
struct WidgetPageWordsTests {
    @Test("picked names fit one line, else 'and N more'")
    func names() {
        #expect(pickedNamesSummary([]) == "None")
        #expect(pickedNamesSummary(["Kitchen", "Porch"]) == "Kitchen, Porch")
        #expect(pickedNamesSummary(["Garage door", "Main door", "Deck door", "Pantry door"]) == "Garage door, Main door and 2 more")
        #expect(pickedNamesSummary(["A very long single name that is long"]) == "A very long single name that is long")
    }

    @Test("Goodnight row on a widget page")
    func goodnight() {
        #expect(widgetGoodnightSubtitle(enabled: true, hours: "9 PM–5 AM", keepOn: nil) == "On · 9 PM–5 AM · starts from Shortcuts")
        #expect(widgetGoodnightSubtitle(enabled: true, hours: "x", keepOn: ["Porch"]) == "On · keeps Porch on at night")
        #expect(widgetGoodnightSubtitle(enabled: false, hours: "x", keepOn: nil) == "Off · starts from Shortcuts")
    }

    @Test("equal tire pressures read as one value")
    func tires() {
        func car(_ tires: [Int]) -> Car {
            Car(name: "Stargate", battery: nil, range: nil, unit: "mi", chargeState: nil, plugged: false,
                chargerKw: nil, fullAt: nil, limit: nil, locked: nil, open: [], tireWarning: false, sentry: false,
                place: nil, inside: nil, tempUnit: "°F", awake: nil, since: nil, tires: tires, pressureUnit: "psi")
        }
        #expect(beaconTireSummary(car([42, 42, 42, 42])) == "42 psi")
        #expect(beaconTireSummary(car([41, 42, 42, 42])) == "41\u{2013}42 psi")
    }
}

@Suite("Readings pages")
struct ReadingsWordsTests {
    @Test("one Last check line, no year or seconds")
    func lastCheck() {
        let date = Date(timeIntervalSince1970: 1_792_481_460) // 2026-10-20 07:31 UTC
        let line = readingsLastCheckLine(date, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
        #expect(line.hasPrefix("Last check Tue, Oct 20"))
        #expect(line.hasSuffix("AM"))
        #expect(!line.contains("2026"))
    }
}
