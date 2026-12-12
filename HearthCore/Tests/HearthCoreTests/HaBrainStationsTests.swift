import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// Excluded chargers (brain 0.3.6) from the phone: the saved site's chargers
/// (`GET …/phone/location/stations`, the brain's last map read) and the excluded list in the
/// settings change (`PUT …/phone/settings {excludedChargers}`). Through the transport seam.
@Suite struct HaBrainStationsTests {
    private static let install = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"

    private static func client(_ replies: BrainReplies) -> HaClient {
        HaClient(HaConfig(baseUrl: "https://home-\(UUID().uuidString.lowercased()).invalid/", token: "", entityId: "",
                          refreshToken: "inert-refresh"),
                 tokenProvider: { "inert-bearer-7f3a" }, transport: { try await replies.next($0) })
    }

    static let stationsReply = """
    {"checkedAt":"2026-12-11T19:42:05-08:00","location":{"id":"loc-00000000fa4e0001","name":"SEA41"},
     "stations":[
      {"deviceId":5112701,"excluded":false,"level":"P3","maxPowerKw":6.6,"name":"SEA41 - 27 P3","portPowerKw":[6.6,6.6],"ports":2,"twoPort":true},
      {"deviceId":5112702,"excluded":true,"level":"P3","maxPowerKw":null,"name":"SEA41 - 28 P3","portPowerKw":[null],"ports":1,"twoPort":false}
     ]}
    """

    // MARK: - The list

