import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// Location discovery (`GET /v1/locations`, ChargePoint's public station map, no session) and the
/// settings API (`PUT /v1/settings`): only an offered location is ever saved, watch-only is never
/// changed here, and every change is a request row.
@Suite struct LocationTests {
    // MARK: - Fixtures

    /// Two sites: MG1 (two chargers, one site code) and a library known only by its address.
    static let nearby = #"{"map_data":{"stations":["#
        + #"{"device_id":101,"lat":37.4010,"lon":-122.0310,"name1":"MG1 Garage","name2":"MG MG1 P1","#
        + #""address1":"1 Main St","city":"Sunnyvale","state_name":"California","waitlist_allowed":true,"#
        + #""ports":[{"status_v2":"available"}]},"#
        + #"{"device_id":102,"lat":37.4012,"lon":-122.0312,"name1":"MG1 Garage","name2":"MG MG1 P2","#
        + #""address1":"1 Main St","city":"Sunnyvale","state_name":"California","waitlist_allowed":true,"#
        + #""ports":[{"status_v2":"in_use"}]},"#
        + #"{"device_id":201,"lat":37.4050,"lon":-122.0350,"name1":"Library","name2":"","#
        + #""address1":"5 Oak Ave","city":"Sunnyvale","state_name":"California","waitlist_allowed":false,"#
        + #""ports":[{"status_v2":"available"}]}]}}"#
    static let empty = #"{"map_data":{"stations":[]}}"#
    static let query = "/v1/locations?lat=37.4&lon=-122.03"

    static func harness(saved: CpCredentials? = StubAccount.credentials, stations: String = nearby,
                        keptFiles: KeptFileOps? = nil) async throws -> APIHarness {
        let stub = StubChargePoint()
        stub.setDefault(.stations, .http(200, body: stations))
        return try await APIHarness.make(saved: saved, stub: stub, keptFiles: keptFiles)
    }

    /// One offered location as the API sends it.
    struct Offered: Decodable, Sendable, Equatable {
        let id: String
        let name: String
        let address: String
        let chargers: Int
        let deviceIds: [Int64]
        let bounds: CpBounds
    }

    private struct Offers: Decodable { let locations: [Offered] }

    static let offeredKeys: Set<String> = ["id", "name", "address", "chargers", "deviceIds", "bounds"]
    static let boundsKeys: Set<String> = ["swLat", "swLon", "neLat", "neLon"]

    /// The offered locations in a reply, after checking each has exactly the documented keys.
    static func offered(_ response: TestResponse) throws -> [Offered] {
        let raw = try #require(try response.jsonObject()["locations"] as? [[String: Any]])
        for location in raw {
            #expect(Set(location.keys) == offeredKeys)
            #expect(Set(try #require(location["bounds"] as? [String: Any]).keys) == boundsKeys)
        }
        return try JSONDecoder().decode(Offers.self, from: Data(response.text.utf8)).locations
    }

    /// Searches near the fixtures and returns the offered locations.
    static func discover(_ client: any TestClientProtocol) async throws -> [Offered] {
        try await client.execute(uri: query, method: .get, headers: authorized()) { response in
            #expect(response.status == .ok)
            return try offered(response)
        }
    }

