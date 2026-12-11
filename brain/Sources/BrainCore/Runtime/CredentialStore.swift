import Foundation

/// Why credentials were refused. Never carries the values themselves.
public enum CredentialStoreError: Error, Equatable, Sendable {
    case invalid(String)
    case unreadable(path: String)
}

/// The ChargePoint email and password, kept in `/data/credentials.json` (mode 0600, excluded
/// from HA backups by the add-on's `backup_exclude`). They are never echoed back by the API.
///
/// Every load and save registers the email and password with the `SecretRegistry` before
/// returning, so nobody can hold them before the redactor knows them.
///
/// `revision` is a new random id on every change (saving different credentials, or "Forget"),
/// so the runtime can tell at boot whether the machine already knows the current credentials,
/// even after a crash between saving and telling it. Being random rather than a counter, it
/// stays distinct even when a damaged file has to be overwritten.
public actor CredentialStore {
    /// Longest accepted values (a real email is at most 254 characters).
    public static let maxEmailLength = 254
    public static let maxPasswordLength = 1024

    private let path: URL
    private let secrets: SecretRegistry
    private var cached: StoredCredentials?

    public init(path: URL, secrets: SecretRegistry) {
        self.path = path
        self.secrets = secrets
    }

    /// The id of the current credentials (empty when none were ever saved).
    public var revision: String {
        get throws { try stored().revision }
    }

    /// The saved credentials, or nil when none are saved.
    public func load() async throws -> CpCredentials? {
        try await loadRevisioned().credentials
    }

    /// The saved credentials with the revision they were saved under, read together: a save
    /// that lands during the (suspending) registration cannot pair one save's credentials with
    /// another's revision.
    public func loadRevisioned() async throws -> (credentials: CpCredentials?, revision: String) {
        let current = try stored()
        guard let credentials = current.credentials else { return (nil, current.revision) }
        await secrets.add(credentials: [credentials.email, credentials.password])
        return (credentials, current.revision)
    }

    /// Saves `c` (email trimmed). Returns whether they differ from what was saved; unchanged
    /// credentials leave the file as it is. A damaged file is replaced.
    @discardableResult
    public func save(_ c: CpCredentials) async throws -> Bool {
        let clean = try Self.validated(c)
        await secrets.add(credentials: [clean.email, clean.password])
        // `try?`: a damaged file only means "not the same credentials"; it is replaced below.
        if let saved = try? stored().credentials, saved.email == clean.email, saved.password == clean.password {
            return false
        }
        try write(StoredCredentials(revision: UUID().uuidString, credentials: clean))
        return true
    }

    /// Removes the email and password from disk (a damaged file is replaced too). The file stays,
    /// with a new revision and no credentials.
    public func forget() throws {
        try write(StoredCredentials(revision: UUID().uuidString, credentials: nil))
    }

    /// Drops the in-memory copy, so the next read goes to the file (tests use it to simulate a
    /// file damaged behind the brain's back).
    public func invalidateCache() {
        cached = nil
    }

    // MARK: - File

    private func stored() throws -> StoredCredentials {
        if let cached { return cached }
        guard let data = try OwnerOnlyFile.read(path) else {
            let empty = StoredCredentials(revision: "", credentials: nil)
            cached = empty
            return empty
        }
        // `try?`: the decoding error says nothing the owner can act on (and must not echo values).
        // A damaged file is refused, never treated as "no credentials" (which would make the
        // brain forget silently). The owner saves them again.
        guard let decoded = try? JSONDecoder().decode(StoredCredentials.self, from: data) else {
            throw CredentialStoreError.unreadable(path: path.path)
        }
        cached = decoded
        return decoded
    }

    private func write(_ value: StoredCredentials) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // A refused directory fsync is not an error here; the runtime reports it once for /data.
        try OwnerOnlyFile.write(try encoder.encode(value), to: path)
        cached = value
    }

    static func validated(_ c: CpCredentials) throws -> CpCredentials {
        let email = c.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, !c.password.isEmpty else {
            throw CredentialStoreError.invalid("Enter the ChargePoint email and password")
        }
        guard email.count <= maxEmailLength, c.password.count <= maxPasswordLength else {
            throw CredentialStoreError.invalid("The email or password is too long")
        }
        guard !email.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw CredentialStoreError.invalid("The email has a control character")
        }
        return CpCredentials(email: email, password: c.password)
    }
}

/// The file's shape: `{"revision": id, "email": ..., "password": ...}`, with neither field after
/// "Forget". A private shape, so `CpCredentials` itself stays non-`Codable` and nothing else can
/// serialise a password by accident.
struct StoredCredentials: Codable, Equatable {
    let revision: String
    private let email: String?
    private let password: String?

    init(revision: String, credentials: CpCredentials?) {
        self.revision = revision
        email = credentials?.email
        password = credentials?.password
    }

    var credentials: CpCredentials? {
        guard let email, let password else { return nil }
        return CpCredentials(email: email, password: password)
    }
}
