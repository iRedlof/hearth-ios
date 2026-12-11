import Crypto
import Foundation

/// One account's ChargePoint email and password at rest (spec §5), in its own directory:
/// - `dek.wrapped`: the account's random 256-bit data key, sealed by `MasterKey` (AAD: the account id).
/// - `credentials.sealed`: `{version, revision, sealed}`, the email and password sealed with
///   AES-GCM under the data key (AAD: the account id and the revision). After "Forget" it has a
///   revision and no `sealed`.
///
/// Every seal draws a fresh random nonce. Files are written by `OwnerOnlyFile` (0600, atomic). The
/// email and password are registered with the `SecretRegistry` before any load or save returns,
/// and no error or description carries them. A file that does not open (damaged, changed, sealed
/// for another account or under another master key) is refused as `unreadable`, never read as
/// "no credentials"; the owner saves them again, which replaces it.
public actor SealedCredentialStore: CredentialVault {
    public static let credentialsFile = "credentials.sealed"
    public static let dataKeyFile = "dek.wrapped"
    static let fileVersion = 1

    enum SealError: Error { case noCombinedForm, badLength }

    private let account: AccountId
    private let master: MasterKey
    private let secrets: SecretRegistry
    private let sealedURL: URL
    private let dataKeyURL: URL
    private var cached: Opened?
    private var dataKey: SymmetricKey?

    /// `directory` is the account's own (`AccountStore.directory(for:)`). It is never created
    /// here: a removed account's directory stays removed.
    public init(directory: URL, account: AccountId, master: MasterKey, secrets: SecretRegistry) {
        self.account = account
        self.master = master
        self.secrets = secrets
        sealedURL = directory.appendingPathComponent(Self.credentialsFile)
        dataKeyURL = directory.appendingPathComponent(Self.dataKeyFile)
    }

    public var revision: String {
        get throws { try opened().revision }
    }

    public func load() async throws -> CpCredentials? {
        try await loadRevisioned().credentials
    }

    public func loadRevisioned() async throws -> (credentials: CpCredentials?, revision: String) {
        let current = try opened()
        guard let credentials = current.credentials else { return (nil, current.revision) }
        await secrets.add(credentials: [credentials.email, credentials.password])
        return (credentials, current.revision)
    }

    @discardableResult
    public func save(_ c: CpCredentials) async throws -> Bool {
        let clean = try CredentialStore.validated(c)
        await secrets.add(credentials: [clean.email, clean.password])
        // `try?`: an unreadable file only means "not the same credentials"; it is replaced below.
        if let saved = try? opened().credentials, saved.email == clean.email, saved.password == clean.password {
            return false
        }
        let key = try dataKeyForSaving()
        let revision = UUID().uuidString
        let plaintext = try JSONEncoder().encode(Plaintext(email: clean.email, password: clean.password))
        let sealed = try Self.seal(plaintext, key: key, aad: aad(revision: revision))
        try write(SealedFile(version: Self.fileVersion, revision: revision, sealed: sealed))
        cached = Opened(revision: revision, credentials: clean)
        return true
    }

    public func forget() throws {
        let revision = UUID().uuidString
        try write(SealedFile(version: Self.fileVersion, revision: revision, sealed: nil))
        cached = Opened(revision: revision, credentials: nil)
    }

    public func invalidateCache() {
        cached = nil
        dataKey = nil
    }

    // MARK: - AES-GCM

    /// `plaintext` sealed under `key` with a fresh random 96-bit nonce: nonce ‖ ciphertext ‖ tag.
    static func seal(_ plaintext: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(), authenticating: aad)
            .combined else { throw SealError.noCombinedForm }
        return combined
    }

    static func open(_ combined: Data, key: SymmetricKey, aad: Data) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key, authenticating: aad)
    }

    private func aad(revision: String) -> Data {
        Data("hearth-brain/credentials/v1|\(account.rawValue)|\(revision)".utf8)
    }

    // MARK: - Files

    private struct Opened {
        let revision: String
        let credentials: CpCredentials?
    }

    /// `credentials.sealed`. `sealed` is base64 (JSONEncoder's default for `Data`).
    private struct SealedFile: Codable {
        let version: Int
        let revision: String
        let sealed: Data?
    }

    private struct WrappedKeyFile: Codable {
        let version: Int
        let wrapped: Data
    }

    /// The sealed plaintext. Private, so `CpCredentials` stays non-`Codable`.
    private struct Plaintext: Codable {
        let email: String
        let password: String
    }

    private var unreadable: CredentialStoreError { .unreadable(path: sealedURL.path) }

    private func opened() throws -> Opened {
        if let cached { return cached }
        guard let data = try OwnerOnlyFile.read(sealedURL) else {
            let empty = Opened(revision: "", credentials: nil)
            cached = empty
            return empty
        }
        // `try?` here and below: the underlying error says nothing the owner can act on, and a
        // decoding error could quote the file. Each failure is the one `unreadable` error.
        guard let file = try? JSONDecoder().decode(SealedFile.self, from: data), file.version == Self.fileVersion,
              !file.revision.isEmpty else { throw unreadable }
        guard let sealed = file.sealed else {
            let forgotten = Opened(revision: file.revision, credentials: nil)
            cached = forgotten
            return forgotten
        }
        guard let key = try dataKeyForOpening(),
              let plaintext = try? Self.open(sealed, key: key, aad: aad(revision: file.revision)),
              let decoded = try? JSONDecoder().decode(Plaintext.self, from: plaintext) else { throw unreadable }
        let current = Opened(revision: file.revision,
                             credentials: CpCredentials(email: decoded.email, password: decoded.password))
        cached = current
        return current
    }

    /// The data key, or nil when there is none or it does not unwrap. An I/O error is thrown.
    private func dataKeyForOpening() throws -> SymmetricKey? {
        if let dataKey { return dataKey }
        guard let data = try OwnerOnlyFile.read(dataKeyURL) else { return nil }
        // `try?`: a damaged or foreign key file is "no usable key"; the caller reports it.
        guard let file = try? JSONDecoder().decode(WrappedKeyFile.self, from: data), file.version == Self.fileVersion,
              let key = try? master.unwrap(file.wrapped, account: account) else { return nil }
        dataKey = key
        return key
    }

    /// The data key to seal with: the kept one, or a new one written (wrapped) first when there is
    /// none or it no longer unwraps (the credentials it sealed are unreadable anyway, and this
    /// save replaces them).
    private func dataKeyForSaving() throws -> SymmetricKey {
        if let key = try dataKeyForOpening() { return key }
        let key = SymmetricKey(size: .bits256)
        let file = WrappedKeyFile(version: Self.fileVersion, wrapped: try master.wrap(key, account: account))
        try OwnerOnlyFile.write(try Self.fileEncoder().encode(file), to: dataKeyURL)
        dataKey = key
        return key
    }

    private func write(_ file: SealedFile) throws {
        try OwnerOnlyFile.write(try Self.fileEncoder().encode(file), to: sealedURL)
    }

    private static func fileEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    #if DEBUG
    /// The raw data key, for the tests that prove it is never written unwrapped. Debug builds only.
    func dataKeyBytesForTest() throws -> Data {
        guard let key = try dataKeyForOpening() else { throw SealError.badLength }
        return key.withUnsafeBytes { Data($0) }
    }
    #endif
}
