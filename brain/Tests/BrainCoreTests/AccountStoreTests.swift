import Foundation
import Testing
@testable import BrainCore

/// `accounts.json` and the account directories (spec §5): the role's limits, the one-to-one
/// phone binding, removal and the once-a-minute lastSeen flush.
@Suite("AccountStore")
struct AccountStoreTests {
    private func store(_ dir: URL, role: BrainRole = .production, clock: ManualClock? = nil) -> AccountStore {
        AccountStore(dataDirectory: dir, role: role, clock: clock ?? ManualClock(AccountTestSupport.start))
    }

    @Test("Creating past the role's maximum is refused (sandbox: the second; production: the sixth)",
          arguments: [BrainRole.sandbox, .production])
    func createRespectsRoleMax(role: BrainRole) async throws {
        let dir = try AccountTestSupport.migratedDirectory("max", role: role)
        let accounts = store(dir, role: role)
        _ = try await accounts.load()
        for index in 0..<role.maxAccounts {
            _ = try await accounts.create(nickname: "Account \(index)")
        }
        await #expect(throws: AccountStoreError.full) { try await accounts.create(nickname: "One too many") }
        #expect(try await accounts.load().count == role.maxAccounts)
        // The refusal left nothing behind: one directory per kept account.
        let made = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("accounts").path)
        #expect(made.count == role.maxAccounts)
    }

    @Test("Every sandbox account is test; no production account is")
    func sandboxAccountsAreTest() async throws {
        let sandbox = store(try AccountTestSupport.migratedDirectory("test", role: .sandbox), role: .sandbox)
        #expect(try await sandbox.create(nickname: "Test").test)
        let production = store(try AccountTestSupport.migratedDirectory("main"), role: .production)
        #expect(try await production.create(nickname: "Main").test == false)
    }

    @Test("An install binds to one account, and an account to one install")
    func bindOneToOne() async throws {
        let accounts = store(try AccountTestSupport.migratedDirectory("bind"))
        let a = try await accounts.create(nickname: "A").id
        let b = try await accounts.create(nickname: "B").id
        let phone = UUID(), other = UUID()

        try await accounts.bind(phone, to: a, model: "iPhone17,1", appVersion: "1.4.0", haUserId: "ha-user-1")
        #expect(await accounts.account(forInstall: phone) == a)
        #expect(await accounts.account(forInstall: other) == nil)

        await #expect(throws: AccountStoreError.alreadyBound(a)) {
            try await accounts.bind(other, to: a, model: nil, appVersion: nil, haUserId: nil)
        }
        await #expect(throws: AccountStoreError.installBound(a)) {
            try await accounts.bind(phone, to: b, model: nil, appVersion: nil, haUserId: nil)
        }
        let unknown = AccountId.random()
        await #expect(throws: AccountStoreError.unknown(unknown)) {
            try await accounts.bind(other, to: unknown, model: nil, appVersion: nil, haUserId: nil)
        }

        try await accounts.unbind(install: phone)
        #expect(await accounts.account(forInstall: phone) == nil)
        try await accounts.bind(other, to: a, model: nil, appVersion: nil, haUserId: nil)
        #expect(await accounts.account(forInstall: other) == a)
        // Unbinding an install that is not bound changes nothing.
        try await accounts.unbind(install: phone)
        #expect(await accounts.account(forInstall: other) == a)
    }

    @Test("A binding is kept with its phone's details and survives a restart")
    func bindingPersists() async throws {
        let dir = try AccountTestSupport.migratedDirectory("persist")
        let clock = ManualClock(AccountTestSupport.start)
        let first = store(dir, clock: clock)
        let id = try await first.create(nickname: "Main").id
        let phone = UUID()
        clock.advance(30)
        try await first.bind(phone, to: id, model: "iPhone17,1", appVersion: "1.4.0", haUserId: "ha-user-1")

        let reopened = store(dir)
        let records = try await reopened.load()
        #expect(records.count == 1)
        let binding = try #require(records.first?.bindings.first)
        #expect(binding == InstallBinding(installId: phone, deviceModel: "iPhone17,1", appVersion: "1.4.0",
                                          haUserId: "ha-user-1", boundAt: AccountTestSupport.start + 30))
        #expect(await reopened.account(forInstall: phone) == id)
        #expect(records.first?.createdAt == AccountTestSupport.start)
    }

    @Test("A phone's model and version are trimmed, capped and never control characters")
    func bindingDetailsAreCleaned() async throws {
        let accounts = store(try AccountTestSupport.migratedDirectory("clean"))
        let id = try await accounts.create(nickname: "Main").id
        try await accounts.bind(UUID(), to: id, model: "  iPhone\n17  ", appVersion: String(repeating: "9", count: 200),
                                haUserId: "   ")
        let binding = try #require(try await accounts.load().first?.bindings.first)
        #expect(binding.deviceModel == "iPhone17")
        #expect(binding.appVersion?.count == AccountStore.maxDetailLength)
        #expect(binding.haUserId == nil)
    }

    @Test("Removing an account deletes its directory and record, and frees its phone")
    func removeLeavesNoFiles() async throws {
        let dir = try AccountTestSupport.migratedDirectory("remove")
        let accounts = store(dir)
        let keep = try await accounts.create(nickname: "Keep").id
        let gone = try await accounts.create(nickname: "Gone").id
        let phone = UUID()
        try await accounts.bind(phone, to: gone, model: nil, appVersion: nil, haUserId: nil)
        let goneDir = await accounts.directory(for: gone)
        let vault = SealedCredentialStore(directory: goneDir, account: gone,
                                          master: try MasterKey.loadOrCreate(at: dir.appendingPathComponent("master.key")),
                                          secrets: SecretRegistry())
        try await vault.save(CpCredentials(email: "gone@example.invalid", password: "fixture-password"))
        try Data("{}".utf8).write(to: goneDir.appendingPathComponent("settings.json"))
        try FileManager.default.createDirectory(at: goneDir.appendingPathComponent("nested"),
                                                withIntermediateDirectories: true)

        try await accounts.remove(gone)

        #expect(!FileManager.default.fileExists(atPath: goneDir.path))
        #expect(try await accounts.load().map(\.id) == [keep])
        #expect(await accounts.account(forInstall: phone) == nil)
        #expect(try !AccountTestSupport.anyFile(under: dir, contains: gone.rawValue))
        #expect(try !AccountTestSupport.anyFile(under: dir, contains: phone.uuidString))
        #expect(try !AccountTestSupport.anyFile(under: dir, contains: phone.uuidString.lowercased()))
        await #expect(throws: AccountStoreError.unknown(gone)) { try await accounts.remove(gone) }
    }

    @Test("A directory left by a crash in remove or create is swept at load")
    func orphanDirectoryIsSweptAtLoad() async throws {
        let dir = try AccountTestSupport.migratedDirectory("orphan")
        let kept = try await store(dir).create(nickname: "Kept").id
        let orphan = try #require(AccountId(rawValue: "acc_0RPHAN00"))
        let orphanDir = dir.appendingPathComponent("accounts/\(orphan.rawValue)")
        try FileManager.default.createDirectory(at: orphanDir, withIntermediateDirectories: true)
        try Data("sealed".utf8).write(to: orphanDir.appendingPathComponent("credentials.sealed"))
        // Not an account id: never touched.
        let stranger = dir.appendingPathComponent("accounts/not-an-account")
        try FileManager.default.createDirectory(at: stranger, withIntermediateDirectories: true)

        #expect(try await store(dir).load().map(\.id) == [kept])
        #expect(!FileManager.default.fileExists(atPath: orphanDir.path))
        #expect(FileManager.default.fileExists(atPath: stranger.path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("accounts/\(kept.rawValue)").path))
    }

    @Test("A nickname follows the wire rule: 1 to 40 Characters after trimming, no control characters")
    func badNicknameIsRefused() async throws {
        #expect(AccountStore.maxNicknameLength == AccountCreateRequest.nicknameLength.upperBound)
        #expect(AccountStore.maxNicknameLength == 40)
        let accounts = store(try AccountTestSupport.migratedDirectory("nick"))
        for bad in ["", "   ", String(repeating: "x", count: 41), "  " + String(repeating: "x", count: 41), "Main\u{7}",
                    "Ma\nin"] {
            #expect(AccountCreateRequest.nickname(bad) == nil, "the wire refuses it too")
            await #expect(throws: AccountStoreError.badNickname) { try await accounts.create(nickname: bad) }
        }
        let made = try await accounts.create(nickname: "  Main  ")
        #expect(made.nickname == "Main")
        await #expect(throws: AccountStoreError.badNickname) {
            try await accounts.update(made.id, nickname: " ", state: nil)
        }
        // Exactly 40 after trimming; an emoji family (one Character, joined by U+200D) counts once.
        let forty = String(repeating: "x", count: 40)
        try await accounts.update(made.id, nickname: "  \(forty) \n", state: nil)
        #expect(try await accounts.load().first?.nickname == forty)
        let family = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", count: 40)
        #expect(family.count == 40)
        try await accounts.update(made.id, nickname: family, state: nil)
        #expect(try await accounts.load().first?.nickname == family)
        await #expect(throws: AccountStoreError.badNickname) {
            try await accounts.update(made.id, nickname: family + "x", state: nil)
        }
    }

    @Test("Update changes the nickname or the state and is kept")
    func updatePersists() async throws {
        let dir = try AccountTestSupport.migratedDirectory("update")
        let accounts = store(dir)
        let id = try await accounts.create(nickname: "Main").id
        try await accounts.update(id, nickname: "Owner", state: nil)
        try await accounts.update(id, nickname: nil, state: .paused)
        let record = try #require(try await store(dir).load().first)
        #expect(record.nickname == "Owner")
        #expect(record.state == .paused)
        let unknown = AccountId.random()
        await #expect(throws: AccountStoreError.unknown(unknown)) {
            try await accounts.update(unknown, nickname: "X", state: nil)
        }
    }

    @Test("lastSeenAt is flushed to disk at most once a minute")
    func touchFlushesAtMostOncePerMinute() async throws {
        let dir = try AccountTestSupport.migratedDirectory("touch")
        let clock = ManualClock(AccountTestSupport.start)
        let accounts = store(dir, clock: clock)
        let id = try await accounts.create(nickname: "Main").id
        func onDisk() async throws -> Date? { try await store(dir).load().first?.lastSeenAt }

        await accounts.touch(id, at: clock.now())
        #expect(try await onDisk() == AccountTestSupport.start)

        clock.advance(10)
        await accounts.touch(id, at: clock.now())
        #expect(try await onDisk() == AccountTestSupport.start)
        #expect(try await accounts.load().first?.lastSeenAt == AccountTestSupport.start + 10)

        clock.advance(51)
        await accounts.touch(id, at: clock.now())
        #expect(try await onDisk() == AccountTestSupport.start + 61)

        // An older time never moves lastSeenAt back; an unknown id is ignored.
        await accounts.touch(id, at: AccountTestSupport.start)
        await accounts.touch(AccountId.random(), at: clock.now())
        #expect(try await accounts.load().first?.lastSeenAt == AccountTestSupport.start + 61)

        // A later mutation writes the pending touch too.
        clock.advance(5)
        await accounts.touch(id, at: clock.now())
        try await accounts.update(id, nickname: "Main 2", state: nil)
        #expect(try await onDisk() == AccountTestSupport.start + 66)
    }

    @Test("Loading before the migration ran, or a damaged accounts.json, is an error and never overwritten")
    func loadRefusesMissingOrDamagedFile() async throws {
        let unmigrated = try AccountTestSupport.temporaryDirectory("unmigrated")
        await #expect(throws: BrainFileError.self) { try await store(unmigrated).load() }
        await #expect(throws: BrainFileError.self) { try await store(unmigrated).create(nickname: "Main") }
        #expect(!FileManager.default.fileExists(atPath: unmigrated.appendingPathComponent("accounts.json").path))

        let damaged = try AccountTestSupport.migratedDirectory("damaged")
        let file = damaged.appendingPathComponent("accounts.json")
        try Data("{not json".utf8).write(to: file)
        await #expect(throws: BrainFileError.self) { try await store(damaged).load() }
        await #expect(throws: BrainFileError.self) { try await store(damaged).create(nickname: "Main") }
        #expect(try Data(contentsOf: file) == Data("{not json".utf8))
    }

    @Test("accounts.json and each account directory are owner-only")
    func filesAreOwnerOnly() async throws {
        let dir = try AccountTestSupport.migratedDirectory("modes")
        let accounts = store(dir)
        let id = try await accounts.create(nickname: "Main").id
        #expect(try AccountTestSupport.mode(of: dir.appendingPathComponent("accounts.json")) == 0o600)
        #expect(try AccountTestSupport.mode(of: dir.appendingPathComponent("accounts")) == 0o700)
        #expect(try AccountTestSupport.mode(of: await accounts.directory(for: id)) == 0o700)
    }

    @Test("A second account with the same email (case and spaces aside) is refused")
    func duplicateEmailIsRefused() async throws {
        let dir = try AccountTestSupport.migratedDirectory("dupe")
        let accounts = store(dir)
        let master = try MasterKey.loadOrCreate(at: dir.appendingPathComponent("master.key"))
        let a = try await accounts.create(nickname: "A").id
        let b = try await accounts.create(nickname: "B").id
        let vaultA = SealedCredentialStore(directory: await accounts.directory(for: a), account: a, master: master,
                                           secrets: SecretRegistry())
        let vaultB = SealedCredentialStore(directory: await accounts.directory(for: b), account: b, master: master,
                                           secrets: SecretRegistry())
        try await vaultA.save(CpCredentials(email: "Owner@Example.invalid", password: "one"))

        await #expect(throws: AccountStoreError.duplicateEmail) {
            try await AccountStore.requireUniqueEmail("  owner@example.INVALID ", among: [vaultA])
        }
        try await AccountStore.requireUniqueEmail("friend@example.invalid", among: [vaultA, vaultB])
        try await AccountStore.requireUniqueEmail("owner@example.invalid", among: [vaultB])
    }

    @Test("The email check skips an unreadable account but passes on any other error")
    func requireUniqueEmailSkipsOnlyUnreadable() async throws {
        let dir = try AccountTestSupport.migratedDirectory("dupe-errors")
        let accounts = store(dir)
        let master = try MasterKey.loadOrCreate(at: dir.appendingPathComponent("master.key"))
        let a = try await accounts.create(nickname: "A").id
        let damaged = SealedCredentialStore(directory: await accounts.directory(for: a), account: a, master: master,
                                            secrets: SecretRegistry())
        try await damaged.save(CpCredentials(email: "owner@example.invalid", password: "one"))
        let sealed = (await accounts.directory(for: a)).appendingPathComponent(SealedCredentialStore.credentialsFile)
        try Data("damaged".utf8).write(to: sealed)
        await damaged.invalidateCache()
        try await AccountStore.requireUniqueEmail("owner@example.invalid", among: [damaged])

        let failing = FailingVault(error: BrainFileError.cannotRead(path: "/data/x", reason: "io"))
        await #expect(throws: BrainFileError.cannotRead(path: "/data/x", reason: "io")) {
            try await AccountStore.requireUniqueEmail("owner@example.invalid", among: [damaged, failing])
        }
    }

    @Test("accounts.json with more accounts than the role allows, or one install twice, is damaged",
          arguments: [BrainRole.sandbox, .production])
    func loadRefusesInconsistentFile(role: BrainRole) async throws {
        let fixture = try Data(contentsOf: AccountStorageTests.fixture)
        let dir = try AccountTestSupport.migratedDirectory("inconsistent", role: role)
        try fixture.write(to: dir.appendingPathComponent(AccountStore.fileName))
        if role == .sandbox {
            await #expect(throws: BrainFileError.self) { try await store(dir, role: role).load() }
        } else {
            #expect(try await store(dir, role: role).load().count == 2)
        }

        var records = try AccountStorageTests.records
        records[1].bindings = records[0].bindings
        let twice = try AccountTestSupport.migratedDirectory("twice", role: .production)
        try AccountStorage.encode(records).write(to: twice.appendingPathComponent(AccountStore.fileName))
        await #expect(throws: BrainFileError.self) { try await store(twice).load() }
    }

    @Test("Touch writes that keep failing are counted (no path, no id), and the count clears on success")
    func touchWriteFailuresAreCounted() async throws {
        let dir = try AccountTestSupport.migratedDirectory("touchfail")
        let clock = ManualClock(AccountTestSupport.start)
        let failing = WriteSwitch()
        let accounts = AccountStore(dataDirectory: dir, role: .production, clock: clock,
                                    writeFile: { data, url in try failing.write(data, url) })
        let id = try await accounts.create(nickname: "Main").id
        failing.fail = true
        for _ in 0..<3 {
            await accounts.touch(id, at: clock.now())
            clock.advance(61)
        }
        #expect(await accounts.touchWriteFailures == 3)
        failing.fail = false
        await accounts.touch(id, at: clock.now())
        #expect(await accounts.touchWriteFailures == 0)
        #expect(try await store(dir).load().first?.lastSeenAt == clock.now())
    }
}

/// A vault whose every read fails with `error`.
actor FailingVault: CredentialVault {
    let error: any Error
    init(error: any Error) { self.error = error }
    var revision: String { get throws { throw error } }
    func load() async throws -> CpCredentials? { throw error }
    func loadRevisioned() async throws -> (credentials: CpCredentials?, revision: String) { throw error }
    func save(_ c: CpCredentials) async throws -> Bool { throw error }
    func forget() throws { throw error }
    func invalidateCache() {}
}

/// `OwnerOnlyFile.write`, or a full disk while `fail` is set.
final class WriteSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var failing = false
    var fail: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func write(_ data: Data, _ url: URL) throws {
        if fail { throw BrainFileError.cannotWrite(path: url.path, errno: 28) }
        try OwnerOnlyFile.write(data, to: url)
    }
}