    static func put(_ client: any TestClientProtocol, _ body: [String: Any],
                    _ check: @escaping @Sendable (TestResponse) throws -> Void) async throws {
        try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                 body: jsonBody(body)) { response in try check(response) }
    }

    static func rows(_ h: APIHarness) async throws -> [RequestRow] {
        try await h.runtime.store.requests(filter: "all", limit: 50).filter { $0.command == StoreVocabulary.saveSettings }
    }

    // MARK: - Discovery

    /// Nearby sites come back from the public map, grouped as the iPhone groups them, with no
    /// session: no credentials are saved and the brain has not booted.
    @Test func nearbySitesComeBack() async throws {
        let h = try await Self.harness(saved: nil)
        defer { h.cleanup() }
        let found = try await h.test { client in try await Self.discover(client) }

        #expect(found.count == 2)
        let mg1 = try #require(found.first)
        #expect(mg1.name == "MG1")
        #expect(mg1.address == "1 Main St, Sunnyvale, California")
        #expect(mg1.chargers == 2)
        #expect(mg1.deviceIds == [101, 102])
        #expect(mg1.id.wholeMatch(of: #/loc-[0-9a-f]{16}/#) != nil)
        #expect(abs(mg1.bounds.swLat - (37.4010 - 0.0004)) < 1e-9)
        #expect(abs(mg1.bounds.neLon - (-122.0310 + 0.0004)) < 1e-9)
        #expect(found[1].name == "5 Oak Ave")
        #expect(found[1].chargers == 1)

        // One public-map call over cpBounds(lat:lon:), with no cookie and no session.
        let sent = h.runtime.stub.requests(.stations)
        #expect(sent.count == 1)
        let request = try #require(sent.first?.request)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        let expected = try cpPublicStationsRequest(cpBounds(lat: 37.4, lon: -122.03))
        #expect(request.url == expected.url)
        #expect(try jsonValue(request.httpBody) == jsonValue(expected.httpBody))
        #expect(h.runtime.stub.count(.login) == 0)

        // Recorded as a map-host call event.
        let calls = try h.runtime.events(kind: "call")
        #expect(calls.count == 1)
        #expect(calls.first?.contains("public stations") == true)
        #expect(calls.first?.contains("map") == true)
    }

    /// Signed in, the search still sends no cookie (ruling R25: the iPhone's own public read
    /// carries none), and a cookie the reply sets never reaches the session's jar.
    @Test func aSearchWhileSignedInSendsNoCookieAndKeepsNone() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let before = await h.runtime.runtime.session
        #expect(before.isLive, "signed in")
        h.runtime.stub.setDefault(.stations, .http(200, body: Self.nearby, headers: [
            "Set-Cookie": "datadome=public-map-SECRET; Max-Age=31536000; Domain=.chargepoint.com, "
                + "coulomb_sess=public-SECRET; Path=/",
        ]))
        let found = try await h.test { client in try await Self.discover(client) }
        #expect(found.count == 2)
        #expect(h.runtime.stub.requests(.stations).allSatisfy { $0.cookie == nil })
        #expect(await h.runtime.runtime.session == before)
    }

    /// A 401 from the public map is not a signed-out refusal (that call has no session): it
    /// counts as an error in the day's call stats, and starts no sign-in.
    @Test func aPublicMap401IsAnErrorNotASignedOutRefusal() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let logins = h.runtime.stub.count(.login)
        let base = try await h.runtime.store.callStats(day: h.runtime.clock.now())
        h.runtime.stub.setDefault(.stations, .http(401, body: "{}"))
        try await h.test { client in
            try await client.execute(uri: Self.query, method: .get, headers: authorized()) {
                #expect($0.status == .badGateway)
            }
        }
        let stats = try await h.runtime.store.callStats(day: h.runtime.clock.now())
        #expect(stats.calls == base.calls + 1)
        #expect(stats.refusedSignedOut == base.refusedSignedOut)
        #expect(stats.errors == base.errors + 1)
        #expect(h.runtime.stub.count(.login) == logins)
    }

    /// The same site gets the same id on every search (it names the content).
    @Test func idsAreStableAcrossSearches() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        let (first, second) = try await h.test { client in
            (try await Self.discover(client), try await Self.discover(client))
        }
        #expect(first.map(\.id) == second.map(\.id))
        #expect(Set(first.map(\.id)).count == 2)
    }

    /// ChargePoint's own reply for an area with no stations (captured live near the owner's home,
    /// 2026-12-09: 15 bytes, `map_data` with no `stations` key at all), and an explicit empty list.
    static let emptyAreas = [#"{"map_data":{}}"#, empty]

    @Test(arguments: emptyAreas) func anEmptyAreaGivesNoLocations(_ reply: String) async throws {
        let h = try await Self.harness(stations: reply)
        defer { h.cleanup() }
        try await h.test { client in
            try await client.execute(uri: Self.query, method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                #expect(response.text == #"{"locations":[]}"#)
            }
        }
    }

    static let badQueries = [
        "", "?lat=37.4", "?lon=-122", "?lat=&lon=-122", "?lat=abc&lon=-122", "?lat=91&lon=0", "?lat=-90.5&lon=0",
        "?lat=0&lon=180.01", "?lat=0&lon=-181", "?lat=nan&lon=0", "?lat=0&lon=inf", "?lat=1e2&lon=0",
        "?lat=0x10&lon=0", "?lat=+1&lon=0", "?lat=1.&lon=0", "?lat=.5&lon=0", "?lat=1&lat=2&lon=0",
        "?lat=1&lon=2&lon=3", "?lat=37.4000000000000000001&lon=0", "?lat=%2037.4&lon=0", "?lat=37,4&lon=0",
    ]

    /// Every malformed or out-of-range point is a 400 that names the rule, never the value, and
    /// reaches no ChargePoint host.
    @Test(arguments: badQueries) func latAndLonAreValidated(_ query: String) async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        try await h.test { client in
            try await client.execute(uri: "/v1/locations" + query, method: .get, headers: authorized()) { response in
                #expect(response.status == .badRequest, "\(query)")
                let message = try #require(try response.jsonObject()["error"] as? String)
                #expect(message.contains("lat") || message.contains("lon"))
                for value in ["abc", "nan", "inf", "0x10", "1e2", "37,4"] { #expect(!message.contains(value)) }
            }
        }
        #expect(h.runtime.stub.requests.isEmpty)
    }

    /// Home Assistant's zone coordinates carry full double precision (14 to 17 decimals).
    static let edgePoints = ["?lat=90&lon=180", "?lat=-90&lon=-180", "?lat=0&lon=0", "?lat=-33.86785&lon=151.20732",
                             "?lat=37.39616725999289&lon=-122.07576702638931",
                             "?lat=0.12345678901234567&lon=-0.12345678901234567"]

    @Test(arguments: edgePoints) func pointsAtTheLimitsAreSearched(_ query: String) async throws {
        let h = try await Self.harness(stations: Self.empty)
        defer { h.cleanup() }
        try await h.test { client in
            try await client.execute(uri: "/v1/locations" + query, method: .get, headers: authorized()) { response in
                #expect(response.status == .ok, "\(query)")
            }
        }
        #expect(h.runtime.stub.count(.stations) == 1)
    }

    static let failures: [StubChargePoint.Reply] = [
        .http(500, body: "{}"), .http(401, body: "{}"), .http(302, body: "", headers: ["Location": "https://x.invalid"]),
        .http(403, body: StubBodies.dataDomeBlock), .offline(.timedOut), .offline(.notConnectedToInternet),
        .http(200, body: "not json"), .http(200, body: "{}"), .http(200, body: #"{"map_data":{"error":"x"}}"#),
        .http(200, body: #"{"map_data":{"stations":[{"device_id":0,"lat":1,"lon":1}]}}"#),
    ]

    /// Anything but a station list is 502 "chargepoint unavailable": no raw code, no ChargePoint
    /// text. The call is still recorded (DataDome as blocked).
    @Test(arguments: failures) func aChargePointFailureIs502(_ reply: StubChargePoint.Reply) async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        h.runtime.stub.setDefault(.stations, reply)
        try await h.test { client in
            try await client.execute(uri: Self.query, method: .get, headers: authorized()) { response in
                #expect(response.status == .badGateway)
                #expect(response.text == #"{"error":"chargepoint unavailable"}"#)
            }
        }
        let recorded = try h.runtime.events(kind: "call").count + h.runtime.events(kind: "callBlocked").count
        #expect(recorded == 1)
        if case .http(403, _, _) = reply { #expect(try h.runtime.events(kind: "callBlocked").count == 1) }
    }

    /// ChargePoint's data is checked too: a site whose stations spread wider than the searched
    /// area (plus the iPhone's pad) is never offered, so a join can never name an area larger
    /// than `cpBounds` gives.
    @Test func aSiteWiderThanTheSearchIsNeverOffered() async throws {
        let wide = #"{"map_data":{"stations":["#
            + #"{"device_id":301,"lat":37.40,"lon":-122.03,"name1":"MG7","name2":"","address1":"7 Far Rd"},"#
            + #"{"device_id":302,"lat":37.43,"lon":-122.03,"name1":"MG7","name2":"","address1":"7 Far Rd"},"#
            + #"{"device_id":401,"lat":37.40,"lon":-122.03,"name1":"","name2":"","address1":"9 Near Rd"}]}}"#
        let h = try await Self.harness(stations: wide)
        defer { h.cleanup() }
        let found = try await h.test { client in try await Self.discover(client) }
        #expect(found.map(\.name) == ["9 Near Rd"])
        for location in found {
            #expect(location.bounds.neLat - location.bounds.swLat <= LocationPolicy.maxBoundsSpan)
            #expect(location.bounds.neLon - location.bounds.swLon <= LocationPolicy.maxBoundsSpan)
        }
    }

    @Test func locationLimitsRefuseBadShapes() {
        let good = CpLocation(name: "MG1", address: "1 Main St", deviceIds: [1, 2],
                              bounds: CpBounds(swLat: 37.0, swLon: -122.01, neLat: 37.01, neLon: -122.0))
        #expect(LocationPolicy.problem(good) == nil)
        func with(name: String = "MG1", ids: [Int64] = [1, 2], bounds: CpBounds = good.bounds) -> CpLocation {
            CpLocation(name: name, address: "1 Main St", deviceIds: ids, bounds: bounds)
        }
        let bad: [CpLocation] = [
            with(ids: []), with(ids: [0]), with(ids: [-5]), with(ids: [2, 1]), with(ids: [1, 1]),
            with(ids: Array(1...Int64(LocationPolicy.maxChargers + 1))),
            with(name: ""), with(name: String(repeating: "x", count: LocationPolicy.maxTextLength + 1)),
            with(bounds: CpBounds(swLat: 37.0, swLon: -122.0, neLat: 37.1, neLon: -121.99)),
            with(bounds: CpBounds(swLat: 37.0, swLon: -122.0, neLat: 37.01, neLon: -121.9)),
            with(bounds: CpBounds(swLat: 37.01, swLon: -122.0, neLat: 37.0, neLon: -121.99)),
            with(bounds: CpBounds(swLat: .nan, swLon: -122.0, neLat: 37.0, neLon: -121.99)),
            with(bounds: CpBounds(swLat: 37.0, swLon: -.infinity, neLat: 37.01, neLon: -121.99)),
            with(bounds: CpBounds(swLat: 95.0, swLon: -122.0, neLat: 95.01, neLon: -121.99)),
            with(bounds: CpBounds(swLat: 0, swLon: 190.0, neLat: 0.01, neLon: 190.01)),
        ]
        for location in bad { #expect(LocationPolicy.problem(location) != nil, "\(location)") }
    }

    /// One search at a time and at most `maxSearches` a minute: the public map is ChargePoint's,
    /// and DataDome watches it.
    @Test func searchesAreRateLimited() async throws {
        let h = try await Self.harness(stations: Self.empty)
        defer { h.cleanup() }
        try await h.test { client in
            for _ in 0..<LocationPolicy.maxSearches {
                try await client.execute(uri: Self.query, method: .get, headers: authorized()) { response in
                    #expect(response.status == .ok)
                }
            }
            try await client.execute(uri: Self.query, method: .get, headers: authorized()) { response in
                #expect(response.status == .tooManyRequests)
                #expect(response.text == #"{"error":"Too many searches; try again in a minute"}"#)
            }
            h.runtime.clock.advance(LocationPolicy.searchWindow)
            try await client.execute(uri: Self.query, method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
            }
        }
        #expect(h.runtime.stub.count(.stations) == LocationPolicy.maxSearches + 1)
    }

    @Test func aSecondSearchWhileOneRunsIsRefused() async throws {
        let h = try await Self.harness(stations: Self.empty)
        defer { h.cleanup() }
        let entered = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let gate = StationsGate(entered: entered.continuation, release: release.stream)
        let runtime = h.runtime.runtime
        await runtime.setStationsCallHook { await gate.pass() }
        async let first = runtime.discoverLocations(lat: 37.4, lon: -122.03)
        for await _ in entered.stream { break }
        let second = await runtime.discoverLocations(lat: 37.4, lon: -122.03)
        #expect(second == .busy)
        release.continuation.yield()
        release.continuation.finish()
        #expect(await first == .found([]))
    }

    // MARK: - Saving

    /// The brief's case: a saved location shows in the snapshot, on disk and in the request log.
    @Test func savingALocationAppearsInTheSnapshotAndTheRequestLog() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await Self.discover(client).first).id
            try await Self.put(client, ["location": ["id": id]]) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(json["watchOnly"] as? Bool == true)
                #expect(json["acceptMode"] as? String == "rightAway")
                let location = try #require(json["location"] as? [String: Any])
                #expect(location["id"] as? String == id)
                #expect(location["name"] as? String == "MG1")
                #expect(location["deviceIds"] as? [Int] == [101, 102])
                #expect(Set(try #require(json["alerts"] as? [String: Bool]).keys)
                    == ["offer", "accepted", "snoozed", "second", "move"])
            }
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                let json = try response.jsonObject()
                let location = try #require(json["location"] as? [String: Any])
                #expect(location["name"] as? String == "MG1")
                #expect(location["address"] as? String == "1 Main St, Sunnyvale, California")
                #expect(location["chargers"] as? Int == 2)
                #expect(json["watchOnly"] as? Bool == true)
                let requests = try #require(json["requests"] as? [[String: Any]])
                #expect(requests.first?["command"] as? String == "saveSettings")
                #expect(requests.first?["title"] as? String == "Saved settings")
            }
        }
        let saved = await h.runtime.runtime.settings.location
        #expect(saved?.deviceIds == [101, 102])
        #expect(saved?.bounds == CpBounds(swLat: 37.4010 - 0.0004, swLon: -122.0312 - 0.0004,
                                          neLat: 37.4012 + 0.0004, neLon: -122.0310 + 0.0004))
        #expect(saved?.city == "Sunnyvale")
        // On disk, so a restart keeps it.
        let restarted = try await h.runtime.restarted()
        await restarted.runtime.tick()
        #expect(await restarted.runtime.settings.location == saved)

        let row = try #require(try await Self.rows(h).first)
        #expect(try await Self.rows(h).count == 1)
        #expect(row.source == "dashboard")
        #expect(row.outcome == "finished")
        #expect(row.note == "Saved: location MG1")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Saved"])
    }

    @Test func acceptModeAndAlertsAreSaved() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await Self.put(client, ["acceptMode": "lastTwoMinutes", "alerts": ["offer": false, "move": false]]) {
                #expect($0.status == .ok)
            }
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                let json = try response.jsonObject()
                #expect(json["acceptMode"] as? String == "lastTwoMinutes")
            }
        }
        let settings = await h.runtime.runtime.settings
        #expect(settings.acceptMode == .lastTwoMinutes)
        #expect(settings.alerts.cpPrefs == CpAlertPrefs(offer: false, accepted: true, snoozed: true, second: true,
                                                        move: false))
        #expect(settings.watchOnly)
        #expect(settings.location == nil)
        let row = try #require(try await Self.rows(h).first)
        #expect(row.note == "Saved: accept mode In the last 2 minutes, alerts offer off, move off")
    }

    @Test func theLocationCanBeCleared() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await Self.discover(client).first).id
            try await Self.put(client, ["location": ["id": id]]) { #expect($0.status == .ok) }
            try await Self.put(client, ["location": NSNull()]) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(json["location"] is NSNull)
            }
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                let json = try response.jsonObject()
                #expect(json["location"] is NSNull)
            }
        }
        #expect(Set(try await Self.rows(h).map(\.note)) == ["Saved: location MG1", "Saved: no location"])
    }

    @Test func anUnchangedSaveIsStillARow() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await Self.put(client, ["acceptMode": "rightAway"]) { #expect($0.status == .ok) }
        }
        let row = try #require(try await Self.rows(h).first)
        #expect(row.outcome == "finished")
        #expect(row.note == "Saved; nothing changed")
    }

    /// `PUT /v1/settings` never touches watch-only (a logged command, Task 6): a body naming it is
    /// refused whole, whatever else it holds.
    @Test func watchOnlyIsNeverASetting() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let bodies: [[String: Any]] = [["watchOnly": false], ["watchOnly": true],
                                       ["watchOnly": false, "acceptMode": "lastTwoMinutes"], ["watchOnly": NSNull()]]
        for body in bodies.map(jsonBody) {
            try await h.test { client in
                try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                         body: body) { response in
                    #expect(response.status == .badRequest)
                    #expect(response.text
                        == #"{"error":"watchOnly is changed only by the watchOnlyOn and watchOnlyOff commands"}"#)
                }
            }
        }
        let settings = await h.runtime.runtime.settings
        #expect(settings == BrainSettings())
        // Each refusal is a failed row for the audit trail, naming no value sent.
        let refused = try await Self.rows(h)
        #expect(refused.count == bodies.count)
        #expect(refused.allSatisfy { $0.outcome == "failed" && $0.note == "Watch-only can't be changed here" })
        #expect(refused.allSatisfy { $0.steps.map(\.label) == ["Received from Dashboard", "Failed"] })
        // A valid change keeps watch-only exactly as it was.
        try await h.test { client in
            try await Self.put(client, ["acceptMode": "lastTwoMinutes"]) { #expect($0.status == .ok) }
        }
        #expect(await h.runtime.runtime.settings.watchOnly)
    }

    static let invalidBodies: [(body: String, error: String)] = [
        ("[]", "The body must be a JSON object"),
        ("{}", "Name a setting to change: location, acceptMode, alerts, excludedChargers, avoidShared, "
            + "includeShared or fullSpeedOnly"),
        (#"{"retention":5}"#, "Unknown setting"),
        (#"{"acceptMode":"later"}"#, "acceptMode must be rightAway or lastTwoMinutes"),
        (#"{"acceptMode":1}"#, "acceptMode must be rightAway or lastTwoMinutes"),
        (#"{"acceptMode":null}"#, "acceptMode must be rightAway or lastTwoMinutes"),
        (#"{"alerts":{"offer":0}}"#, alertsRule),
        (#"{"alerts":{"offer":"false"}}"#, alertsRule),
        (#"{"alerts":{"loud":true}}"#, alertsRule),
        (#"{"alerts":{}}"#, alertsRule),
        (#"{"alerts":true}"#, alertsRule),
        (#"{"location":"MG1"}"#, locationRule),
        (#"{"location":{}}"#, locationRule),
        (#"{"location":{"id":7}}"#, locationRule),
        (#"{"location":{"id":"loc-zz"}}"#, locationRule),
        (#"{"location":{"id":"loc-0123456789abcdef","bounds":{"swLat":0,"swLon":0,"neLat":50,"neLon":50}}}"#,
         locationRule),
        (#"{"location":{"name":"MG1","address":"1 Main St","deviceIds":[1],"#
            + #""bounds":{"swLat":0,"swLon":0,"neLat":1,"neLon":1}}}"#, locationRule),
    ]
    static let alertsRule = "alerts must name offer, accepted, snoozed, second or move, each true or false"
    static let locationRule = "location must be null or {\"id\": ...} from GET /v1/locations"

    /// Every bad body is a 400 naming the rule, never what was sent, and changes nothing. A
    /// location the caller describes (its own bounds or chargers) is never taken: only an id.
    @Test(arguments: invalidBodies.indices) func invalidBodiesAre400(_ index: Int) async throws {
        let (body, error) = Self.invalidBodies[index]
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                     body: ByteBuffer(string: body)) { response in
                #expect(response.status == .badRequest, "\(body)")
                let json = try response.jsonObject()
                #expect(json["error"] as? String == error, "\(body)")
            }
        }
        #expect(await h.runtime.runtime.settings == BrainSettings())
        // A failed row with the rule as its note: the rules never quote what was sent.
        let rows = try await Self.rows(h)
        #expect(rows.map(\.outcome) == ["failed"], "\(body)")
        #expect(rows.first?.note == error, "\(body)")
    }

    @Test func anOversizedBodyIs413() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let big = #"{"acceptMode":"rightAway","pad":""# + String(repeating: "x", count: 5000) + #""}"#
        try await h.test { client in
            try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                     body: ByteBuffer(string: big)) { #expect($0.status == .contentTooLarge) }
        }
        let row = try #require(try await Self.rows(h).first)
        #expect(row.outcome == "failed")
        #expect(row.note == "The request body is too large")
    }

    // MARK: - During a run (ruling R24)

    /// A run joined at one site: its location may not change or go away under it.
    static func startRun(_ h: APIHarness) async throws {
        try await h.runtime.runtime.saveRun(RunRecord(run: BrainSettingsTests.run, startedAt: t0, source: "dashboard",
                                                      device: "dashboard"))
    }

    @Test func theLocationCannotChangeDuringARun() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let ids = try await h.test { client in try await Self.discover(client).map(\.id) }
        try await h.test { client in
            try await Self.put(client, ["location": ["id": ids[0]]]) { #expect($0.status == .ok) }
        }
        let saved = await h.runtime.runtime.settings.location
        try await Self.startRun(h)
        let attempts: [[String: Any]] = [["location": ["id": ids[1]]], ["location": NSNull()],
                                         ["location": ["id": ids[1]], "acceptMode": "lastTwoMinutes"]]
        for body in attempts.map(jsonBody) {
            try await h.test { client in
                try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                         body: body) { response in
                    #expect(response.status == .conflict)
                    #expect(response.text == #"{"error":"run-active"}"#)
                }
            }
        }
        let settings = await h.runtime.runtime.settings
        #expect(settings.location == saved)
        #expect(settings.acceptMode == .rightAway, "a refused change is refused whole")
        let refused = try await Self.rows(h).filter { $0.outcome == "failed" }
        #expect(refused.count == attempts.count)
        #expect(refused.allSatisfy { $0.note == "The location can't change while a run is active" })
    }

    @Test func otherSettingsAndTheSameLocationAreSavedDuringARun() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let id = try await h.test { client in try #require(try await Self.discover(client).first).id }
        try await h.test { client in
            try await Self.put(client, ["location": ["id": id]]) { #expect($0.status == .ok) }
        }
        try await Self.startRun(h)
        try await h.test { client in
            try await Self.put(client, ["acceptMode": "lastTwoMinutes", "alerts": ["snoozed": false]]) {
                #expect($0.status == .ok)
            }
            try await Self.put(client, ["location": ["id": id]]) { #expect($0.status == .ok) }
        }
        let settings = await h.runtime.runtime.settings
        #expect(settings.acceptMode == .lastTwoMinutes)
        #expect(!settings.alerts.snoozed)
        #expect(settings.location?.name == "MG1")
        #expect(try await Self.rows(h).allSatisfy { $0.outcome == "finished" })
    }

    /// No run, then a run started while the save waits on a newer brain's file being set aside:
    /// the check is made after that suspension, right before the write.
    @Test func aRunAskedForDuringTheSaveWaitsForIt() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        // A newer brain's settings.json: the first save sets it aside first (a suspension).
        try Data(#"{"version":99}"#.utf8).write(to: h.runtime.file("settings.json"))
        await h.runtime.runtime.tick()
        let id = try await h.test { client in try #require(try await Self.discover(client).first).id }
        let runtime = h.runtime.runtime
        let started = RunTaskBox()
        await runtime.setSettingsAsideHook {
            // Settings and run writes run one at a time, in call order: the run waits.
            started.task = Task { try await Self.startRun(h) }
            #expect(await eventually { await runtime.keptFilesWaiting == 1 })
            #expect(await runtime.runRecord == nil, "no run while the save runs")
        }
        _ = try await runtime.changeSettings(SettingsChange(location: .offered(id: id), acceptMode: nil, alerts: nil))
        #expect(await runtime.settings.location != nil, "no run was active at the save's check")
        try await #require(started.task).value
        #expect(await runtime.runRecord != nil, "the run then starts")
        // The location now holds for the run (ruling R24).
        await #expect(throws: SettingsChangeError.runActive) {
            _ = try await runtime.changeSettings(SettingsChange(location: .clear, acceptMode: nil, alerts: nil))
        }
    }

    /// An id the brain never offered (or offered over an hour ago, or before a restart) is a
    /// conflict: search again. It is still a (failed) request row.
    @Test func anIdNeverOfferedIs409() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await Self.put(client, ["location": ["id": "loc-0123456789abcdef"]]) { response in
                #expect(response.status == .conflict)
                #expect(response.text == #"{"error":"unknown-location"}"#)
            }
        }
        #expect(await h.runtime.runtime.settings.location == nil)
        let row = try #require(try await Self.rows(h).first)
        #expect(row.outcome == "failed")
        #expect(row.note == "That location is no longer offered; search again")
        #expect(row.steps.map(\.label) == ["Received from Dashboard", "Failed"])
    }

    @Test func anOfferExpiresAfterAnHour() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await Self.discover(client).first).id
            h.runtime.clock.advance(LocationPolicy.offerLifetime + 1)
            try await Self.put(client, ["location": ["id": id]]) { #expect($0.status == .conflict) }
        }
        #expect(await h.runtime.runtime.settings.location == nil)
    }

    @Test func offersAreForgottenOnRestart() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        let id = try await h.test { client in try #require(try await Self.discover(client).first).id }
        let restarted = try await APIHarness.over(try await h.runtime.restarted())
        await restarted.runtime.runtime.tick()
        try await restarted.test { client in
            try await Self.put(client, ["location": ["id": id]]) { #expect($0.status == .conflict) }
        }
    }

    /// The remembered offers are bounded: the oldest go first.
    @Test func rememberedOffersAreBounded() {
        let at = t0
        var offers = OfferedLocations()
        let many = (1...(LocationPolicy.maxRemembered + 5)).map { n in
            OfferedLocation(location: CpLocation(name: "S\(n)", address: "\(n) Rd", deviceIds: [Int64(n)],
                                                 bounds: cpBounds(lat: 1, lon: 1, span: 0.001)))
        }
        for (n, offer) in many.enumerated() { offers = offers.remembering([offer], at: at + TimeInterval(n)) }
        let late = at + TimeInterval(many.count)
        #expect(offers.count == LocationPolicy.maxRemembered)
        #expect(offers.location(id: many[0].id, at: late) == nil)
        #expect(offers.location(id: many[many.count - 1].id, at: late) == many[many.count - 1].location)
    }

    /// Before boot the saved files are not loaded: a change would overwrite them from the
    /// defaults. 503 "brain starting", logged as a failed row.
    @Test func settingsBeforeBootAre503() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        try await h.test { client in
            try await Self.put(client, ["acceptMode": "lastTwoMinutes"]) { response in
                #expect(response.status == .serviceUnavailable)
                #expect(response.text == #"{"error":"brain starting"}"#)
            }
        }
        let row = try #require(try await Self.rows(h).first)
        #expect(row.outcome == "failed")
        #expect(row.note == "The brain is starting; try again shortly")
        await h.runtime.runtime.tick()
        #expect(await h.runtime.runtime.settings == BrainSettings())
    }

    @Test func aSaveThatFailsIs500AndAFailedRow() async throws {
        let h = try await Self.harness(keptFiles: BrainSettingsFailSafeTests.faults(write: ["settings.json"]))
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await Self.put(client, ["acceptMode": "lastTwoMinutes"]) { response in
                #expect(response.status == .internalServerError)
                #expect(response.text == #"{"error":"The settings could not be saved"}"#)
            }
        }
        #expect(await h.runtime.runtime.settings.acceptMode == .rightAway)
        #expect(await h.runtime.runtime.settings.watchOnly)
        let row = try #require(try await Self.rows(h).first)
        #expect(row.outcome == "failed")
        #expect(row.note == "The settings could not be saved")
    }

    // MARK: - Vocabulary

    /// `saveSettings` is a logged word, never a command.
    @Test func saveSettingsIsLoggedNotPosted() async throws {
        #expect(StoreVocabulary.titles[StoreVocabulary.saveSettings] == "Saved settings")
        #expect(StoreVocabulary.loggedOnly.contains(StoreVocabulary.saveSettings))
        #expect(!StoreVocabulary.postable.contains(StoreVocabulary.saveSettings))
        let h = try await Self.harness()
        defer { h.cleanup() }
        try await h.test { client in
            let body = jsonBody(["command": "saveSettings", "source": "dashboard", "requestId": UUID().uuidString])
            try await client.execute(uri: "/v1/command", method: .post, headers: authorized(), body: body) { response in
                #expect(response.status == .badRequest)
                #expect(response.text == #"{"error":"Unknown command"}"#)
            }
        }
    }

    @Test func theNewRoutesNeedTheBearer() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        try await h.test { client in
            try await client.execute(uri: Self.query, method: .get) { #expect($0.status == .unauthorized) }
            try await client.execute(uri: "/v1/settings", method: .put, body: jsonBody(["acceptMode": "rightAway"])) {
                #expect($0.status == .unauthorized)
            }
        }
        #expect(h.runtime.stub.requests.isEmpty)
    }
}

/// Holds the stations call open until the test releases it.
private actor StationsGate {
    let entered: AsyncStream<Void>.Continuation
    let release: AsyncStream<Void>

    init(entered: AsyncStream<Void>.Continuation, release: AsyncStream<Void>) {
        self.entered = entered
        self.release = release
    }

    func pass() async {
        entered.yield()
        for await _ in release { break }
    }
}

private func jsonValue(_ data: Data?) throws -> NSDictionary? {
    guard let data else { return nil }
    return try JSONSerialization.jsonObject(with: data) as? NSDictionary
}

/// The run start a test hook launched.
final class RunTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: Task<Void, Error>?
    var task: Task<Void, Error>? { get { lock.withLock { kept } } set { lock.withLock { kept = newValue } } }
}

/// Real public-map replies, parsed on the platform the brain runs on (Linux in CI).
@Suite struct PublicMapReplyTests {
    @Test func aRealPublicMapReplyIsAStationList() async throws {
        let stations = try cpOwnedStations(PublicMapFixtures.mountainView)
        #expect(stations.count == 4)
        let h = try await LocationTests.harness(stations: PublicMapFixtures.mountainView)
        defer { h.cleanup() }
        let search = await h.runtime.runtime.discoverLocations(lat: 37.3943, lon: -122.0790)
        guard case .found(let offers) = search else {
            Issue.record("not found: \(search)")
            return
        }
        #expect(!offers.isEmpty)
    }
}

/// ChargePoint's own data: one malformed or repeated station never sinks a search, and a reply
/// that is not a station list says why in the log (its shape only, never a value).
@Suite struct PublicStationListTests {
    static let mixed = #"{"map_data":{"stations":["#
        + #"{"device_id":101,"lat":37.4010,"lon":-122.0310,"name1":"MG1","name2":"","address1":"1 Main St"},"#
        + #"{"device_id":0,"lat":37.4011,"lon":-122.0311,"name1":"MG1","name2":"","address1":"1 Main St"},"#
        + #"{"device_id":103,"lat":"37.4","lon":-122.0311,"name1":"MG1","name2":"","address1":"1 Main St"},"#
        + #"{"device_id":101,"lat":37.4010,"lon":-122.0310,"name1":"MG1","name2":"","address1":"1 Main St"},"#
        + #"{"device_id":102,"lat":37.4012,"lon":-122.0312,"name1":"MG1","name2":"","address1":"1 Main St"},"#
        + #"{"device_id":104,"lat":95.0,"lon":-122.0312,"name1":"MG1","name2":"","address1":"1 Main St"},"#
        + #""not a station"]}}"#

    @Test func oneMalformedOrRepeatedStationDoesNotSinkTheSearch() async throws {
        let h = try await LocationTests.harness(stations: Self.mixed)
        defer { h.cleanup() }
        let found = try await h.test { client in try await LocationTests.discover(client) }
        #expect(found.map(\.deviceIds) == [[101, 102]])
        #expect(h.allLogs.contains { $0.contains("5 of 7 stations in the reply were malformed or repeated; skipped") })
    }

    /// Every station malformed is not an empty area: ChargePoint is unavailable.
    @Test func aListOfOnlyMalformedStationsIsUnavailable() async throws {
        let h = try await LocationTests.harness(stations: #"{"map_data":{"stations":[{"device_id":-1,"lat":1,"lon":1}]}}"#)
        defer { h.cleanup() }
        #expect(await h.runtime.runtime.discoverLocations(lat: 37.4, lon: -122.03) == .unavailable)
    }

    static let notLists: [(body: String, detail: String)] = [
        (#"{"map_data":{"blocks":[]}}"#, "map_data.stations: expected array of objects, absent"),
        (#"{"map_data":{"stations":"SECRET-value-123"}}"#, "map_data.stations: expected array of objects, string"),
        (#"{"map_data":{"stations":null}}"#, "map_data.stations: expected array of objects, null"),
        (#"{"error":"SECRET-value-123"}"#, "root: provider error present"),
        ("<html>SECRET-value-123</html>", "HTML page"),
    ]

    @Test(arguments: notLists.indices) func aReplyThatIsNotAStationListSaysWhy(_ index: Int) async throws {
        let (body, detail) = Self.notLists[index]
        let h = try await LocationTests.harness(stations: body)
        defer { h.cleanup() }
        #expect(await h.runtime.runtime.discoverLocations(lat: 37.4, lon: -122.03) == .unavailable)
        let line = try #require(h.allLogs.first { $0.contains("the reply is not a station list") }, "\(body)")
        #expect(line.contains(detail), "\(line)")
        #expect(!line.contains("SECRET"))
    }
}
