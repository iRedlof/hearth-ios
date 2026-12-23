import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// A reply with numbers no charge can have must not stop the brain, which serves every account.
@Suite struct BrainExtremeNumbersTests {
    typealias S = BrainStaleChargingSessionTests
    static let wild = ["-9223372036854775808", "9223372036854775807", "1e300", "-1e300", "\"-9223372036854775808\"", "\"1e300\""]

    @Test(arguments: wild) func aChargeWithThemGoesOn(_ number: String) async throws {
        let detail = S.Detail()
        let session = BrainLiveReadsTests.sessionId
        detail.set(.reply(200, #"{"error":{"code":\#(number)},"charging_status":{"session_id":\#(session)}}"#))
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await S.untilDetailReads(h, 1)
        detail.set(.reply(200, #"{"charging_status":{"session_id":\#(session),"power_kw":\#(number),"energy_kwh":\#(number),"#
            + #""session_time":\#(number),"miles_added":\#(number),"update_data":[{"power_kw":6,"timestamp":\#(number)},"#
            + #"{"power_kw":\#(number),"timestamp":1796749000}]}}"#))
        await S.untilDetailReads(h, 3)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.state.charging != nil && view.state.charging?.powerKw == nil)
        detail.set(.numbers(2))
        await S.untilDetailReads(h, 4)
        await h.runFor(10)
        #expect(try await S.lastLiveContent(h).kwh == 2, "the next good reply is shown")
    }

    @Test(arguments: wild) func anOfferWithThemGoesOn(_ number: String) async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        for (start, length) in [(number, "900"), ("1796750000", number), (number, number)] {
            h.stub.setDefault(.userStatus, .http(200, body:
                #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","token":"T","deviceId":16235001,"portNo":1,"#
                    + #""startTimeUTC":\#(start),"duration":\#(length)},"stations":\#(StubAutoBodies.stations)}}}"#))
            await h.runFor(90)
        }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(60)
        #expect(await h.runtime.phoneView(at: h.clock.now())?.display.sub.hasPrefix("By ") == true)
    }

    @Test(arguments: wild) func theMapsPowersAndCounts(_ number: String) throws {
        let body = #"{"total_port_count":\#(number),"max_power":{"max":\#(number)},"ports":[{"outlet_number":\#(number),"available_power":\#(number)}]}"#
        let station = try #require(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let ports = StationPorts.from(station)
        #expect(cpOfferPortNote(shared: true, otherPort: .inUse, portKw: ports.maxPowerKw)?.text.isEmpty != true)
        let detail = OfferDetail.from(#"{"response":{"PortQueueConfigMaxChargingTime":\#(number)}}"#)
        #expect(detail.maxChargingSeconds == nil)
    }
}
