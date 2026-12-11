import Foundation

/// Where one account's ChargePoint email and password are kept: today's `CredentialStore`
/// surface, so the runtime swaps only the type (0.2's plain `credentials.json`, 0.3's
/// `SealedCredentialStore`).
///
/// Every load and save registers the email and password with the `SecretRegistry` before
/// returning. `revision` is a new random id on every change and empty when nothing was ever saved.
public protocol CredentialVault: Actor {
    var revision: String { get throws }
    func load() async throws -> CpCredentials?
    /// The credentials and the revision they were saved under, read together.
    func loadRevisioned() async throws -> (credentials: CpCredentials?, revision: String)
    /// Saves the credentials (email trimmed); returns whether they differ from what was saved.
    @discardableResult
    func save(_ c: CpCredentials) async throws -> Bool
    /// Removes the credentials; the revision changes.
    func forget() throws
    /// Drops the in-memory copy, so the next read goes to the file.
    func invalidateCache()
}

extension CredentialStore: CredentialVault {}
