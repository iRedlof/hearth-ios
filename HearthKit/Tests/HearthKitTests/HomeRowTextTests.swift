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
        #expect(goodnightRowSubtitle(enabled: true, hours: "9 PM–5 AM") == "On · 9 PM–5 AM")
        #expect(goodnightRowSubtitle(enabled: false, hours: "9 PM–5 AM").hasPrefix("Off · "))
        #expect(routinesRowSubtitle(enabled: true, learned: 2) == "On · 2 learned")
        #expect(routinesRowSubtitle(enabled: true, learned: 0).hasPrefix("On · "))
        #expect(routinesRowSubtitle(enabled: false, learned: 3).hasPrefix("Off · "))
        #expect(leaveByRowSubtitle(enabled: false, minutes: 20) == "Off · checks the house before events")
        #expect(leaveByRowSubtitle(enabled: true, minutes: 20) == "On · 20 min before events")
        #expect(travelDaysRowSubtitle(enabled: false) == "Off · asks at 8 PM before a trip")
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
        #expect(cardStyleRowSummary(.default) == "Status colours · Normal")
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
