import Foundation
import Testing
@testable import BrainCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The first 0.3 boot on a 0.2.15 `/data` (spec §8.5, ruling M5): the single-account files are
/// archived in `legacy-0.2/`, the credentials, session and push tokens are deleted, the IP-level
/// DataDome history moves to `gate.json`, and no account is created. Crash-safe and idempotent.
@Suite("Migration03")
struct Migration03Tests {
    /// The fake values in Fixtures/data-0.2.15 that must not survive anywhere.
    static let fixtureSecrets = [
        "fixture.owner@example.invalid", "fixture-password-not-real", "fixture-password-tmp-left-by-a-crash",
        "fixture-auth-session-cookie", "fixture-coulomb-sess-cookie", "fixture-datadome-cookie",
        "fixture-coulomb-sess-tmp-cookie", "fixture-alert-token-0001", "fixture-activity-token-0001",
    ]

    /// What a migrated fixture holds, besides the archive.
    static let rootAfter: Set<String> = ["accounts.json", "apns-key.json", "gate.json", "options.json", "secret"]
    static let archived: Set<String> = [
        "brain.sqlite", "brain.sqlite-shm", "brain.sqlite-wal", "device.json", "owner-answer.json", "run.json.ended",
        "settings.json", "signin.json",
    ]

    /// The fixture's signin.json: blocked twice in a row, held until 14:00Z, two sign-ins in the hour.
    static let expectedHistory = Migration03.IpHistory(
        dataDomeBlocks: 2,
        holdUntil: Date(timeIntervalSinceReferenceDate: 818_604_000),
        holdLength: 7200,
        overrideUsed: false,
        signInsAt: [Date(timeIntervalSinceReferenceDate: 818_593_200),
                    Date(timeIntervalSinceReferenceDate: 818_596_800)],
        historyHoldUntil: nil,
        historyLost: false)

