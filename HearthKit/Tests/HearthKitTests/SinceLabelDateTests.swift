import Foundation
import Testing
@testable import HearthKit

/// "since Oct 3" is written for every reading on every card a widget plans, so it can't make a formatter each time (QA-516).
@Suite("A date in \"since Oct 3\" reads as before, without a formatter of its own")
struct SinceLabelDateTests {
    private static let day: TimeInterval = 86_400
    /// 2026-11-27 12:00:00 UTC.
    private static let noon = Date(timeIntervalSince1970: 1_795_780_800)
    /// Other orders of day and month, other digits and other calendars too, also ones a person picks apart from the region.
    private static let locales = ["en_US", "en_GB", "en_US@hours=h23", "de_DE", "fr_FR", "ja_JP", "ko_KR", "ru_RU", "he_IL", "hi_IN",
                                  "ar_EG", "ar_SA", "fa_IR", "th_TH", "en_US@calendar=buddhist", "en_US@calendar=hebrew", "en_US@calendar=chinese",
                                  "en_US@calendar=japanese", "en_US@calendar=islamic-umalqura", "en_US@numbers=arab"]
    private static let zones = ["America/Los_Angeles", "Pacific/Kiritimati"]

    /// As it was written until QA-516, a new formatter each time.
    private func before(_ date: Date, _ zone: TimeZone, _ locale: Locale) -> String {
        let format = DateFormatter()
        format.locale = locale
        format.timeZone = zone
        format.dateFormat = "MMM d"
        return "since " + format.string(from: date)
    }

    @Test("The same words at every age over six days, in every region and time zone", arguments: locales, zones)
    func sameWords(_ locale: String, _ zone: String) throws {
        let locale = Locale(identifier: locale), zone = try #require(TimeZone(identifier: zone))
        // 474 days: in the Chinese leap month of 2025. 1005 days: in the Hebrew leap month of 2024.
        for age in ([7, 9, 27, 59, 180, 270, 330, 400, 474, 1005] as [Double]).map({ $0 * Self.day }) {
            let changed = Self.noon.addingTimeInterval(-age)
            #expect(sinceLabel(changed, now: Self.noon, zone: zone, locale: locale) == before(changed, zone, locale), "\(age / Self.day) days")
        }
    }

    @Test("Up to six days it says the weekday, from the seventh the date")
    func sixDays() throws {
        let utc = try #require(TimeZone(identifier: "UTC")), us = Locale(identifier: "en_US")
        func said(_ seconds: TimeInterval) -> String? { sinceLabel(Self.noon.addingTimeInterval(-seconds), now: Self.noon, zone: utc, locale: us) }
        #expect(said(6 * Self.day) == "since Sat 12:00 PM")
        #expect(said(6.5 * Self.day) == "since Sat 12:00 AM", "the first moment of the sixth day")
        #expect(said(6.5 * Self.day + 1) == "since Nov 20")
        #expect(said(7 * Self.day) == "since Nov 20")
    }

    @Test("Another language, region, clock or time zone changes the text at once")
    func followsTheSettings() throws {
        let utc = try #require(TimeZone(identifier: "UTC")), east = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        func said(_ age: TimeInterval, _ locale: String, _ zone: TimeZone) -> String? {
            sinceLabel(Self.noon.addingTimeInterval(-age), now: Self.noon, zone: zone, locale: Locale(identifier: locale))
        }
        for _ in 0..<2 {        // back and forth: nothing is kept from the one before
            #expect(said(9 * Self.day, "en_US", utc) == "since Nov 18")
            #expect(said(9 * Self.day, "de_DE", utc) == "since Nov. 18")
            #expect(said(9 * Self.day, "en_US", east) == "since Nov 19")
            #expect(said(2 * Self.day, "en_US", utc) == "since Wed 12:00 PM")
            #expect(said(2 * Self.day, "en_US@hours=h23", utc) == "since Wed 12:00")
        }
    }

    @Test("No formatter is made where the Alarm card's lines are written")
    func noFormatter() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HearthKit/AlarmView.swift")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("DateFormatter()"))
    }
}
