import Foundation
import XCTest
@testable import HearthKit

/// Readings pages: a row's Last known / checked / changed notes folded into one dim line, the check
/// time said once when it is the page's own "Last check".
final class ReadingNoteLineTests: XCTestCase {
    private let zone = TimeZone(identifier: "America/Los_Angeles")!
    private let english = Locale(identifier: "en_US")

    private func at(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private func line(state: String?, checked: Date?, changed: Date?, page: Date?, failure: String? = nil,
                      unitMissing: Bool = false) -> String? {
        readingNoteLine(state: state, unitMissing: unitMissing, checkedAt: checked, changedAt: changed, pageCheck: page,
                        failure: failure, now: at(6, 23, 0), locale: english, timeZone: zone)?
            // The formatter puts a narrow no-break space before AM/PM.
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    func testThePageCheckIsNotRepeatedOnEachRow() {
        let check = at(6, 22, 28)
        XCTAssertEqual(line(state: "Last known", checked: check, changed: at(6, 22, 23), page: check),
                       "Last known · changed 10:23 PM")
        XCTAssertNil(line(state: nil, checked: check, changed: nil, page: check), "a current reading needs no line")
    }

    func testOtherTimesAreKeptAndOlderDaysCarryTheirDate() {
        XCTAssertEqual(line(state: nil, checked: at(6, 21, 0), changed: at(4, 9, 5), page: at(6, 22, 28)),
                       "Checked 9:00 PM · changed Dec 4, 9:05 AM")
        XCTAssertEqual(line(state: "Unavailable", checked: nil, changed: nil, page: nil, failure: "Can't reach Home Assistant",
                            unitMissing: true),
                       "Unavailable · Unit not reported · check failed · Can't reach Home Assistant")
    }
}