    @Test func theListIsTheInstallsOwnAccountsWithNoQuery() async throws {
        let replies = BrainReplies([.status(200, Self.stationsReply)])
        let read = try await Self.client(replies).brainLocationStations(.sandbox, install: Self.install)
        let sent = await replies.sent
        #expect(sent.map(\.httpMethod) == ["GET"])
        let url = try #require(sent.first?.url)
        #expect(url.path == "/api/hearth_brain/sandbox/phone/location/stations")
        #expect(url.query == nil, "no account is ever named: the brain resolves the install's")
        #expect(sent.first?.value(forHTTPHeaderField: "X-Hearth-Install") == Self.install)
        #expect(sent.first?.httpBody == nil)
        #expect(read.locationName == "SEA41")
        #expect(read.checkedAt == Date(timeIntervalSince1970: 1_797_046_925))
        #expect(read.stations == [
            CpBrainStation(deviceId: 5_112_701, name: "SEA41 - 27 P3", level: "P3", ports: 2, maxPowerKw: 6.6,
                           twoPort: true, excluded: false),
            CpBrainStation(deviceId: 5_112_702, name: "SEA41 - 28 P3", level: "P3", ports: 1, maxPowerKw: nil,
                           twoPort: false, excluded: true),
        ])
    }

    @Test func beforeAMapReadThereIsNoList() throws {
        let body = #"{"checkedAt":null,"location":{"id":"loc-00000000fa4e0001","name":"SEA41"},"stations":null}"#
        let read = try #require(CpBrainLocationStations(json: Data(body.utf8)))
        #expect(read.stations == nil)
        #expect(read.checkedAt == nil)
    }

    /// A list Hearth can't wholly read is no list: saving from a partial one would drop an
    /// excluded charger the phone skipped.
    @Test(arguments: [
        #"{"location":{"id":"loc-00000000fa4e0001","name":"S"},"checkedAt":null,"stations":[{"deviceId":"7","name":"A","level":"P1","ports":1,"maxPowerKw":null,"twoPort":false,"excluded":false}]}"#,
        #"{"location":{"id":"loc-00000000fa4e0001","name":"S"},"checkedAt":null,"stations":[{"deviceId":7,"name":"A","level":"P1","ports":1,"maxPowerKw":null,"twoPort":0,"excluded":false}]}"#,
        #"{"location":{"id":"loc-00000000fa4e0001","name":"S"},"checkedAt":null,"stations":[{"deviceId":7,"level":"P1","ports":1,"maxPowerKw":null,"twoPort":false,"excluded":false}]}"#,
        #"{"location":{"id":"loc-00000000fa4e0001","name":"S"},"checkedAt":null,"stations":[{"deviceId":-1,"name":"A","level":"P1","ports":1,"maxPowerKw":null,"twoPort":false,"excluded":false}]}"#,
        #"{"location":{"id":"loc-00000000fa4e0001","name":"S"},"checkedAt":null,"stations":{}}"#,
        #"{"checkedAt":null,"stations":null}"#,
        #"[]"#,
    ])
    func aListItCannotWhollyReadIsNoList(body: String) async throws {
        #expect(CpBrainLocationStations(json: Data(body.utf8)) == nil)
        let replies = BrainReplies([.status(200, body)])
        let error = await thrownError {
            _ = try await Self.client(replies).brainLocationStations(.sandbox, install: Self.install)
        }
        #expect((error as? HaError)?.message == HaBrainText.brainError)
    }

    @Test(arguments: [(409, #"{"error":"no-location"}"#, HaBrainText.noStationsLocation),
                      (409, #"{"error":"not-bound"}"#, HaBrainText.notBound),
                      (501, #"{"error":"brain-too-old"}"#, HaBrainText.addOnTooOld),
                      (404, "404: Not Found", HaBrainText.integrationTooOld)])
    func theListsRefusalsAreOwnerLines(code: Int, body: String, line: String) async throws {
        let replies = BrainReplies([.status(code, body)])
        let error = await thrownError {
            _ = try await Self.client(replies).brainLocationStations(.sandbox, install: Self.install)
        }
        #expect((error as? HaError)?.message == line)
    }

    /// A plain Home Assistant 404 is an integration without the route; the integration's own 501
    /// is an add-on (brain) without it. Each names what to update.
    @Test func whatToUpdateIsNamed() {
        #expect(HaBrainText.integrationTooOld == "Update the Hearth Brain integration in Home Assistant to change this from iPhone")
        #expect(HaBrainText.addOnTooOld == "Update the Hearth Brain add-on to change this from iPhone")
        #expect(HaClient.accountFailure(404, Data("404: Not Found".utf8)).message == HaBrainText.integrationTooOld)
        #expect(HaClient.accountFailure(501, Data(#"{"error":"brain-too-old"}"#.utf8)).message == HaBrainText.addOnTooOld)
        #expect(HaClient.accountFailure(404, Data(#"{"error":"unknown-account"}"#.utf8)).message == HaBrainText.accountGone)
    }

    @Test func theListNeedsAnInstallId() async {
        let replies = BrainReplies([])
        let error = await thrownError {
            _ = try await Self.client(replies).brainLocationStations(.sandbox, install: "not-a-uuid")
        }
        #expect((error as? HaError)?.message == HaBrainText.noInstall)
        #expect(await replies.sent.isEmpty)
    }

    // MARK: - The excluded list in a settings change

    @Test func theExcludedListIsTheWholeListSortedOnce() throws {
        let body = try CpBrainSettingsPatch(excludedChargers: [30, 7, 30, 12]).body()
        #expect(String(decoding: body, as: UTF8.self) == #"{"excludedChargers":[7,12,30]}"#)
        let none = try CpBrainSettingsPatch(excludedChargers: []).body()
        #expect(String(decoding: none, as: UTF8.self) == #"{"excludedChargers":[]}"#, "excludes none")
    }

    @Test func atMostTwentyAreExcludedAndNothingIsSentPastThat() async throws {
        let twenty = (1...20).map(Int64.init)
        #expect(throws: Never.self) { try CpBrainSettingsPatch(excludedChargers: twenty).body() }
        let replies = BrainReplies([])
        let error = await thrownError {
            try await Self.client(replies).brainSettings(.sandbox, install: Self.install,
                                                         CpBrainSettingsPatch(excludedChargers: twenty + [21]))
        }
        #expect((error as? HaError)?.message == HaBrainText.tooManyExcluded)
        #expect(HaBrainText.tooManyExcluded == "Exclude at most 20 chargers")
        #expect(await replies.sent.isEmpty)
    }

    @Test(arguments: [Int64(0), -4])
    func anIdTheBrainNeverHandsOutIsNotSent(id: Int64) {
        #expect(throws: (any Error).self) { try CpBrainSettingsPatch(excludedChargers: [id]).body() }
    }

    @Test func anOutOfDateListIsAnOwnerLine() async throws {
        let replies = BrainReplies([.status(409, #"{"error":"unknown-charger"}"#)])
        let error = await thrownError {
            try await Self.client(replies).brainSettings(.sandbox, install: Self.install,
                                                         CpBrainSettingsPatch(excludedChargers: [7]))
        }
        #expect((error as? HaError)?.message == HaBrainText.unknownCharger)
        #expect(HaBrainText.unknownCharger == "That charger list is out of date — reload it and try again")
    }
}
