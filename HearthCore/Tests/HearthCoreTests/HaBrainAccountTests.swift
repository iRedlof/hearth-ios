import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore

/// The phone's control of its own Hearth Brain account (spec §6–§7): link, sign-in, settings and
/// location search, through `/api/hearth_brain/{instance}/phone/…`. Every reply and request body
/// is checked against the brain's 0.3 wire fixtures (`brain/Tests/Fixtures/wire-0.3`, copied into
/// this package's test resources). Through the transport seam: no real Home Assistant.
@Suite struct HaBrainAccountTests {
    private static let install = "5f0c3d1e-8a2b-4c6d-9e7f-102938475600"
    private static let email = "fake.owner@example.invalid"
    private static let password = "not-a-real-password"

    private static func client(_ replies: BrainReplies) -> HaClient {
        HaClient(HaConfig(baseUrl: "https://home-\(UUID().uuidString.lowercased()).invalid/", token: "", entityId: "",
                          refreshToken: "inert-refresh"),
                 tokenProvider: { "inert-bearer-7f3a" }, transport: { try await replies.next($0) })
    }

    // MARK: - Fixtures

    static var fixtures: URL {
        get throws {
            try #require(Bundle.module.resourceURL).appendingPathComponent("Fixtures/wire-0.3", isDirectory: true)
        }
    }

