import Foundation
import Testing
@testable import BrainCore

/// The 0.3 contracts every lane builds on: the shared account and gate types, and the wire
/// fixtures in `Tests/Fixtures/wire-0.3/` (copied by the dashboard and the app). Each fixture
/// decodes into its DTO, and the API's encoder writes it back byte for byte.
@Suite struct WireContractTests {
    // MARK: - Fixtures

    static let zone = "America/Los_Angeles"

    static func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/wire-0.3/\(name).json")
    }

    static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: fixtureURL(name))
    }

    /// The API's encoder (sorted keys, numeric offsets), pretty-printed for the checked-in file.
    static func encoded(_ value: some Encodable) throws -> Data {
        let encoder = BrainJSON.encoder(timeZone: try #require(TimeZone(identifier: zone)))
        encoder.outputFormatting.insert(.prettyPrinted)
        return try encoder.encode(value) + Data("\n".utf8)
    }

    static func roundTrips<T: Codable & Equatable>(_ type: T.Type, _ name: String,
                                                   sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
        let data = try fixture(name)
        let value = try dashboardDecoder().decode(T.self, from: data)
        let again = try encoded(value)
        #expect(String(decoding: again, as: UTF8.self) == String(decoding: data, as: UTF8.self),
                "\(name).json is the encoder's exact bytes", sourceLocation: sourceLocation)
        #expect(try dashboardDecoder().decode(T.self, from: again) == value, sourceLocation: sourceLocation)
        return value
    }

    static let errorFixtures: [(String, BrainErrorCode)] = [
        ("error-not-bound", .notBound), ("error-brain-too-old", .brainTooOld),
        ("error-account-bound", .accountBound), ("error-account-in-other-instance", .accountInOtherInstance),
        ("error-accounts-full", .accountsFull),
    ]

    static let allFixtures = ["brain", "accounts", "phone-link-unbound", "phone-link-bound", "snapshot-account"]
        + errorFixtures.map(\.0)

    // MARK: - Round trips

    @Test func brainFixtureRoundTrips() throws {
        let brain = try Self.roundTrips(BrainInfo.self, "brain")
        #expect(brain.role == .production && brain.maxAccounts == 5 && brain.accounts == 2)
        #expect(brain.gate == GateStatus(callsLastMinute: 7, signInsThisHour: 1, signInCap: 10))
        let hold = try #require(brain.ipHold.hold)
        #expect(hold.cause == IpHold.dataDome && hold.source == .production)
        #expect(hold.until == t0 + 600)
    }

    @Test func accountsFixtureRoundTrips() throws {
        let list = try Self.roundTrips(AccountList.self, "accounts")
        #expect(list.accounts.map(\.id.rawValue) == ["acc_FAKE0001", "acc_FAKE0002"])
        let main = try #require(list.accounts.first)
        #expect(main.state == .active && main.status.health == .signedIn && main.status.watchOnly)
        #expect(main.phones.count == 2 && main.phones.last?.deviceModel == nil)
        #expect(main.counts.week == AccountCountTotals(requests: 41, failed: 3, dropped: 2, signIns: 4))
        let friend = try #require(list.accounts.last)
        #expect(friend.state == .paused && friend.lastSeenAt == nil && friend.status.health == nil)
        #expect(friend.phones.isEmpty)
    }

    @Test func phoneLinkFixturesRoundTrip() throws {
        let bound = try Self.roundTrips(PhoneLink.self, "phone-link-bound")
        #expect(bound == .bound(PhoneLinkAccount(id: try #require(AccountId(rawValue: "acc_FAKE0001")),
                                                 nickname: "Main")))
        let unbound = try Self.roundTrips(PhoneLink.self, "phone-link-unbound")
        #expect(unbound == .unbound(accounts: [PhoneLinkAccount(id: try #require(AccountId(rawValue: "acc_FAKE0002")),
                                                                nickname: "Friend")], canCreate: true))
    }

    @Test(arguments: errorFixtures)
    func errorFixturesRoundTrip(name: String, code: BrainErrorCode) throws {
        #expect(try Self.roundTrips(BrainErrorReply.self, name).error == code)
        #expect(code.rawValue == String(name.dropFirst("error-".count)))
    }

    @Test func phoneLinkRefusesAContradictoryBody() throws {
        let boundWithoutAccount = Data(#"{"account":null,"accounts":[],"bound":true,"canCreate":false}"#.utf8)
        #expect(throws: DecodingError.self) { try dashboardDecoder().decode(PhoneLink.self, from: boundWithoutAccount) }
        let unboundWithAccount = Data(
            #"{"account":{"id":"acc_FAKE0001","nickname":"Main"},"accounts":[],"bound":false,"canCreate":true}"#.utf8)
        #expect(throws: DecodingError.self) { try dashboardDecoder().decode(PhoneLink.self, from: unboundWithAccount) }
    }

    @Test func noHeldIpHoldEncodesExplicitNulls() throws {
        let data = try BrainJSON.encoder(timeZone: .gmt).encode(IpHoldStatus(nil))
        #expect(String(decoding: data, as: UTF8.self) == #"{"cause":null,"held":false,"source":null,"until":null}"#)
        let held = IpHold(until: t0, cause: IpHold.dataDome, source: .sandbox)
        #expect(IpHoldStatus(held).hold == held)
        #expect(IpHoldStatus(nil).hold == nil)
    }

    // MARK: - No secret can ride the wire

    static let forbiddenKeys: Set<String> = [
        "email", "password", "token", "cookie", "installid", "hauserid", "site", "pushtoken", "secret", "session",
    ]

    static func keys(in json: Any) -> [String] {
        if let object = json as? [String: Any] {
            return object.keys.map { $0 } + object.values.flatMap { keys(in: $0) }
        }
        if let array = json as? [Any] { return array.flatMap { keys(in: $0) } }
        return []
    }

    /// Every string value with the key it sits under (nil inside a bare array).
    static func strings(in json: Any, key: String? = nil) -> [(key: String?, value: String)] {
        if let object = json as? [String: Any] { return object.flatMap { strings(in: $0.value, key: $0.key) } }
        if let array = json as? [Any] { return array.flatMap { strings(in: $0, key: key) } }
        return (json as? String).map { [(key, $0)] } ?? []
    }

    /// Every fixture but `request-credentials`, the one body that carries (fake) credentials.
    @Test(arguments: allFixtures + requestFixtures.filter { $0 != "request-credentials" })
    func fixtureCarriesNoEmailOrToken(name: String) throws {
        let json = try JSONSerialization.jsonObject(with: Self.fixture(name))
        for key in Self.keys(in: json) {
            let lowered = key.lowercased()
            #expect(!Self.forbiddenKeys.contains { lowered.contains($0) }, "\(name): key \(key)")
        }
        for (key, value) in Self.strings(in: json) {
            #expect(!value.contains("@"), "\(name): no email-shaped value")
            // A command's own requestId is the only UUID allowed: never an install id.
            if key != "requestId" { #expect(UUID(uuidString: value) == nil, "\(name): no install id") }
        }
    }

    @Test func summaryDropsTheInstallIdAndHaUser() throws {
        let installId = UUID()
        let binding = InstallBinding(installId: installId, deviceModel: "iPhone17,1", appVersion: "1.4.0",
                                     haUserId: "ha-user-fake", boundAt: t0)
        let record = AccountRecord(id: try #require(AccountId(rawValue: "acc_FAKE0001")), nickname: "Main",
                                   test: false, state: .active, bindings: [binding], createdAt: t0, lastSeenAt: nil)
        let zero = AccountCountTotals(requests: 0, failed: 0, dropped: 0, signIns: 0)
        let ids = PhoneIds(key: Data(repeating: 7, count: 32))
        let summary = AccountSummary(
            record: record,
            status: AccountStatus(health: nil, inLine: false, charging: false, autoOn: false, watchOnly: true,
                                  dormant: false),
            counts: AccountCounts(today: zero, week: zero), phoneId: ids.id)
        #expect(summary.phones == [AccountPhone(id: ids.id(installId), deviceModel: "iPhone17,1",
                                                appVersion: "1.4.0", boundAt: t0)])
        #expect(ids.id(installId).wholeMatch(of: #/[0-9A-HJKMNP-TV-Z]{12}/#) != nil, "12 Crockford base32 characters")
        #expect(ids.id(installId) == ids.id(installId) && ids.id(installId) != ids.id(UUID()), "stable and distinct")
        #expect(PhoneIds(key: Data(repeating: 8, count: 32)).id(installId) != ids.id(installId), "keyed per brain")
        let text = String(decoding: try BrainJSON.encoder(timeZone: .gmt).encode(summary), as: UTF8.self)
        #expect(!text.contains(installId.uuidString) && !text.lowercased().contains(installId.uuidString.lowercased()))
        #expect(!text.contains("ha-user-fake"))
    }

    /// The snapshot's `account` (0.3 adds `paused` and `idle` beside today's `hint`).
    @Test func snapshotAccountMatchesItsFixture() throws {
        let encoded = try Self.encoded(AccountJSON(hint: nil, paused: true, idle: true))
        #expect(String(decoding: encoded, as: UTF8.self) == String(decoding: try Self.fixture("snapshot-account"),
                                                                    as: UTF8.self))
    }

    // MARK: - Role fails safe

    @Test func missingRoleIsSandbox() {
        #expect(BrainRole.from(environment: [:]) == .sandbox)
    }

    @Test func onlyTheExactProductionRoleIsProduction() {
        let key = BrainRole.environmentKey
        #expect(key == "HEARTH_BRAIN_ROLE")
        #expect(BrainRole.from(environment: [key: "production"]) == .production)
        #expect(BrainRole.from(environment: [key: "sandbox"]) == .sandbox)
        for unknown in ["", "Production", "PRODUCTION", " production", "prod", "live"] {
            #expect(BrainRole.from(environment: [key: unknown]) == .sandbox, "\(unknown)")
        }
        #expect(BrainRole.from(environment: ["OTHER": "production"]) == .sandbox)
    }

    @Test func roleLimits() {
        #expect(BrainRole.production.maxAccounts == 5 && !BrainRole.production.forcesTest)
        #expect(BrainRole.sandbox.maxAccounts == 1 && BrainRole.sandbox.forcesTest)
    }

    // MARK: - Account ids

    @Test func accountIdAcceptsCrockfordBase32() throws {
        for valid in ["acc_FAKE0001", "acc_0123ABCD", "acc_EFGHJKMN", "acc_PQRSTVWX", "acc_YZ000000"] {
            #expect(AccountId(rawValue: valid)?.rawValue == valid, "\(valid)")
        }
    }

    @Test func accountIdRejectsLowercaseAndAmbiguousLetters() {
        for invalid in ["acc_fake0001", "acc_FAKE000I", "acc_FAKE000L", "acc_FAKE000O", "acc_FAKE000U",
                        "acc_FAKE001", "acc_FAKE00001", "ACC_FAKE0001", "acc-FAKE0001", "FAKE0001", "",
                        "acc_FAKE0001\n", " acc_FAKE0001", "acc_FAKE00-1"] {
            #expect(AccountId(rawValue: invalid) == nil, "\(invalid)")
        }
    }

    @Test func randomAccountIdsAreValidAndDistinct() throws {
        let ids = (0..<200).map { _ in AccountId.random() }
        for id in ids { #expect(AccountId(rawValue: id.rawValue) == id) }
        #expect(Set(ids).count == ids.count)
    }

    @Test func decodingABadAccountIdThrows() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([AccountId].self, from: Data(#"["acc_fake0001"]"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try dashboardDecoder().decode(PhoneLink.self, from: Data(
                #"{"account":null,"accounts":[{"id":"acc_FAKE000O","nickname":"x"}],"bound":false,"canCreate":true}"#
                    .utf8))
        }
    }

    // MARK: - Records and lanes

    @Test func accountRecordRoundTrips() throws {
        let record = AccountRecord(
            id: AccountId.random(), nickname: "Main", test: true, state: .paused,
            bindings: [InstallBinding(installId: UUID(), deviceModel: nil, appVersion: nil, haUserId: nil, boundAt: t0)],
            createdAt: t0, lastSeenAt: t0 + 60)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(AccountRecord.self, from: encoder.encode(record)) == record)
    }

    @Test func lanesAreServedInOrderAndUnsetIsBackground() async {
        #expect(GateLane.offerWindow < .joinLeave && GateLane.joinLeave < .runRead && GateLane.runRead < .background)
        #expect(GateLane.allCases.sorted() == [.offerWindow, .joinLeave, .runRead, .background])
        #expect(GateLane.current == .background)
        await GateLane.$current.withValue(.offerWindow) {
            #expect(GateLane.current == .offerWindow)
        }
        #expect(GateLane.current == .background)
    }
}
