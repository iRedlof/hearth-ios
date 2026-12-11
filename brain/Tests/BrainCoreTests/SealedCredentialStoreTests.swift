import Crypto
import Foundation
import Testing
@testable import BrainCore

/// Credentials at rest (spec §5): AES-GCM under a per-account data key wrapped by `master.key`,
/// the AAD binding the account id and the revision.
@Suite("SealedCredentialStore")
struct SealedCredentialStoreTests {
    static let email = "sealed.owner@example.invalid"
    static let password = "fixture-sealed-password-41"

    /// A data directory with one account directory and its vault.
    private struct Setup {
        let data: URL
        let directory: URL
        let account: AccountId
        let master: MasterKey
        let secrets = SecretRegistry()

        init(_ label: String, account: AccountId = AccountId.random()) throws {
            data = try AccountTestSupport.temporaryDirectory(label)
            self.account = account
            directory = data.appendingPathComponent("accounts/\(account.rawValue)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            master = try MasterKey.loadOrCreate(at: data.appendingPathComponent("master.key"))
        }

        func vault(account: AccountId? = nil, directory: URL? = nil) -> SealedCredentialStore {
            SealedCredentialStore(directory: directory ?? self.directory, account: account ?? self.account,
                                  master: master, secrets: secrets)
        }

        var sealedFile: URL { directory.appendingPathComponent(SealedCredentialStore.credentialsFile) }
        var keyFile: URL { directory.appendingPathComponent(SealedCredentialStore.dataKeyFile) }
    }

    private var credentials: CpCredentials { CpCredentials(email: Self.email, password: Self.password) }

    @Test("Saved credentials read back, from this store and a new one, with a revision per change")
    func sealedRoundTrip() async throws {
        let setup = try Setup("round")
        let vault = setup.vault()
        #expect(try await vault.load() == nil)
        #expect(try await vault.revision == "")

        #expect(try await vault.save(CpCredentials(email: "  \(Self.email) ", password: Self.password)))
        let first = try await vault.revision
        #expect(!first.isEmpty)
        let loaded = try #require(try await vault.load())
        #expect(loaded.email == Self.email)
        #expect(loaded.password == Self.password)

        #expect(try await vault.save(credentials) == false)
        #expect(try await vault.revision == first)

        let reopened = setup.vault()
        let pair = try await reopened.loadRevisioned()
        #expect(pair.credentials?.email == Self.email)
        #expect(pair.credentials?.password == Self.password)
        #expect(pair.revision == first)

        #expect(try await reopened.save(CpCredentials(email: Self.email, password: "changed")))
        let second = try await reopened.revision
        #expect(second != first)

        try await reopened.forget()
        #expect(try await reopened.load() == nil)
        let forgotten = try await reopened.revision
        #expect(forgotten != second && !forgotten.isEmpty)
        #expect(try await setup.vault().load() == nil)
        #expect(try await setup.vault().revision == forgotten)
    }

    @Test("Bad credentials are refused with a message that names no value")
    func invalidCredentialsAreRefused() async throws {
        let vault = try Setup("invalid").vault()
        await #expect(throws: CredentialStoreError.self) {
            try await vault.save(CpCredentials(email: "  ", password: Self.password))
        }
        do {
            try await vault.save(CpCredentials(email: Self.email, password: ""))
            Issue.record("an empty password was saved")
        } catch {
            #expect(!"\(error)".contains(Self.email))
        }
    }

    @Test("Any changed byte of the sealed file, or its revision, makes it unreadable")
    func tamperedCiphertextIsUnreadable() async throws {
        let setup = try Setup("tamper")
        try await setup.vault().save(credentials)
        let original = try Data(contentsOf: setup.sealedFile)
        let file = try JSONSerialization.jsonObject(with: original) as? [String: Any]
        let sealedText = try #require(file?["sealed"] as? String)
        let sealed = try #require(Data(base64Encoded: sealedText))

        for index in [0, 12, sealed.count / 2, sealed.count - 1] {
            var flipped = sealed
            flipped[index] ^= 0x01
            var changed = try #require(file)
            changed["sealed"] = flipped.base64EncodedString()
            try JSONSerialization.data(withJSONObject: changed).write(to: setup.sealedFile)
            await #expect(throws: CredentialStoreError.unreadable(path: setup.sealedFile.path)) {
                try await setup.vault().load()
            }
        }

