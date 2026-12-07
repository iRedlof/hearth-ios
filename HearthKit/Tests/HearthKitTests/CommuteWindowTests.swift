import Foundation
import XCTest
@testable import HearthKit

/// Morning commute's When (Android `CommuteWindow.kt`): the window, its words, and the gate it puts
/// on the commute decision.
final class CommuteWindowTests: XCTestCase {
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return value
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        // December 2026: the 7th is a Monday, the 12th a Saturday.
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testDefaultsAreAndroidsWeekdayMorning() {
        let window = CommuteWindow()
        XCTAssertEqual(window.startMin, 8 * 60 + 45)
        XCTAssertEqual(window.endMin, 10 * 60)
        XCTAssertEqual(window.days, [2, 3, 4, 5, 6])
        XCTAssertEqual(commuteWhenText(window, locale: Locale(identifier: "en_US")), "Weekdays · 8:45–10:00")
    }

    func testInsideFromStartUpToButNotIncludingEndOnItsDaysOnly() {
        let window = CommuteWindow()
        XCTAssertFalse(commuteInWindow(date(7, 8, 44), window: window, calendar: calendar))
        XCTAssertTrue(commuteInWindow(date(7, 8, 45), window: window, calendar: calendar))
        XCTAssertTrue(commuteInWindow(date(7, 9, 59), window: window, calendar: calendar))
        XCTAssertFalse(commuteInWindow(date(7, 10, 0), window: window, calendar: calendar))
        XCTAssertFalse(commuteInWindow(date(12, 9, 0), window: window, calendar: calendar), "Saturday is not a commute day")
        let weekend = CommuteWindow(startMin: 9 * 60, endMin: 11 * 60, days: [1, 7])
        XCTAssertTrue(commuteInWindow(date(12, 9, 30), window: weekend, calendar: calendar))
    }

    func testSanitizeRestoresAWindowThatCannotWork() {
        XCTAssertEqual(commuteSanitize(CommuteWindow(startMin: 600, endMin: 540, days: [])),
                       CommuteWindow(startMin: 600, endMin: 660, days: COMMUTE_WEEKDAYS))
        XCTAssertEqual(commuteSanitize(CommuteWindow(startMin: -5, endMin: 9_999, days: [0, 9, 3])),
                       CommuteWindow(startMin: COMMUTE_DEFAULT_START_MIN, endMin: COMMUTE_DEFAULT_END_MIN, days: [3]))
    }

    func testDaysLabels() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(commuteDaysLabel(COMMUTE_WEEKDAYS, locale: english), "Weekdays")
        XCTAssertEqual(commuteDaysLabel(Set(1...7), locale: english), "Every day")
        XCTAssertEqual(commuteDaysLabel([1, 7], locale: english), "Weekends")
        XCTAssertEqual(commuteDaysLabel([1, 2, 4, 6], locale: english), "Mon, Wed, Fri, Sun", "Monday first")
        XCTAssertEqual(commuteClockText(13 * 60), "13:00")
        XCTAssertEqual(COMMUTE_TIME_CHOICES.first, 5 * 60)
        XCTAssertEqual(COMMUTE_TIME_CHOICES.last, 13 * 60)
    }

    func testOutsideTheWindowTheCommuteDoesNothing() {
        func decide(inWindow: Bool, signedOut: Bool) -> CommuteAction {
            commuteDecide(autojoinEnabled: true, checkBeforeLeaveEnabled: true, chargeNow: true, signinNeeded: true,
                          alreadyArmed: false, charging: false, signedOutOrExpired: signedOut,
                          lastArmDay: nil, lastNotifyDay: nil, today: 20261207, inWindow: inWindow)
        }
        XCTAssertEqual(decide(inWindow: true, signedOut: false), .armAuto)
        XCTAssertEqual(decide(inWindow: false, signedOut: false), .none)
        XCTAssertEqual(decide(inWindow: true, signedOut: true), .notifySignIn)
        XCTAssertEqual(decide(inWindow: false, signedOut: true), .none)
    }

    func testCommuteRowUsesAndroidsWordsAndThePlace() {
        XCTAssertEqual(commuteRowSubtitle(enabled: true, place: "Office"), "On · joins for you about 30 min from Office")
        XCTAssertEqual(commuteRowSubtitle(enabled: true), "On · joins for you about 30 min from work")
        XCTAssertEqual(commuteRowSubtitle(enabled: false, place: "Office"), "Off · join the waitlist yourself")
    }
}
