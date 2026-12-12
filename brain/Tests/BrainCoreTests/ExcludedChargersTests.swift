import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// Excluded chargers (0.3.6 spike): a per-account list of the saved location's chargers that a
/// join leaves out and Auto never accepts, set with `PUT /v1/settings`; the snapshot's
/// `excludedChargers` and `stations` (what ChargePoint queued), and `GET /v1/location/stations`
/// built from the last map read with no call of its own.
@Suite struct ExcludedChargersTests {
    static let rule = APIInput.excludedChargersRule

    // MARK: - The setting

    @Test func aSettingsFileWithoutTheKeyExcludesNothing() throws {
        let old = #"{"version":1,"watchOnly":false,"acceptMode":"rightAway"}"#
        let settings = try JSONDecoder().decode(BrainSettings.self, from: Data(old.utf8))
        #expect(settings.excludedChargers.isEmpty)
        var saved = BrainSettings(location: BrainActionsTests.location)
        saved.excludedChargers = [13_104_611]
        let again = try JSONDecoder().decode(BrainSettings.self, from: JSONEncoder().encode(saved))
        #expect(again.excludedChargers == [13_104_611])
    }

    @Test func excludedChargersAreSavedAndShown() async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await LocationTests.discover(client).first).id
            try await LocationTests.put(client, ["location": ["id": id], "excludedChargers": [102]]) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(json["excludedChargers"] as? [Int] == [102])
            }
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                let json = try response.jsonObject()
                #expect(json["excludedChargers"] as? [Int] == [102])
                let settings = try #require(json["settings"] as? [String: Any])
                #expect(settings["excludedChargers"] as? [Int] == [102])
            }
        }
        #expect(await h.runtime.runtime.settings.excludedChargers == [102])
        let restarted = try await h.runtime.restarted()
        await restarted.runtime.tick()
        #expect(await restarted.runtime.settings.excludedChargers == [102], "kept on disk")
        #expect(try await LocationTests.rows(h).first?.note == "Saved: location MG1, excluded chargers 102")
    }

    @Test func anEmptyListClearsThem() async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await LocationTests.discover(client).first).id
            try await LocationTests.put(client, ["location": ["id": id], "excludedChargers": [101]]) {
                #expect($0.status == .ok)
            }
            try await LocationTests.put(client, ["excludedChargers": [Int]()]) { #expect($0.status == .ok) }
        }
        #expect(await h.runtime.runtime.settings.excludedChargers.isEmpty)
        // Both saves are rows; on a slow runner they can share a second, so `.first` (newest by
        // time) was either one. The clearing save's own row is looked for, and waited on.
        #expect(try await Self.row(h, note: "Saved: no excluded chargers") != nil)
    }

    /// The settings row with `note`, once it is written (at most 5 s, polled).
    static func row(_ h: APIHarness, note: String) async throws -> RequestRow? {
        for _ in 0..<200 {
            if let row = try await LocationTests.rows(h).first(where: { $0.note == note }) { return row }
            try await Task.sleep(for: .milliseconds(25))
        }
        return nil
    }

    @Test func idsMustBeAtTheLocation() async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await LocationTests.put(client, ["excludedChargers": [101]]) { response in
                #expect(response.status == .conflict, "no location saved")
                let reply = try response.jsonObject()
                #expect(reply["error"] as? String == "unknown-charger")
            }
            let id = try #require(try await LocationTests.discover(client).first).id
            try await LocationTests.put(client, ["location": ["id": id]]) { #expect($0.status == .ok) }
            try await LocationTests.put(client, ["excludedChargers": [101, 201]]) { response in
                #expect(response.status == .conflict, "201 is the library's, not MG1's")
                let reply = try response.jsonObject()
                #expect(reply["error"] as? String == "unknown-charger")
            }
        }
        #expect(await h.runtime.runtime.settings.excludedChargers.isEmpty)
        let failed = try await LocationTests.rows(h).filter { $0.outcome == "failed" }
        #expect(failed.count == 2)
        #expect(failed.allSatisfy { $0.note == AccountRuntime.unknownChargerNote })
    }

    static let badLists: [String] = [
        #""101""#, "101", "null", "{}", #"["101"]"#, "[0]", "[-1]", "[1.5]", "[true]", "[101,101]",
        "[" + (1...(ExcludedChargersPolicy.maxCount + 1)).map(String.init).joined(separator: ",") + "]",
    ]

    @Test(arguments: badLists) func badListsAre400(_ list: String) async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                     body: ByteBuffer(string: #"{"excludedChargers":\#(list)}"#)) { response in
                #expect(response.status == .badRequest, "\(list)")
                let reply = try response.jsonObject()
                #expect(reply["error"] as? String == Self.rule)
            }
        }
        #expect(Self.refusal(#"{"excludedChargers":\#(list)}"#) == Self.rule, "the phone's body: \(list)")
    }

    @Test func thePhonesSettingsBodyCarriesThem() throws {
        let body = try SettingsRequest.decoded(from: Data(#"{"excludedChargers":[102,101]}"#.utf8))
        #expect(body.excludedChargers == [102, 101])
        let encoded = try BrainJSON.encoder(timeZone: .gmt).encode(body)
        #expect(String(decoding: encoded, as: UTF8.self) == #"{"excludedChargers":[102,101]}"#)
    }

    @Test func anotherLocationKeepsOnlyItsOwnChargers() async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let found = try await LocationTests.discover(client)
            try await LocationTests.put(client, ["location": ["id": found[0].id], "excludedChargers": [101]]) {
                #expect($0.status == .ok)
            }
            try await LocationTests.put(client, ["location": ["id": found[1].id]]) { response in
                #expect(response.status == .ok)
                let reply = try response.jsonObject()
                #expect(reply["excludedChargers"] as? [Int] == [])
            }
        }
        #expect(await h.runtime.runtime.settings.excludedChargers.isEmpty)
    }

    // MARK: - Join

    @Test func joinLeavesTheExcludedChargersOut() async throws {
        let h = try await Self.acting(excluded: [13_104_611])
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))

        let row = try await h.command(.join)

        #expect(row.outcome == "finished")
        let sent = try #require(h.stub.requests(.join).first?.request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["deviceIds"] as? [Int] == [16_235_001])
        let location = BrainActionsTests.location
        #expect(body["neLat"] as? Double == location.bounds.neLat, "the same map box")
        #expect(body["swLon"] as? Double == location.bounds.swLon)
    }

    @Test func joinRefusesWhenEveryChargerIsExcluded() async throws {
        let h = try await Self.acting(excluded: BrainActionsTests.location.deviceIds)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let before = h.stub.requests.count

        let row = try await h.command(.join)

        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.allExcluded)
        #expect(h.stub.requests.count == before, "no ChargePoint call at all")
    }

    // MARK: - Auto

    @Test func autoNeverAcceptsAnExcludedCharger() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.excludedChargers = [16_235_001]
        try await h.runtime.saveSettings(settings)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: 16_235_001)))

        await h.runFor(300)

        #expect(h.stub.count(.accept) == 0)
        #expect(h.stub.count(.leave) == 0, "never leaves")
        #expect(h.stub.actionRequests.map(\.kind) == [.join])
        #expect(try await h.autoRows().isEmpty)
        let charger = try #require(await h.runtime.spot?.offerCharger)
        let told = "Offer for \(charger) (excluded): not accepted"
        #expect(await h.runtime.snapshot().alert == told)
        #expect(h.logs.lines.filter { $0.contains("(excluded): not accepted") }.count == 1, "once per offer")
        #expect(await h.runtime.runRecord?.run.armed == true, "Auto stays on for the next offer")

        // The next offer, at a charger that is not excluded, is accepted.
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: 13_104_611)))
        await h.runFor(60)
        #expect(h.stub.count(.accept) == 1)
    }

    // MARK: - The snapshot's stations

    @Test func theSnapshotShowsWhatChargePointQueued() async throws {
        let h = try await RuntimeHarness.auto(auto: false)
        defer { h.cleanup() }
        var settings = await h.runtime.settings
        settings.excludedChargers = [13_104_611]
        try await h.runtime.saveSettings(settings)
        let waiting = #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"stations":\#(StubAutoBodies.stations)}}}"#
        h.stub.setDefault(.userStatus, .http(200, body: waiting))
        await h.runFor(60)

        let json = try await PhoneStub.snapshotObject(h)
        #expect(json["excludedChargers"] as? [Int] == [13_104_611])
        let stations = try #require(json["stations"] as? [String: Any])
        #expect(Set(stations.keys) == ["queued", "excludedQueued"])
        #expect(stations["queued"] as? Int == 2)
        #expect(stations["excludedQueued"] as? Int == 1, "ChargePoint queued the excluded one too")
    }

    @Test func stationsAreNullOutOfLine() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(ReadPolicy.mapEvery + 10)
        let json = try await PhoneStub.snapshotObject(h)
        #expect(json["stations"] is NSNull)
        #expect(json["excludedChargers"] as? [Int] == [])
    }

    // MARK: - GET /v1/location/stations

    /// MG1's two chargers with their ports: 101 a two-port unit (6.6 kW each), 102 one port.
    static let portsMap = #"{"map_data":{"stations":["#
        + #"{"device_id":101,"lat":37.4010,"lon":-122.0310,"name1":"MG1 Garage","name2":"MG MG1 P1","#
        + #""address1":"1 Main St","city":"Sunnyvale","state_name":"California","waitlist_allowed":true,"#
        + #""total_port_count":2,"max_power":{"unit":"kW","max":6.6},"#
        + #""ports":[{"outlet_number":2,"status_v2":"in_use","available_power":"6.6"},"#
        + #"{"outlet_number":1,"status_v2":"available","available_power":"6.6"}]},"#
        + #"{"device_id":102,"lat":37.4012,"lon":-122.0312,"name1":"MG1 Garage","name2":"MG MG1 P2","#
        + #""address1":"1 Main St","city":"Sunnyvale","state_name":"California","waitlist_allowed":true,"#
        + #""total_port_count":1,"max_power":{"unit":"kW","max":5.0},"#
        + #""ports":[{"outlet_number":1,"status_v2":"available","available_power":5}]},"#
        + #"{"device_id":201,"lat":37.4050,"lon":-122.0350,"name1":"Library","name2":"","#
        + #""address1":"5 Oak Ave","city":"Sunnyvale","state_name":"California","waitlist_allowed":false,"#
        + #""ports":[{"status_v2":"available"}]}]}}"#

    static let stationKeys: Set<String> = ["deviceId", "name", "level", "ports", "portPowerKw", "maxPowerKw",
                                           "twoPort", "excluded", "shared", "autoExcluded", "includedShared"]

    @Test func theStationsComeFromTheLastMapReadWithNoCallOfTheirOwn() async throws {
        let h = try await LocationTests.harness(stations: Self.portsMap)
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await LocationTests.discover(client).first).id
            try await LocationTests.put(client, ["location": ["id": id], "excludedChargers": [102]]) {
                #expect($0.status == .ok)
            }
            let calls = h.runtime.stub.count(.stations)
            try await client.execute(uri: "/v1/location/stations", method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(json["stations"] is NSNull, "nothing read for the saved site yet")
                #expect(json["checkedAt"] is NSNull)
            }
            let check = BrainCommand(requestId: UUID(), source: .dashboard, kind: .checkPlugs)
            #expect(try await h.runtime.runtime.acceptCommand(check))
            await h.runtime.runtime.runPlugCheck(check)
            #expect(h.runtime.stub.count(.stations) == calls + 1, "the owner's on-demand read")
            try await client.execute(uri: "/v1/location/stations", method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(Set(json.keys) == ["location", "checkedAt", "stations", "sharedCheckedAt", "sharedRead"])
                #expect((json["location"] as? [String: Any])?["name"] as? String == "MG1")
                #expect((json["checkedAt"] as? String)?.wholeMatch(of: isoWithOffset) != nil)
                let stations = try #require(json["stations"] as? [[String: Any]])
                #expect(stations.map { $0["deviceId"] as? Int } == [101, 102], "the saved site's only")
                for station in stations { #expect(Set(station.keys) == Self.stationKeys) }
                #expect(stations[0]["name"] as? String == "MG MG1 P1")
                #expect(stations[0]["level"] as? String == "P1")
                #expect(stations[0]["ports"] as? Int == 2)
                #expect(stations[0]["portPowerKw"] as? [Double] == [6.6, 6.6])
                #expect(stations[0]["maxPowerKw"] as? Double == 6.6)
                #expect(stations[0]["twoPort"] as? Bool == true)
                #expect(stations[0]["excluded"] as? Bool == false)
                #expect(stations[1]["ports"] as? Int == 1)
                #expect(stations[1]["portPowerKw"] as? [Double] == [5])
                #expect(stations[1]["twoPort"] as? Bool == false)
                #expect(stations[1]["excluded"] as? Bool == true)
                #expect(!response.text.contains("Main St") && !response.text.contains("37.40"),
                        "no address or coordinates")
            }
            #expect(h.runtime.stub.count(.stations) == calls + 1, "the route itself calls nothing")
        }
    }

    @Test func noLocationIs409() async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await client.execute(uri: "/v1/location/stations", method: .get, headers: authorized()) { response in
                #expect(response.status == .conflict)
                let reply = try response.jsonObject()
                #expect(reply["error"] as? String == BrainAPIPolicy.noLocation)
            }
            try await client.execute(uri: "/v1/location/stations", method: .get) { response in
                #expect(response.status == .unauthorized, "behind the bearer")
            }
        }
    }

    // MARK: - Helpers

    /// Signed in, watch-only off, the test location saved with `excluded` left out of joins.
    static func acting(excluded: [Int64]) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make()
        h.stub.confirmActions()
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        var settings = await h.runtime.settings
        settings.location = BrainActionsTests.location
        settings.excludedChargers = excluded
        try await h.runtime.saveSettings(settings)
        return h
    }

    /// The phone body's refusal, or nil when it decodes.
    static func refusal(_ json: String) -> String? {
        do {
            _ = try SettingsRequest.decoded(from: Data(json.utf8))
            return nil
        } catch let refused as WireBodyRefusal {
            return refused.message
        } catch {
            return "\(error)"
        }
    }
}