    @Test("A 0.2.15 /data is archived, its secrets deleted, its IP history kept, and no account created")
    func migrationFrom0215() async throws {
        let dir = try AccountTestSupport.copyOf0215("m0215")
        let outcome = try Migration03.run(dataDirectory: dir, role: .production)
        // credentials.json, session.json, push-tokens.json and the two secret temporaries.
        #expect(outcome == .archived(removedSecrets: 5))
        try Self.expectMigratedFixture(dir)
        #expect(try await AccountStore(dataDirectory: dir, role: .production,
                                       clock: ManualClock(AccountTestSupport.start)).load().isEmpty)
    }

    @Test("The sandbox migrates the same way")
    func sandboxMigratesTheSame() throws {
        let production = try AccountTestSupport.copyOf0215("mprod")
        let sandbox = try AccountTestSupport.copyOf0215("msandbox")
        _ = try Migration03.run(dataDirectory: production, role: .production)
        #expect(try Migration03.run(dataDirectory: sandbox, role: .sandbox) == .archived(removedSecrets: 5))
        try Self.expectMigratedFixture(sandbox)
        #expect(try AccountTestSupport.files(under: sandbox) == AccountTestSupport.files(under: production))
    }

    @Test("A second run changes nothing")
    func secondRunIsAlreadyMigrated() throws {
        let dir = try AccountTestSupport.copyOf0215("again")
        _ = try Migration03.run(dataDirectory: dir, role: .production)
        let after = try AccountTestSupport.files(under: dir)
        #expect(try Migration03.run(dataDirectory: dir, role: .production) == .alreadyMigrated)
        #expect(try AccountTestSupport.files(under: dir) == after)
    }

    @Test("A new /data (or one with only the add-on's own files) just gets an empty accounts.json")
    func freshDataDirectory() throws {
        let empty = try AccountTestSupport.temporaryDirectory("fresh")
        #expect(try Migration03.run(dataDirectory: empty, role: .sandbox) == .fresh)
        #expect(try AccountTestSupport.files(under: empty) == ["accounts.json": Data("[]".utf8)])
        #expect(try AccountTestSupport.mode(of: empty.appendingPathComponent("accounts.json")) == 0o600)
        #expect(try Migration03.run(dataDirectory: empty, role: .sandbox) == .alreadyMigrated)

        let addOnOnly = try AccountTestSupport.temporaryDirectory("fresh-addon")
        for name in ["options.json", "secret", "apns-key.json"] {
            try FileManager.default.copyItem(at: AccountTestSupport.fixture0215.appendingPathComponent(name),
                                             to: addOnOnly.appendingPathComponent(name))
        }
        #expect(try Migration03.run(dataDirectory: addOnOnly, role: .production) == .fresh)
        #expect(Set(try AccountTestSupport.files(under: addOnOnly).keys)
            == ["accounts.json", "options.json", "secret", "apns-key.json"])
    }

    @Test("A crash before any file operation, at every step, reruns to the same end state")
    func migrationCrashMidMoveReruns() throws {
        let reference = try AccountTestSupport.copyOf0215("ref")
        let counter = FaultPlan(failAt: nil)
        _ = try Migration03.run(dataDirectory: reference, role: .production, io: counter.io)
        let expected = try AccountTestSupport.files(under: reference)
        let expectedDirectories = AccountTestSupport.directories(under: reference)
        let operations = counter.count
        #expect(operations > 30, "the fault sweep covers every step (\(operations) operations)")

        for failAt in 0..<operations {
            let dir = try AccountTestSupport.copyOf0215("crash\(failAt)")
            let plan = FaultPlan(failAt: failAt)
            #expect(throws: FaultPlan.Crash.self, "operation \(failAt)") {
                try Migration03.run(dataDirectory: dir, role: .production, io: plan.io)
            }
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("accounts.json").path),
                    "accounts.json is written last (operation \(failAt))")
            // Nothing secret ever reached the archive, even half-way.
            for staging in [Migration03.stagingName, Migration03.archiveName] {
                let archive = dir.appendingPathComponent(staging)
                for secret in Self.fixtureSecrets {
                    #expect(try !AccountTestSupport.anyFile(under: archive, contains: secret))
                }
            }

            let outcome = try Migration03.run(dataDirectory: dir, role: .production)
            guard case .archived = outcome else {
                Issue.record("operation \(failAt): rerun gave \(outcome)")
                continue
            }
            #expect(try AccountTestSupport.files(under: dir) == expected, "operation \(failAt)")
            #expect(AccountTestSupport.directories(under: dir) == expectedDirectories, "operation \(failAt)")
        }
    }

    @Test("A crash in one rerun and then another still converges")
    func repeatedCrashesConverge() throws {
        let reference = try AccountTestSupport.copyOf0215("ref2")
        _ = try Migration03.run(dataDirectory: reference, role: .production)
        let expected = try AccountTestSupport.files(under: reference)
        for (first, second) in [(3, 0), (10, 5), (20, 2), (25, 1), (31, 0)] {
            let dir = try AccountTestSupport.copyOf0215("twice\(first)")
            _ = try? Migration03.run(dataDirectory: dir, role: .production, io: FaultPlan(failAt: first).io)
            _ = try? Migration03.run(dataDirectory: dir, role: .production, io: FaultPlan(failAt: second).io)
            _ = try Migration03.run(dataDirectory: dir, role: .production)
            #expect(try AccountTestSupport.files(under: dir) == expected, "faults at \(first) then \(second)")
        }
    }

    @Test("A secret file found after the migration is removed on the next boot")
    func strayRootSecretsAreRemoved() throws {
        let dir = try AccountTestSupport.copyOf0215("stray")
        _ = try Migration03.run(dataDirectory: dir, role: .production)
        let after = try AccountTestSupport.files(under: dir)
        for name in Migration03.secretNames {
            try FileManager.default.copyItem(at: AccountTestSupport.fixture0215.appendingPathComponent(name),
                                             to: dir.appendingPathComponent(name))
        }
        #expect(try Migration03.run(dataDirectory: dir, role: .production) == .alreadyMigrated)
        #expect(try AccountTestSupport.files(under: dir) == after)
    }

    @Test("A damaged or missing signin.json is carried as lost history")
    func damagedSignInIsLostHistory() throws {
        let damaged = try AccountTestSupport.copyOf0215("lost")
        try Data("{damaged".utf8).write(to: damaged.appendingPathComponent("signin.json"))
        _ = try Migration03.run(dataDirectory: damaged, role: .production)
        let lost = try #require(try Migration03.IpHistory.read(gateFile: damaged.appendingPathComponent("gate.json")))
        #expect(lost.historyLost)
        #expect(lost.signInsAt.isEmpty && lost.dataDomeBlocks == 0 && lost.holdUntil == nil)
        // The damaged file is still archived as it was.
        #expect(try Data(contentsOf: damaged.appendingPathComponent("legacy-0.2/signin.json")) == Data("{damaged".utf8))

        let missing = try AccountTestSupport.copyOf0215("missing")
        try FileManager.default.removeItem(at: missing.appendingPathComponent("signin.json"))
        _ = try Migration03.run(dataDirectory: missing, role: .production)
        #expect(try Migration03.IpHistory.read(gateFile: missing.appendingPathComponent("gate.json"))?.historyLost == true)
    }

    @Test("A signin.json written before the block hold, with plain-date stamps and a lost-history hold, still carries")
    func olderSignInShapeCarries() throws {
        let dir = try AccountTestSupport.copyOf0215("older")
        let older = """
            {"credentialsRevision":"r","holdUntil":818600000,"machine":{"accountLapsed":false,\
            "attempts":[818590000],"failuresInARow":0,"health":"signedIn","lastAttemptID":1},"version":1}
            """
        try Data(older.utf8).write(to: dir.appendingPathComponent("signin.json"))
        _ = try Migration03.run(dataDirectory: dir, role: .production)
        let history = try #require(try Migration03.IpHistory.read(gateFile: dir.appendingPathComponent("gate.json")))
        #expect(history == Migration03.IpHistory(
            dataDomeBlocks: 0, holdUntil: nil, holdLength: nil, overrideUsed: false,
            signInsAt: [Date(timeIntervalSinceReferenceDate: 818_590_000)],
            historyHoldUntil: Date(timeIntervalSinceReferenceDate: 818_600_000), historyLost: false))
    }

    @Test("gate.json's IP history is read past any keys the gate adds beside it")
    func ipHistoryReadsPastOtherKeys() throws {
        let dir = try AccountTestSupport.temporaryDirectory("gatekeys")
        let file = dir.appendingPathComponent("gate.json")
        #expect(try Migration03.IpHistory.read(gateFile: file) == nil)
        let encoded = try AccountStorage.encoder().encode(["legacy": Self.expectedHistory])
        var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["breakerStep"] = 3
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        #expect(try Migration03.IpHistory.read(gateFile: file) == Self.expectedHistory)
        try Data(#"{"breakerStep":3}"#.utf8).write(to: file)
        #expect(try Migration03.IpHistory.read(gateFile: file) == nil)
    }

    @Test("The fixture and the migration use the file names 0.2.15 writes")
    func fixtureUsesTodaysFileNames() throws {
        let paths = RuntimePaths(directory: URL(fileURLWithPath: "/data"))
        let runtime = [paths.session, paths.signIn, paths.signInAside, paths.settings, paths.settingsAside,
                       paths.settingsUnsaved, paths.settingsNewer, paths.run, paths.runAside, paths.runEnded,
                       paths.runNewer, paths.ownerAnswer].map(\.lastPathComponent)
        // main.swift (credentials, device, database) and PushCenter (tokens).
        let others = ["credentials.json", "device.json", "brain.sqlite", "brain.sqlite-wal", "brain.sqlite-shm",
                      "push-tokens.json"]
        let known = Set(Migration03.secretNames + Migration03.archivedNames)
        for name in runtime + others {
            #expect(known.contains(name), "\(name) is a 0.2.15 file the migration does not know")
        }
        #expect(Set(Migration03.secretNames) == ["credentials.json", "session.json", "push-tokens.json"])
        #expect(Migration03.keptAtRoot == ["options.json", "secret", "apns-key.json"])

        for name in try FileManager.default.contentsOfDirectory(atPath: AccountTestSupport.fixture0215.path) {
            let base = BrainDataDirectory.isTemporaryName(name)
                ? String(name[..<name.range(of: OwnerOnlyFile.temporaryMarker, options: .backwards)!.lowerBound])
                : name
            #expect(known.contains(base) || Migration03.keptAtRoot.contains(base), "unknown fixture file \(name)")
        }
        // The fixture's signin.json is in today's exact shape.
        guard case .loaded = RuntimeFiles.loadSignIn(AccountTestSupport.fixture0215.appendingPathComponent("signin.json"))
        else {
            Issue.record("the fixture signin.json does not load as 0.2.15's SignInState")
            return
        }
    }

    @Test("Every per-account secret file and master.key is excluded from backups by both add-ons")
    func backupExcludesEveryAccountSecret() throws {
        let account = "accounts/acc_7K3M9Q2D/"
        let secretNames = [SealedCredentialStore.credentialsFile, SealedCredentialStore.dataKeyFile, "session.json",
                           "push-tokens.json", "brain.sqlite", "brain.sqlite-wal", "brain.sqlite-shm"]
        let temporary = OwnerOnlyFile.temporaryMarker + "3F2504E0-4F89-41D3-9A0C-0305E82C3301"
        let secrets = secretNames.flatMap { [account + $0, account + $0 + temporary] }
            + [MasterKey.fileName, MasterKey.fileName + temporary]
        let kept = ["signin.json", "device.json", "settings.json", "run.json"].map { account + $0 }
            + ["accounts.json", "gate.json", "legacy-0.2/signin.json", "legacy-0.2/device.json"]

        for addOn in ["hearth_brain", "hearth_brain_sandbox"] {
            let config = AccountTestSupport.repositoryRoot.appendingPathComponent("ha/\(addOn)/config.yaml")
            guard let text = try? String(contentsOf: config, encoding: .utf8) else {
                Issue.record("ha/\(addOn)/config.yaml is missing (Lane E adds the sandbox add-on)")
                continue
            }
            let globs = Self.backupExcludes(in: text)
            for path in secrets {
                #expect(globs.contains { Self.pathMatches(path, glob: $0) },
                        "ha/\(addOn): \(path) is not excluded from backups")
            }
            for path in kept {
                #expect(!globs.contains { Self.pathMatches(path, glob: $0) }, "ha/\(addOn): \(path) is excluded")
            }
        }
    }

    /// A 0.3 /data rolled back to 0.2.15 for a while: that brain wrote a new signin.json,
    /// settings.json and credentials, and the gate kept its own key in gate.json.
    static func rolledBack(_ label: String) async throws -> (dir: URL, accounts: Data) {
        let dir = try AccountTestSupport.copyOf0215(label)
        _ = try Migration03.run(dataDirectory: dir, role: .production)
        let store = AccountStore(dataDirectory: dir, role: .production, clock: ManualClock(AccountTestSupport.start))
        _ = try await store.create(nickname: "Main")
        let gate = dir.appendingPathComponent("gate.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: gate)) as? [String: Any])
        object["breakerStep"] = 3
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: gate)
        let fixture = AccountTestSupport.fixture0215
        let newer = try String(contentsOf: fixture.appendingPathComponent("signin.json"), encoding: .utf8)
            .replacingOccurrences(of: #""blocks":2"#, with: #""blocks":3"#)
        try Data(newer.utf8).write(to: dir.appendingPathComponent("signin.json"))
        try Data(#"{"acceptMode":"rightAway","alerts":{},"version":1,"watchOnly":false}"#.utf8)
            .write(to: dir.appendingPathComponent("settings.json"))
        for name in ["credentials.json", "session.json"] {
            try FileManager.default.copyItem(at: fixture.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
        return (dir, try Data(contentsOf: dir.appendingPathComponent(AccountStore.fileName)))
    }

    @Test("Upgrading again after a rollback re-archives with the rollback's files winning, keeping the accounts")
    func rollbackThenReupgrade() async throws {
        let (dir, accounts) = try await Self.rolledBack("rollback")
        let fixture = AccountTestSupport.fixture0215
        #expect(try Migration03.run(dataDirectory: dir, role: .production) == .archived(removedSecrets: 2))

        #expect(try Data(contentsOf: dir.appendingPathComponent(AccountStore.fileName)) == accounts)
        let files = try AccountTestSupport.files(under: dir)
        #expect(files["legacy-0.2/signin.json"].map { String(decoding: $0, as: UTF8.self) }?.contains(#""blocks":3"#) == true)
        #expect(files["legacy-0.2/settings.json"].map { String(decoding: $0, as: UTF8.self) }?.contains("false") == true)
        #expect(files["legacy-0.2/device.json"] == (try Data(contentsOf: fixture.appendingPathComponent("device.json"))))
        #expect(files["legacy-0.2/run.json.ended"] != nil)
        for name in ["signin.json", "settings.json", "credentials.json", "session.json"] {
            #expect(files[name] == nil, "\(name) left at the root")
        }
        #expect(!files.keys.contains { $0.hasPrefix(Migration03.stagingName) || $0.hasPrefix(Migration03.replacedName) })
        for secret in Self.fixtureSecrets {
            #expect(try !AccountTestSupport.anyFile(under: dir, contains: secret), "\(secret) survived")
        }
        let gate = dir.appendingPathComponent("gate.json")
        #expect(try Migration03.IpHistory.read(gateFile: gate)?.dataDomeBlocks == 3)
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: gate)) as? [String: Any]
        #expect(object?["breakerStep"] as? Int == 3, "the gate's own state is kept")
        #expect(try Migration03.run(dataDirectory: dir, role: .production) == .alreadyMigrated)
    }

    @Test("A crash at every step of a re-upgrade reruns to the same end state")
    func rollbackReupgradeCrashReruns() async throws {
        let (reference, _) = try await Self.rolledBack("rb-ref")
        let counter = FaultPlan(failAt: nil)
        _ = try Migration03.run(dataDirectory: reference, role: .production, io: counter.io)
        let expected = try AccountTestSupport.files(under: reference)
        let expectedDirectories = AccountTestSupport.directories(under: reference)
        for failAt in 0..<counter.count {
            let (dir, accounts) = try await Self.rolledBack("rb-crash\(failAt)")
            #expect(throws: FaultPlan.Crash.self) {
                try Migration03.run(dataDirectory: dir, role: .production, io: FaultPlan(failAt: failAt).io)
            }
            #expect(try Data(contentsOf: dir.appendingPathComponent(AccountStore.fileName)) == accounts)
            for staging in [Migration03.stagingName, Migration03.archiveName, Migration03.replacedName] {
                for secret in Self.fixtureSecrets {
                    #expect(try !AccountTestSupport.anyFile(under: dir.appendingPathComponent(staging), contains: secret))
                }
            }
            _ = try Migration03.run(dataDirectory: dir, role: .production)
            // The account directory's name is random per copy; compare everything else.
            #expect(try Self.withoutAccounts(AccountTestSupport.files(under: dir)) == Self.withoutAccounts(expected),
                    "operation \(failAt)")
            #expect(AccountTestSupport.directories(under: dir).filter { !$0.hasPrefix("accounts") }
                == expectedDirectories.filter { !$0.hasPrefix("accounts") }, "operation \(failAt)")
        }
    }

    @Test("Temporaries a crash left beside gate.json and accounts.json are removed on the rerun")
    func leftoverTemporariesAreSwept() throws {
        let reference = try AccountTestSupport.copyOf0215("tmp-ref")
        _ = try Migration03.run(dataDirectory: reference, role: .production)
        let expected = try AccountTestSupport.files(under: reference)

        // Crashed inside the gate.json write: its temporary is there, nothing after it happened.
        let dir = try AccountTestSupport.copyOf0215("tmp-crash")
        _ = try? Migration03.run(dataDirectory: dir, role: .production, io: FaultPlan(failAt: 19).io)
        let leftovers = ["gate.json", "accounts.json"].map { $0 + OwnerOnlyFile.temporaryMarker + UUID().uuidString }
        for name in leftovers { try Data("partial".utf8).write(to: dir.appendingPathComponent(name)) }
        #expect(try Migration03.run(dataDirectory: dir, role: .production) == .archived(removedSecrets: 5))
        #expect(try AccountTestSupport.files(under: dir) == expected)

        // Crashed inside the last write of a migration that had finished everything else.
        let late = try AccountTestSupport.copyOf0215("tmp-late")
        _ = try Migration03.run(dataDirectory: late, role: .production)
        try FileManager.default.removeItem(at: late.appendingPathComponent(AccountStore.fileName))
        try Data("[".utf8).write(to: late.appendingPathComponent(leftovers[1]))
        _ = try Migration03.run(dataDirectory: late, role: .production)
        #expect(try AccountTestSupport.files(under: late) == expected)

        // And after the migration (a crash in a later accounts.json write).
        try Data("partial".utf8).write(to: late.appendingPathComponent(leftovers[1]))
        #expect(try Migration03.run(dataDirectory: late, role: .production) == .alreadyMigrated)
        #expect(try AccountTestSupport.files(under: late) == expected)
    }

    static func withoutAccounts(_ files: [String: Data]) -> [String: Data] {
        files.filter { !$0.key.hasPrefix("accounts/") && $0.key != AccountStore.fileName }
    }

    // MARK: - Helpers

    static func expectMigratedFixture(_ dir: URL) throws {
        let files = try AccountTestSupport.files(under: dir)
        let fixture = try AccountTestSupport.files(under: AccountTestSupport.fixture0215)
        #expect(Set(files.keys) == rootAfter.union(archived.map { "legacy-0.2/\($0)" }))
        #expect(AccountTestSupport.directories(under: dir) == ["legacy-0.2"])
        #expect(files["accounts.json"] == Data("[]".utf8))
        for name in archived {
            #expect(files["legacy-0.2/\(name)"] == fixture[name], "legacy-0.2/\(name) is the original")
        }
        for name in ["options.json", "secret", "apns-key.json"] {
            #expect(files[name] == fixture[name], "\(name) stays at the root untouched")
        }
        for secret in fixtureSecrets {
            #expect(try !AccountTestSupport.anyFile(under: dir, contains: secret), "\(secret) survived")
        }
        for path in files.keys {
            #expect(try AccountTestSupport.mode(of: dir.appendingPathComponent(path)) == 0o600, "\(path) is 0600")
        }
        #expect(try AccountTestSupport.mode(of: dir.appendingPathComponent("legacy-0.2")) == 0o700)
        #expect(try Migration03.IpHistory.read(gateFile: dir.appendingPathComponent("gate.json")) == expectedHistory)
    }

    /// The `backup_exclude` list of an add-on config.yaml.
    static func backupExcludes(in yaml: String) -> [String] {
        var globs: [String] = []
        var inList = false
        for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("backup_exclude:") {
                inList = true
                continue
            }
            guard inList else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") || trimmed.isEmpty { continue }
            guard trimmed.hasPrefix("- ") else { break }
            globs.append(trimmed.dropFirst(2).trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")))
        }
        return globs
    }

    /// The Supervisor's rule (`PurePath.match`): a relative glob matches the path's last
    /// components, one component per glob part, `*` never crossing a `/`.
    static func pathMatches(_ path: String, glob: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        let globParts = glob.split(separator: "/").map(String.init)
        guard globParts.count <= parts.count else { return false }
        return zip(parts.suffix(globParts.count), globParts).allSatisfy { part, pattern in
            fnmatch(pattern, part, 0) == 0
        }
    }
}

/// Fails the `failAt`th file operation (0-based) with `Crash`, as a crash just before it would:
/// every earlier operation has happened, nothing later has.
final class FaultPlan: @unchecked Sendable {
    struct Crash: Error {}

    private let lock = NSLock()
    private var done = 0
    let failAt: Int?

    init(failAt: Int?) { self.failAt = failAt }

    var count: Int { lock.withLock { done } }

    private func tick() throws {
        try lock.withLock {
            if done == failAt { throw Crash() }
            done += 1
        }
    }

    var io: MigrationIO {
        let system = MigrationIO.system
        return MigrationIO(
            read: { [self] url in try tick(); return try system.read(url) },
            write: { [self] data, url in try tick(); try system.write(data, url) },
            remove: { [self] url in try tick(); try system.remove(url) },
            makeDirectory: { [self] url in try tick(); try system.makeDirectory(url) },
            move: { [self] from, to in try tick(); try system.move(from, to) },
            list: { [self] url in try tick(); return try system.list(url) })
    }
}
