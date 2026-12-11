import Foundation
import Testing
@testable import BrainCore

/// The pinned on-disk shape of `accounts.json` (Fixtures/storage-0.3/accounts.json), written the
/// same way by `AccountStore` and `Migration03`.
@Suite("AccountStorage")
struct AccountStorageTests {
    static let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/storage-0.3/accounts.json")

    static var records: [AccountRecord] {
        get throws {
            let start = AccountTestSupport.start
            let main = try #require(AccountId(rawValue: "acc_FAKE0001"))
            let friend = try #require(AccountId(rawValue: "acc_FAKE0002"))
            let phone = try #require(UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301"))
            return [
                AccountRecord(id: main, nickname: "Main", test: false, state: .active,
                              bindings: [InstallBinding(installId: phone, deviceModel: "iPhone17,1", appVersion: "1.4.0",
                                                        haUserId: "fixture-ha-user", boundAt: start + 30)],
                              createdAt: start, lastSeenAt: start + 300),
                AccountRecord(id: friend, nickname: "Friend", test: false, state: .paused, bindings: [],
                              createdAt: start + 60, lastSeenAt: nil),
            ]
        }
    }

    @Test("The records encode to the fixture byte for byte, and the fixture decodes to them")
    func storageFixtureRoundTrips() throws {
        let fixture = try Data(contentsOf: Self.fixture)
        #expect(try AccountStorage.encode(Self.records) == fixture)
        #expect(try AccountStorage.decode(fixture) == Self.records)
    }

    @Test("The store writes the fixture's shape, and the migration's empty list is the store's")
    func storeAndMigrationWriteTheSameShape() async throws {
        let dir = try AccountTestSupport.migratedDirectory("shape")
        let file = dir.appendingPathComponent(AccountStore.fileName)
        #expect(try Data(contentsOf: file) == AccountStorage.encode([]))
        #expect(try Data(contentsOf: file) == Data("[]".utf8))

        try Data(contentsOf: Self.fixture).write(to: file)
        let store = AccountStore(dataDirectory: dir, role: .production, clock: ManualClock(AccountTestSupport.start))
        #expect(try await store.load() == Self.records)
        // Any write re-encodes every record in the same shape.
        let main = try #require(try Self.records.first?.id)
        try await store.update(main, nickname: "Main", state: nil)
        #expect(try Data(contentsOf: file) == Data(contentsOf: Self.fixture))
        #expect(await store.account(forInstall: try #require(try Self.records.first?.bindings.first?.installId)) == main)
    }

    @Test("Only yyyy-MM-ddTHH:mm:ss±HH:MM dates are read", arguments: [
        "2026-12-10T12:00:00Z", "2026-12-10T12:00:00.5+00:00", "2026-12-10 12:00:00+00:00", "2026-02-30T12:00:00+00:00",
        "2026-12-10T24:00:00+00:00", "2026-12-10T12:00:00+0000", "2026-12-10T12:00:00+00:60", "818596800", "",
    ])
    func strictDates(text: String) {
        #expect(AccountStorage.parse(text) == nil)
    }

    @Test("A numeric offset other than +00:00 reads as the same instant")
    func otherOffsetsRead() {
        #expect(AccountStorage.parse("2026-12-10T04:00:00-08:00") == AccountTestSupport.start)
        #expect(AccountStorage.parse("2026-12-10T17:30:00+05:30") == AccountTestSupport.start)
        #expect(AccountStorage.format(AccountTestSupport.start + 0.9) == "2026-12-10T12:00:00+00:00")
    }

    @Test("An uppercase install id, or a date with Z, is a damaged file")
    func strictFileIsRefused() throws {
        let fixture = try String(contentsOf: Self.fixture, encoding: .utf8)
        let upper = fixture.replacingOccurrences(of: "3f2504e0-4f89-41d3-9a0c-0305e82c3301",
                                                 with: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")
        #expect(throws: DecodingError.self) { try AccountStorage.decode(Data(upper.utf8)) }
        let zulu = fixture.replacingOccurrences(of: "2026-12-10T12:00:00+00:00", with: "2026-12-10T12:00:00Z")
        #expect(throws: DecodingError.self) { try AccountStorage.decode(Data(zulu.utf8)) }
    }
}