    /// The brain's own copy, which this package's copy must equal byte for byte.
    private static var brainFixtures: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("brain/Tests/Fixtures/wire-0.3", isDirectory: true)
    }

    static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: try fixtures.appendingPathComponent(name + ".json"))
    }

    private static func fixtureText(_ name: String) throws -> String { String(decoding: try fixture(name), as: UTF8.self) }

    private static func canonical(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data)
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    private static func jsonFiles(_ directory: URL) throws -> [String: Data] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        return try Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    @Test func fixtureCopyMatchesTheBrain() throws {
        let brain = try Self.jsonFiles(Self.brainFixtures)
        let copy = try Self.jsonFiles(try Self.fixtures)
        #expect(!brain.isEmpty)
        #expect(Set(copy.keys) == Set(brain.keys), "copy every wire-0.3 fixture, and nothing else")
        for (name, data) in brain { #expect(copy[name] == data, "\(name) differs from the brain's") }
    }

    @Test func fixturesDecode() throws {
        #expect(HaBrainLink(json: try Self.fixture("phone-link-bound")) == .bound(accountId: "acc_FAKE0001", nickname: "Main"))
        #expect(HaBrainLink(json: try Self.fixture("phone-link-unbound"))
                == .unbound(accounts: [HaBrainLinkAccount(id: "acc_FAKE0002", nickname: "Friend")], canCreate: true))
        for (name, code) in [("error-not-bound", "not-bound"), ("error-brain-too-old", "brain-too-old"),
                             ("error-account-bound", "account-bound"),
                             ("error-account-in-other-instance", "account-in-other-instance"),
                             ("error-accounts-full", "accounts-full")] {
            #expect(HaClient.brainReason(try Self.fixture(name)) == code, "\(name)")
        }
    }

    /// A newer brain may add keys (as 0.3's `accounts.json` gained `phones[].id` and `dormant`):
    /// the link still reads.
    @Test func aLinkWithNewKeysStillReads() throws {
        let json = #"{"account":{"id":"acc_FAKE0001","nickname":"Main","dormant":false},"accounts":[{"id":"acc_FAKE0002","nickname":"Friend","dormant":true}],"bound":true,"canCreate":false,"extra":1}"#
        #expect(HaBrainLink(json: Data(json.utf8)) == .bound(accountId: "acc_FAKE0001", nickname: "Main"))
    }

    @Test(arguments: [
        #"{"account":null,"accounts":[],"bound":true,"canCreate":false}"#,
        #"{"account":{"id":"acc_FAKE0001","nickname":"Main"},"accounts":[],"bound":false,"canCreate":false}"#,
        #"{"account":{"id":"acc_fake0001","nickname":"Main"},"accounts":[],"bound":true,"canCreate":false}"#,
        #"{"account":null,"accounts":[{"id":"nope","nickname":"X"}],"bound":false,"canCreate":true}"#,
        #"{"account":null,"accounts":[],"bound":"false","canCreate":true}"#,
        #"[]"#, "",
    ])
    func aLinkThatContradictsItselfIsNotALink(json: String) {
        #expect(HaBrainLink(json: Data(json.utf8)) == nil)
    }

    // MARK: - Link

    @Test func linkReadsBoundAndUnbound() async throws {
        let replies = BrainReplies([.status(200, try Self.fixtureText("phone-link-bound")),
                                    .status(200, try Self.fixtureText("phone-link-unbound"))])
        let client = Self.client(replies)
        #expect(try await client.brainLink(.sandbox, install: Self.install)
                == .bound(accountId: "acc_FAKE0001", nickname: "Main"))
        if case .unbound(let accounts, let canCreate) = try await client.brainLink(.sandbox, install: Self.install) {
            #expect(accounts.map(\.nickname) == ["Friend"])
            #expect(canCreate)
        } else { Issue.record("unbound expected") }
        let sent = await replies.sent
        #expect(sent.map { $0.url?.path } == Array(repeating: "/api/hearth_brain/sandbox/phone/link", count: 2))
        #expect(sent.allSatisfy { $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "X-Hearth-Install") == Self.install })
    }

    @Test(arguments: [(501, #"{"error":"brain-too-old"}"#), (404, "404: Not Found")])
    func linkOnAnOldBrainIsBrainTooOld(code: Int, body: String) async throws {
        let replies = BrainReplies([.status(code, body)])
        #expect(try await Self.client(replies).brainLink(.production, install: Self.install) == .brainTooOld)
        #expect(await replies.sent.count == 1, "account control has no legacy route to fall back to")
    }

    @Test func linkCreateAndPickSendTheFixtureBodies() async throws {
        let replies = BrainReplies([.status(200, try Self.fixtureText("phone-link-bound")),
                                    .status(200, try Self.fixtureText("phone-link-bound"))])
        let client = Self.client(replies)
        try await client.brainLinkCreate(.sandbox, install: Self.install, nickname: "Main", model: "iPhone17,1",
                                         appVersion: "1.4.0")
        try await client.brainLinkPick(.sandbox, install: Self.install, accountId: "acc_FAKE0002", model: "iPhone17,1",
                                       appVersion: "1.4.0")
        let sent = await replies.sent
        #expect(sent.map(\.httpMethod) == ["POST", "POST"])
        #expect(try Self.canonical(try #require(sent[0].httpBody)) == Self.canonical(Self.fixture("request-phone-link-create")))
        #expect(try Self.canonical(try #require(sent[1].httpBody)) == Self.canonical(Self.fixture("request-phone-link-pick")))
    }

    @Test(arguments: [("error-account-bound", 409, HaBrainText.accountBound),
                      ("error-accounts-full", 409, HaBrainText.accountsFull),
                      ("error-brain-too-old", 501, HaBrainText.brainTooOld)])
    func linkRefusalsAreOwnerLines(fixture: String, code: Int, line: String) async throws {
        let replies = BrainReplies([.status(code, try Self.fixtureText(fixture))])
        let error = await thrownError {
            try await Self.client(replies).brainLinkPick(.sandbox, install: Self.install, accountId: "acc_FAKE0002",
                                                         model: "iPhone17,1", appVersion: "1.4.0")
        }
        #expect((error as? HaError)?.message == line)
    }

    /// Picking an account that was removed meanwhile: the brain's 404 `unknown-account` is the
    /// account-gone line, never "Update Hearth Brain".
    @Test func pickingARemovedAccountSaysItIsGone() async throws {
        let replies = BrainReplies([.status(404, #"{"error":"unknown-account"}"#),
                                    .status(404, #"{"error":"unknown-account"}"#)])
        let client = Self.client(replies)
        let error = await thrownError {
            try await client.brainLinkPick(.production, install: Self.install, accountId: "acc_FAKE0002",
                                           model: "iPhone17,1", appVersion: "1.4.0")
        }
        #expect((error as? HaError)?.message == HaBrainText.accountGone)
        #expect((error as? HaError)?.message != HaBrainText.brainTooOld)
        let linkError = await thrownError { _ = try await client.brainLink(.production, install: Self.install) }
        #expect((linkError as? HaError)?.message == HaBrainText.accountGone, "not .brainTooOld")
        #expect(await replies.sent.count == 2)
    }

    @Test(arguments: ["", "   ", String(repeating: "x", count: 41)])
    func aBadNicknameIsNeverSent(nickname: String) async {
        let replies = BrainReplies([])
        let error = await thrownError {
            try await Self.client(replies).brainLinkCreate(.sandbox, install: Self.install, nickname: nickname,
                                                           model: "iPhone17,1", appVersion: "1.4.0")
        }
        #expect(error != nil)
        #expect(await replies.sent.isEmpty)
    }

    @Test(arguments: ["acc_fake0002", "acc_FAKE000", "FAKE0002", "acc_FAKE0002/../x", "acc_FAKEOOO2"])
    func aBadAccountIdIsNeverSent(accountId: String) async {
        let replies = BrainReplies([])
        _ = await thrownError {
            try await Self.client(replies).brainLinkPick(.sandbox, install: Self.install, accountId: accountId,
                                                         model: "iPhone17,1", appVersion: "1.4.0")
        }
        #expect(await replies.sent.isEmpty)
    }

    @Test func accountCallsNeedAnInstallId() async {
        let replies = BrainReplies([])
        let error = await thrownError { _ = try await Self.client(replies).brainLink(.production, install: "not-a-uuid") }
        #expect((error as? HaError)?.message == HaBrainText.noInstall)
        #expect(await replies.sent.isEmpty)
    }

    // MARK: - Credentials

    @Test func credentialsGoInTheOnePost() async throws {
        let replies = BrainReplies([.status(204, ""), .status(204, "")])
        let client = Self.client(replies)
        try await client.brainSaveCredentials(.sandbox, install: Self.install, email: "  \(Self.email) ",
                                              password: Self.password)
        try await client.brainForgetCredentials(.sandbox, install: Self.install)
        let sent = await replies.sent
        #expect(sent.map(\.httpMethod) == ["POST", "DELETE"])
        #expect(sent.map { $0.url?.path } == Array(repeating: "/api/hearth_brain/sandbox/phone/credentials", count: 2))
        #expect(try Self.canonical(try #require(sent[0].httpBody)) == Self.canonical(Self.fixture("request-credentials")),
                "the email trimmed, the password exactly as typed")
        #expect(sent[1].httpBody == nil)
        for request in sent {
            #expect(request.url?.absoluteString.contains("example.invalid") == false, "never in the address")
            #expect(request.allHTTPHeaderFields?.values.contains { $0.contains(Self.password) } == false)
        }
    }

    /// The password and email are never in a description, a dump or an error line, even when the
    /// brain (or anything between) echoes them back.
    @Test func credentialsNeverInADescriptionOrErrorLine() async throws {
        let credentials = HaBrainCredentials(email: Self.email, password: Self.password)
        var dumped = ""
        dump(credentials, to: &dumped)
        for text in [String(describing: credentials), String(reflecting: credentials), "\(credentials)", dumped] {
            #expect(!text.contains(Self.password))
            #expect(!text.contains(Self.email))
        }
        let echo = #"{"error":"bad \#(Self.password) for \#(Self.email.uppercased())"}"#
        for code in [400, 409, 500] {
            let replies = BrainReplies([.status(code, echo)])
            let error = await thrownError {
                try await Self.client(replies).brainSaveCredentials(.sandbox, install: Self.install, email: Self.email,
                                                                    password: Self.password)
            }
            let text = "\(String(describing: error)) \((error as? HaError)?.message ?? "")"
            #expect(!text.contains(Self.password), "\(code)")
            #expect(!text.lowercased().contains(Self.email), "\(code)")
        }
    }

    /// A refused save (400 or 429) is always the plain sign-in line: the brain's own rule text is
    /// never shown for the credentials.
    @Test(arguments: [(400, #"{"error":"Enter a valid email address"}"#),
                      (400, #"{"error":"The password must be 1 to 256 characters"}"#),
                      (429, #"{"error":"Too many sign-ins; try again later"}"#), (400, "{}")])
    func aRefusedSaveIsThePlainLine(code: Int, body: String) async throws {
        let error = await thrownError {
            try await Self.client(BrainReplies([.status(code, body)])).brainSaveCredentials(
                .sandbox, install: Self.install, email: Self.email, password: Self.password)
        }
        #expect((error as? HaError)?.message == HaBrainText.signInRefused)
    }

    @Test(arguments: [("", "pw"), ("  ", "pw"), ("a@b.invalid", ""), ("no-at-sign", "pw")])
    func emptyCredentialsAreNeverSent(email: String, password: String) async {
        let replies = BrainReplies([])
        let error = await thrownError {
            try await Self.client(replies).brainSaveCredentials(.sandbox, install: Self.install, email: email,
                                                                password: password)
        }
        #expect(error != nil)
        #expect(await replies.sent.isEmpty)
    }

    @Test func anAccountOnTheOtherBrainIsAnOwnerLine() async throws {
        let replies = BrainReplies([.status(409, try Self.fixtureText("error-account-in-other-instance"))])
        let error = await thrownError {
            try await Self.client(replies).brainSaveCredentials(.production, install: Self.install, email: Self.email,
                                                                password: Self.password)
        }
        #expect((error as? HaError)?.message == HaBrainText.accountInOtherInstance)
    }

    /// 409 `duplicate-email` (Lane C): another account on this brain already has that sign-in.
    @Test func aDuplicateEmailIsAnOwnerLine() async throws {
        let replies = BrainReplies([.status(409, #"{"error":"duplicate-email"}"#)])
        let error = await thrownError {
            try await Self.client(replies).brainSaveCredentials(.production, install: Self.install, email: Self.email,
                                                                password: Self.password)
        }
        #expect((error as? HaError)?.message == HaBrainText.duplicateEmail)
        #expect(HaBrainText.duplicateEmail == "That ChargePoint account is already on Hearth Brain")
    }

    // MARK: - Settings

    @Test func settingsSendTheFixtureBody() async throws {
        let replies = BrainReplies([.status(200, "{}")])
        let patch = CpBrainSettingsPatch(location: .offered(id: "loc-00000000fa4e0001"), acceptMode: .lastTwoMinutes,
                                         alerts: ["move": false, "offer": true])
        try await Self.client(replies).brainSettings(.sandbox, install: Self.install, patch)
        let sent = await replies.sent
        #expect(sent.map(\.httpMethod) == ["PUT"])
        #expect(sent.first?.url?.path == "/api/hearth_brain/sandbox/phone/settings")
        #expect(try Self.canonical(try #require(sent.first?.httpBody)) == Self.canonical(Self.fixture("request-phone-settings")))
    }

    @Test func clearingTheLocationSendsNull() throws {
        let body = try CpBrainSettingsPatch(location: .clear).body()
        #expect(String(decoding: body, as: UTF8.self) == #"{"location":null}"#)
    }

    @Test func settingsNeverCarryWatchOnlyOrUnknownAlerts() async throws {
        #expect(throws: (any Error).self) { try CpBrainSettingsPatch().body() }
        #expect(throws: (any Error).self) { try CpBrainSettingsPatch(alerts: ["watchOnly": false]).body() }
        #expect(throws: (any Error).self) { try CpBrainSettingsPatch(location: .offered(id: "../x")).body() }
        let body = try CpBrainSettingsPatch(alerts: ["second": true]).body()
        #expect(!String(decoding: body, as: UTF8.self).contains("watchOnly"))
    }

    @Test(arguments: [(423, #"{"error":"paused"}"#, HaBrainText.paused),
                      (409, #"{"error":"unknown-location"}"#, HaBrainText.unknownLocation),
                      (409, #"{"error":"run-active"}"#, HaBrainText.runActive),
                      (409, #"{"error":"not-bound"}"#, HaBrainText.notBound)])
    func settingsRefusalsAreOwnerLines(code: Int, body: String, line: String) async throws {
        let replies = BrainReplies([.status(code, body)])
        let error = await thrownError {
            try await Self.client(replies).brainSettings(.sandbox, install: Self.install,
                                                         CpBrainSettingsPatch(acceptMode: .rightAway))
        }
        #expect((error as? HaError)?.message == line)
    }

    // MARK: - Locations

    @Test func locationsAskTheBrainAroundAPoint() async throws {
        let reply = #"{"locations":[{"id":"loc-00000000fa4e0001","name":"Main garage","address":"1 Fixture Way","chargers":12,"deviceIds":[1,2],"bounds":{}}]}"#
        let replies = BrainReplies([.status(200, reply)])
        let found = try await Self.client(replies).brainLocations(.sandbox, install: Self.install, lat: 37.3349,
                                                                  lon: -122.00902)
        #expect(found == [CpBrainLocation(id: "loc-00000000fa4e0001", name: "Main garage", address: "1 Fixture Way",
                                          chargers: 12)])
        let sent = await replies.sent
        let components = URLComponents(url: try #require(sent.first?.url), resolvingAgainstBaseURL: false)
        #expect(components?.path == "/api/hearth_brain/sandbox/phone/locations")
        #expect(components?.queryItems == [URLQueryItem(name: "lat", value: "37.334900"),
                                           URLQueryItem(name: "lon", value: "-122.009020")],
                "plain decimals the brain's coordinate rule takes (never an exponent)")
    }

    @Test(arguments: [(91.0, 0.0), (0.0, 181.0), (Double.nan, 0.0), (0.0, Double.infinity)])
    func aPointOffTheMapIsNeverSent(lat: Double, lon: Double) async {
        let replies = BrainReplies([])
        _ = await thrownError { _ = try await Self.client(replies).brainLocations(.sandbox, install: Self.install, lat: lat, lon: lon) }
        #expect(await replies.sent.isEmpty)
    }

    @Test func aTinyCoordinateIsStillPlainDecimal() {
        #expect(HaBrainPath.coordinate(0.000001) == "0.000001")
        #expect(HaBrainPath.coordinate(-0.0000001) == "-0.000000")
    }

    @Test func locationsSkipASiteTheyCannotRead() async throws {
        let reply = #"{"locations":[{"id":"loc-00000000000000a1","name":"A","address":"x","chargers":2},{"id":"loc-1","name":"short id"},{"id":5},{"name":"no id"}]}"#
        let found = try await Self.client(BrainReplies([.status(200, reply)])).brainLocations(
            .sandbox, install: Self.install, lat: 1, lon: 1)
        #expect(found.map(\.id) == ["loc-00000000000000a1"])
    }

    @Test func chargePointDownIsAnOwnerLine() async throws {
        let replies = BrainReplies([.status(502, #"{"error":"chargepoint unavailable"}"#)])
        let error = await thrownError {
            _ = try await Self.client(replies).brainLocations(.sandbox, install: Self.install, lat: 1, lon: 1)
        }
        #expect((error as? HaError)?.message == HaBrainText.chargePointUnavailable)
    }

    // MARK: - Watch-only off (ruling M7)

    @Test func watchOnlyOffSendsConfirmed() async throws {
        let requestId = "00000000-0000-4000-8000-000000000001"
        let replies = BrainReplies([.status(202, #"{"requestId":"\#(requestId)"}"#)])
        let reply = try await Self.client(replies).brainCommand("watchOnlyOff", requestId: requestId, minutes: nil,
                                                        confirmed: true, via: .settings, instance: .sandbox,
                                                        install: Self.install)
        #expect(reply == .accepted(requestId: requestId))
        let sent = await replies.sent
        let sentBody = try #require(sent.first?.httpBody)
        var body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(body.removeValue(forKey: "deviceId") as? String == Self.install)
        let data = try JSONSerialization.data(withJSONObject: body)
        #expect(try Self.canonical(data) == Self.canonical(Self.fixture("request-phone-watch-only-off")))
        #expect(sent.first?.url?.path == "/api/hearth_brain/sandbox/phone/command")
    }

    // MARK: - Where on the phone a command came from (`via`, brain 0.3.2)

    @Test func aCommandNamesWhereOnThePhoneItCameFrom() async throws {
        let requestId = "00000000-0000-4000-8000-000000000002"
        let replies = BrainReplies([.status(202, #"{"requestId":"\#(requestId)"}"#)])
        _ = try await Self.client(replies).brainCommand("join", requestId: requestId, minutes: nil, via: .card,
                                                        instance: .sandbox, install: Self.install)
        let sentBody = try #require(await replies.sent.first?.httpBody)
        var body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(body.removeValue(forKey: "deviceId") as? String == Self.install)
        let data = try JSONSerialization.data(withJSONObject: body)
        #expect(try Self.canonical(data) == Self.canonical(Self.fixture("request-phone-command")))
    }

    @Test func theOriginsAreTheBrainsFixedSet() {
        #expect(HaBrainCommandVia.allCases.map(\.rawValue)
            == ["settings", "card", "widget", "liveActivity", "commute", "intent"])
    }

    @Test func aCommandWithNoOriginSendsNone() throws {
        let (_, body) = try HaClient.commandBody("join", requestId: "00000000-0000-4000-8000-000000000002",
                                                 minutes: nil, target: nil, stopTarget: nil, deviceId: nil,
                                                 confirmed: false, via: nil)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(object["via"] == nil)
    }
}
