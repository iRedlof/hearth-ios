import Foundation
import Testing
@testable import HearthKit

/// Every reading's time goes through `parseOffsetDateTime`, for each card a widget plans, so it can't make a formatter each time (QA-516).
@Suite("Home Assistant's times are read as before, without a new formatter each time")
struct OffsetDateTimeTests {
    private static let texts: [String?] = {
        let zones = ["Z", "+00:00", "-00:00", "-08:00", "+05:30", "+0530", "-0800", "+14:00", "-11:00", "+05", "", " ", "z", "+25:00"]
        let fractions = ["", ".", ".1", ".12", ".123", ".1234", ".12345", ".123456", ".1234567", ".12345678", ".123456789", ".000000", ".999999999", ",123"]
        let first = "2026-10-14T09:30:00"
        let others = [
            "2028-02-29T23:59:59", "2026-02-29T00:00:00", "2026-12-31T23:59:59", "2027-01-01T00:00:00", "1970-01-01T00:00:00",
            "2026-03-08T01:59:59", "2026-03-08T02:30:00", "2026-03-08T03:00:00", "2026-11-01T01:30:00", "2026-11-01T02:00:00",
            "2026-10-14T24:00:00", "2026-10-14T09:30:60", "2026-13-01T00:00:00", "2026-10-14 09:30:00", "2026-10-14t09:30:00", "2026-10-14T09:30", "20261014T093000",
        ]
        // Every fraction with a few zones, every zone with a few fractions, every other moment with a few of both.
        var whole: [String?] = fractions.flatMap { fraction in ["Z", "-08:00", "+0530", ""].map { first + fraction + $0 } }
        whole += zones.flatMap { zone in ["", ".12", ".123456"].map { first + $0 + zone } }
        whole += others.flatMap { moment in ["Z", ".123456+00:00", "-08:00"].map { moment + $0 } }
        return whole + [" 2026-10-14T09:30:00Z", "2026-10-14T09:30:00Z ", "2026-10-14T09:30:00Z later", "2026-10-14T09:30:00.123456+00:00 later", "2026-10-14",
                        "2026-10-14T", "T09:30:00Z", "٢٠٢٦-١٠-١٤T٠٩:٣٠:٠٠Z", "unknown", "unavailable", "none", "None", ".", "-", "Z", ".Z", " ", "", nil]
    }()
    /// The old way makes the formatters this suite is about, so each text is read that way only once.
    private static let expected = texts.map(before)

    /// As it was written until QA-516, a new formatter each time.
    private static func before(_ raw: String?) -> Date? {
        guard var str = raw, !str.isEmpty else { return nil }
        if let dot = str.firstIndex(of: ".") {
            let after = str.index(after: dot)
            if let tz = str[after...].firstIndex(where: { "+-Z".contains($0) }) {
                let frac = str[after..<tz]
                if frac.count > 3 { str.replaceSubrange(after..<tz, with: String(frac.prefix(3))) }
            }
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: str) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: str)
    }

    @Test("The same date, or none, for every text, whatever was read before it")
    func sameDates() {
        let all = Array(Self.texts.indices), dates = all.filter { Self.expected[$0] != nil }, none = all.filter { Self.expected[$0] == nil }
        #expect(dates.count > 20 && none.count > 20)
        let mixed = all.map { $0 % 2 == 0 ? none[$0 / 2 % none.count] : dates[$0 / 2 % dates.count] }
        for order in [all, all.reversed(), none + dates, mixed] {
            for i in order { #expect(parseOffsetDateTime(Self.texts[i]) == Self.expected[i], "\(Self.texts[i] ?? "nil")") }
        }
        #expect(parseOffsetDateTime("2026-10-14T09:30:00-07:00") == Date(timeIntervalSince1970: 1_791_995_400))
        #expect(parseOffsetDateTime("2026-10-14T16:30:00.250000+00:00") == Date(timeIntervalSince1970: 1_791_995_400.25))
    }

    @Test("Many readers at once each get their own date")
    func manyAtOnce() async {
        let wrong = await withTaskGroup(of: Int.self) { group in
            for reader in 0..<16 {
                group.addTask {
                    (0..<200).count { step in
                        let i = (step + reader * 37) % Self.texts.count
                        return parseOffsetDateTime(Self.texts[i]) != Self.expected[i]
                    }
                }
            }
            return await group.reduce(0, +)
        }
        #expect(wrong == 0)
    }

    @Test("The two formatters are made once, and only read with behind their lock")
    func noFormatter() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/HearthKit/CarParsing.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(source.range(of: "static let formatters = OSAllocatedUnfairLock("))
        let end = try #require(source.range(of: "}())", range: start.upperBound..<source.endIndex))
        #expect(source[start.lowerBound..<end.upperBound].components(separatedBy: "DateFormatter()").count == 3)
        #expect(source.components(separatedBy: "DateFormatter()").count == 3, "none anywhere else in the file")
        // No run can show reliably that the lock is needed, so a removed one is noticed here.
        #expect(source.components(separatedBy: "Once.formatters").count == 2)
        #expect(source.contains("return Once.formatters.withLockUnchecked { "))
    }
}