        var otherRevision = try #require(file)
        otherRevision["revision"] = UUID().uuidString
        try JSONSerialization.data(withJSONObject: otherRevision).write(to: setup.sealedFile)
        await #expect(throws: CredentialStoreError.unreadable(path: setup.sealedFile.path)) {
            try await setup.vault().load()
        }

        try original.write(to: setup.sealedFile)
        #expect(try await setup.vault().load()?.password == Self.password)
    }

    @Test("Account A's files copied into account B's directory do not open as B's")
    func aadBindsAccount() async throws {
        let a = try Setup("aad")
        try await a.vault().save(credentials)
        let b = AccountId.random()
        let bDirectory = a.data.appendingPathComponent("accounts/\(b.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: bDirectory, withIntermediateDirectories: true)

        // Only the sealed file: B has no data key, so it cannot open.
        try FileManager.default.copyItem(at: a.sealedFile,
                                         to: bDirectory.appendingPathComponent(SealedCredentialStore.credentialsFile))
        let vaultB = a.vault(account: b, directory: bDirectory)
        await #expect(throws: CredentialStoreError.self) { try await vaultB.load() }

        // Both files: the same master key unwraps nothing for B, and the AAD names A.
        try FileManager.default.copyItem(at: a.keyFile,
                                         to: bDirectory.appendingPathComponent(SealedCredentialStore.dataKeyFile))
        await #expect(throws: CredentialStoreError.self) { try await a.vault(account: b, directory: bDirectory).load() }
        #expect(try await a.vault().load()?.email == Self.email)
    }

    @Test("Neither the email nor the password is on disk in the clear")
    func noPlaintextOnDisk() async throws {
        let setup = try Setup("plain")
        try await setup.vault().save(credentials)
        try await setup.vault().save(CpCredentials(email: Self.email, password: Self.password + "-2"))
        for needle in [Self.email, Self.password, "sealed.owner", Self.password + "-2"] {
            #expect(try !AccountTestSupport.anyFile(under: setup.data, contains: needle))
        }
        for name in [SealedCredentialStore.credentialsFile, SealedCredentialStore.dataKeyFile] {
            #expect(try AccountTestSupport.mode(of: setup.directory.appendingPathComponent(name)) == 0o600)
        }
        #expect(try AccountTestSupport.mode(of: setup.data.appendingPathComponent("master.key")) == 0o600)
    }

    @Test("Every seal draws a fresh nonce")
    func noncesAreFreshPerSeal() throws {
        let key = SymmetricKey(size: .bits256)
        let plaintext = Data("same plaintext".utf8)
        let aad = Data("same aad".utf8)
        let nonces = try (0..<200).map { _ in
            try SealedCredentialStore.seal(plaintext, key: key, aad: aad).prefix(12)
        }
        #expect(Set(nonces).count == nonces.count)
    }

    @Test("Saving the same credentials again after a change seals them under a new nonce")
    func resealUsesNewNonce() async throws {
        let setup = try Setup("reseal")
        let vault = setup.vault()
        try await vault.save(credentials)
        let first = try Data(contentsOf: setup.sealedFile)
        try await vault.save(CpCredentials(email: Self.email, password: "other"))
        try await vault.save(credentials)
        let third = try Data(contentsOf: setup.sealedFile)
        #expect(first != third)
    }

    @Test("The data key is written only wrapped, and the master key only in master.key")
    func dataKeyNeverWrittenUnwrapped() async throws {
        let setup = try Setup("wrapped")
        let vault = setup.vault()
        try await vault.save(credentials)
        let dataKey = try await vault.dataKeyBytesForTest()
        let masterBytes = setup.master.bytesForTest()
        let files = try AccountTestSupport.files(under: setup.data)
        for (path, contents) in files {
            #expect(contents.range(of: dataKey) == nil, "the data key in the clear in \(path)")
            #expect(contents.range(of: Data(dataKey.base64EncodedString().utf8)) == nil)
            if path != "master.key" {
                #expect(contents.range(of: masterBytes) == nil, "the master key in \(path)")
                #expect(contents.range(of: Data(masterBytes.base64EncodedString().utf8)) == nil)
            }
        }
        // The data key is kept across saves (the wrapped file does not change).
        let wrapped = try Data(contentsOf: setup.keyFile)
        try await vault.save(CpCredentials(email: Self.email, password: "another"))
        #expect(try Data(contentsOf: setup.keyFile) == wrapped)
    }

    @Test("The master key is created once, reused, never printed, and a damaged one is refused")
    func masterKeyLifecycle() throws {
        let dir = try AccountTestSupport.temporaryDirectory("master")
        let file = dir.appendingPathComponent("master.key")
        let created = try MasterKey.loadOrCreate(at: file)
        let reused = try MasterKey.loadOrCreate(at: file)
        #expect(created.bytesForTest() == reused.bytesForTest())
        #expect(created.bytesForTest().count == 32)
        #expect(try AccountTestSupport.mode(of: file) == 0o600)

        let bytes = created.bytesForTest()
        for text in ["\(created)", String(reflecting: created), String(describing: created)] {
            #expect(!text.contains(bytes.base64EncodedString()))
            #expect(!text.contains(bytes.map { String(format: "%02x", $0) }.joined()))
        }
        var dumped = ""
        dump(created, to: &dumped)
        #expect(!dumped.contains(bytes.base64EncodedString()))
        #expect(!dumped.contains(bytes.map { String(format: "%02x", $0) }.joined()))
        #expect(!dumped.contains("\(Array(bytes))"))

        try Data([1, 2, 3]).write(to: file)
        #expect(throws: BrainFileError.self) { try MasterKey.loadOrCreate(at: file) }
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
    }

    @Test("A different master key cannot open the account's credentials")
    func otherMasterKeyCannotOpen() async throws {
        let setup = try Setup("othermaster")
        try await setup.vault().save(credentials)
        let other = try MasterKey.loadOrCreate(at: setup.data.appendingPathComponent("other.key"))
        let vault = SealedCredentialStore(directory: setup.directory, account: setup.account, master: other,
                                          secrets: SecretRegistry())
        await #expect(throws: CredentialStoreError.self) { try await vault.load() }
        // Saving over it replaces the unreadable data key and credentials.
        try await vault.save(credentials)
        #expect(try await vault.load()?.password == Self.password)
    }

    @Test("Loading and saving register the email and password with the redactor first")
    func registersSecrets() async throws {
        let setup = try Setup("secrets")
        try await setup.vault().save(credentials)
        #expect(await setup.secrets.all().contains(Self.password))

        let fresh = SecretRegistry()
        let vault = SealedCredentialStore(directory: setup.directory, account: setup.account, master: setup.master,
                                          secrets: fresh)
        _ = try await vault.load()
        let known = await fresh.all()
        #expect(known.contains(Self.email) && known.contains(Self.password))
    }

    @Test("A removed account's directory is not recreated by a late save")
    func removedDirectoryIsNotRecreated() async throws {
        let setup = try Setup("late")
        let vault = setup.vault()
        try FileManager.default.removeItem(at: setup.directory)
        await #expect(throws: BrainFileError.self) { try await vault.save(credentials) }
        #expect(!FileManager.default.fileExists(atPath: setup.directory.path))
    }

    @Test("A damaged sealed file is refused, and invalidateCache rereads the file")
    func damagedFileIsRefused() async throws {
        let setup = try Setup("damaged")
        let vault = setup.vault()
        try await vault.save(credentials)
        try Data("not json".utf8).write(to: setup.sealedFile)
        #expect(try await vault.load()?.email == Self.email)
        await vault.invalidateCache()
        await #expect(throws: CredentialStoreError.unreadable(path: setup.sealedFile.path)) { try await vault.load() }
        do {
            _ = try await vault.load()
        } catch {
            #expect(!"\(error)".contains(Self.email) && !"\(error)".contains(Self.password))
        }
        // Forget and save replace a damaged file.
        try await vault.forget()
        #expect(try await vault.load() == nil)
    }

    @Test("Both stores are vaults, so the runtime swaps only the type")
    func bothStoresAreVaults() async throws {
        let setup = try Setup("vaults")
        let vaults: [any CredentialVault] = [
            CredentialStore(path: setup.data.appendingPathComponent("credentials.json"), secrets: SecretRegistry()),
            setup.vault(),
        ]
        for vault in vaults {
            #expect(try await vault.save(credentials))
            #expect(try await vault.loadRevisioned().credentials?.password == Self.password)
            try await vault.forget()
            await vault.invalidateCache()
            #expect(try await vault.load() == nil)
        }
    }

    @Test("A's sealed credentials do not open in B even beside B's own data key, nor when sealed under it for A")
    func credentialsAADBindsAccount() async throws {
        let a = try Setup("aad-cred")
        try await a.vault().save(credentials)
        let b = AccountId.random()
        let bDirectory = a.data.appendingPathComponent("accounts/\(b.rawValue)", isDirectory: true)
        try FileManager.default.createDirectory(at: bDirectory, withIntermediateDirectories: true)
        let vaultB = a.vault(account: b, directory: bDirectory)
        try await vaultB.save(CpCredentials(email: "b@example.invalid", password: "b-password"))
        let bSealed = bDirectory.appendingPathComponent(SealedCredentialStore.credentialsFile)

        // As asked: A's file beside B's data key.
        try FileManager.default.removeItem(at: bSealed)
        try FileManager.default.copyItem(at: a.sealedFile, to: bSealed)
        await vaultB.invalidateCache()
        await #expect(throws: CredentialStoreError.unreadable(path: bSealed.path)) { try await vaultB.load() }

        // The AAD alone: sealed under B's own data key, with A's account id in the AAD.
        let bKey = SymmetricKey(data: try await vaultB.dataKeyBytesForTest())
        let revision = UUID().uuidString
        let plaintext = Data(#"{"email":"a@example.invalid","password":"a-password"}"#.utf8)
        let forA = try SealedCredentialStore.seal(plaintext, key: bKey,
                                                 aad: Data("hearth-brain/credentials/v1|\(a.account.rawValue)|\(revision)".utf8))
        let file: [String: Any] = ["version": 1, "revision": revision, "sealed": forA.base64EncodedString()]
        try JSONSerialization.data(withJSONObject: file).write(to: bSealed)
        await vaultB.invalidateCache()
        await #expect(throws: CredentialStoreError.unreadable(path: bSealed.path)) { try await vaultB.load() }

        // The control: the same seal with B's id opens, so only the account id made the difference.
        let forB = try SealedCredentialStore.seal(plaintext, key: bKey,
                                                 aad: Data("hearth-brain/credentials/v1|\(b.rawValue)|\(revision)".utf8))
        let good: [String: Any] = ["version": 1, "revision": revision, "sealed": forB.base64EncodedString()]
        try JSONSerialization.data(withJSONObject: good).write(to: bSealed)
        await vaultB.invalidateCache()
        #expect(try await vaultB.load()?.email == "a@example.invalid")
    }

    @Test("Two store instances on one account never reuse a nonce")
    func noncesAreFreshAcrossInstances() async throws {
        let setup = try Setup("nonce2")
        let first = setup.vault(), second = setup.vault()
        var nonces: [Data] = []
        for round in 0..<20 {
            let vault = round.isMultiple(of: 2) ? first : second
            await vault.invalidateCache()
            try await vault.save(CpCredentials(email: Self.email, password: "password-\(round)"))
            let file = try JSONSerialization.jsonObject(with: try Data(contentsOf: setup.sealedFile)) as? [String: Any]
            let sealedText = try #require(file?["sealed"] as? String)
            nonces.append(try #require(Data(base64Encoded: sealedText)).prefix(12))
        }
        #expect(Set(nonces).count == nonces.count)
        // Both instances sealed under the one data key.
        #expect(try await first.dataKeyBytesForTest() == second.dataKeyBytesForTest())
    }

    @Test("Two first boots racing for master.key both end with the key that landed first")
    func masterKeyFirstBootRace() throws {
        let dir = try AccountTestSupport.temporaryDirectory("master-race")
        let file = dir.appendingPathComponent("master.key")
        let winner = Data((0..<32).map { UInt8($0) })
        let key = try MasterKey.loadOrCreate(at: file, beforePlacing: {
            try OwnerOnlyFile.write(winner, to: file)
        })
        #expect(key.bytesForTest() == winner)
        #expect(try Data(contentsOf: file) == winner)
        // No temporary is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["master.key"])
        #expect(try AccountTestSupport.mode(of: file) == 0o600)
    }
}
