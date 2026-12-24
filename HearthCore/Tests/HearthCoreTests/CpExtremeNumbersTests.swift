import Foundation
import Testing
@testable import HearthCore

/// Any number may come in a reply, and one that overflows stops the whole process: on Hearth Brain, for
/// every account. Each of these stopped it, or could have.
@Suite struct CpExtremeNumbersTests {
    static let wild = ["9223372036854775807", "-9223372036854775808", "9223372036854775808", "1e300", "-1e300", "1e19",
                       "\"9223372036854775807\"", "\"-9223372036854775808\"", "\"1e300\"", "\"\(String(repeating: "9", count: 5000))\""]

    static func offer(_ start: String, _ length: String) -> String {
        #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","token":"T","deviceId":7,"portNo":1,"#
            + #""startTimeUTC":\#(start),"duration":\#(length)},"stations":[{"deviceId":7,"name":"MG - 29 P3"}]}}}"#
    }

    @Test(arguments: wild) func anOffersTimes(_ number: String) throws {
        for body in [Self.offer(number, "900"), Self.offer("1796750000", number), Self.offer(number, number)] {
            guard case let .inLine(_, _, _, offer?, _) = cpWaitlistFrom(body, nil) else {
                Issue.record("the offer is still read"); return
            }
            #expect(offer.untilMs == 0 && offer.startMs >= 0, "no time is made of it")
            #expect(throws: (any Error).self) { try cpOwnedObservation(statusJson: body) }
        }
        guard case let .inLine(_, _, _, offer?, _) = cpWaitlistFrom(Self.offer("1796750000", "900"), nil) else {
            Issue.record("a real offer"); return
        }
        #expect(offer.startMs == 1_796_750_000_000 && offer.untilMs == 1_796_750_900_000)
    }

    /// Every form 0.3.41 took for an offer's start and length is still taken, with the same result: seconds,
    /// milliseconds (read as they are), as numbers or text. The limits refuse only what could overflow.
    @Test(arguments: [("1796750000", "900", Int64(1_796_750_000_000), Int64(1_796_750_900_000)),
                      ("\"1796750000\"", "\"900\"", 1_796_750_000_000, 1_796_750_900_000),
                      ("1796750000000", "1800", 1_796_750_000_000_000, 1_796_750_001_800_000),
                      ("\"1796750000000\"", "\"1800\"", 1_796_750_000_000_000, 1_796_750_001_800_000),
                      ("1796750000000", "1800000", 1_796_750_000_000_000, 1_796_751_800_000_000)])
    func theFormsAlwaysTakenAreStillTaken(start: String, length: String, startMs: Int64, untilMs: Int64) throws {
        let body = Self.offer(start, length)
        guard case let .inLine(_, _, _, offer?, _) = cpWaitlistFrom(body, nil) else {
            Issue.record("the offer is read")
            return
        }
        #expect(offer.startMs == startMs && offer.untilMs == untilMs)
        let seen = try cpOwnedObservation(statusJson: body).identity
        #expect(seen.startMs == startMs && seen.deadlineMs == untilMs)
    }

    /// The same for a session's numbers, as numbers or text.
    @Test(arguments: ["", "\""]) func aSessionsNumbersAsTextAreStillTaken(quote: String) throws {
        func value(_ number: String) -> String { quote + number + quote }
        let charging = try #require(cpChargingFrom(#"{"charging_status":{"session_id":\#(value("5")),"session_time":\#(value("5025999")),"#
            + #""power_kw":\#(value("6.6")),"energy_kwh":\#(value("10.81")),"miles_added":\#(value("37.9"))}}"#))
        #expect(charging.sessionId == 5 && charging.seconds == 5025 && charging.minutes == 83)
        #expect(charging.powerKw == 6.6 && charging.energyKwh == 10.81 && charging.miles == 37.9)
    }

    @Test(arguments: wild) func aSessionsNumbers(_ number: String) throws {
        for key in ["session_time", "charging_time", "power_kw", "energy_kwh", "miles_added"] {
            let charging = try #require(cpChargingFrom(#"{"charging_status":{"session_id":5,"\#(key)":\#(number)}}"#))
            #expect(charging.seconds == nil && charging.minutes == nil && charging.powerKw == nil
                && charging.energyKwh == nil && charging.miles == nil, "\(key)")
        }
        _ = cpWaitlistFrom(#"{"user_status":{"charging":{"sessionId":\#(number),"state":"in_use"}}}"#, nil)
    }

    @Test func realNumbersAreReadAsBefore() throws {
        let charging = try #require(cpChargingFrom(
            #"{"charging_status":{"session_id":5,"session_time":"5025999","power_kw":6.6,"energy_kwh":10.81,"miles_added":37.9}}"#))
        #expect(charging.seconds == 5025 && charging.minutes == 83)
        #expect(charging.powerKw == 6.6 && charging.energyKwh == 10.81 && charging.miles == 37.9)
    }

    @Test func powerIsWordedWhateverItIs() {
        #expect(cpKwText(6.6) == "6.6" && cpKwText(6) == "6" && cpKwText(0) == "0" && cpKwText(3.26) == "3.3")
        for kw in [1e300, -1e300, Double.greatestFiniteMagnitude, .infinity, .nan] { #expect(!cpKwText(kw).isEmpty) }
    }
}
