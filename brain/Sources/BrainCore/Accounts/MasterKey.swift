import Crypto
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The key that wraps every account's data key (`/data/master.key`, 32 random bytes, 0600, backup
/// excluded). It never leaves this type: it is not printed, dumped or logged, and the only bytes it
/// writes are its own file's.
///
/// Honest limit (spec §5): the key sits beside the data, so encryption guards a leaked file or
/// backup, not root on the host.
public struct MasterKey: Sendable {
    public static let fileName = "master.key"
    static let byteCount = 32

    private let key: SymmetricKey

    private init(key: SymmetricKey) { self.key = key }

    /// Reads the key at `url`, or creates and saves a new one when there is none. A damaged file is
    /// an error, never replaced: a new key would silently orphan every account's credentials.
    ///
    /// A new key is written whole to a temporary file and then hard-linked into place, which never
    /// replaces a file: when two first boots race, the one that lands second finds the file
    /// (`EEXIST`) and uses that key instead of its own.
    public static func loadOrCreate(at url: URL) throws -> MasterKey {
        try loadOrCreate(at: url, beforePlacing: {})
    }

    /// `beforePlacing` runs between writing the new key and linking it in (a test's racing boot).
    static func loadOrCreate(at url: URL, beforePlacing: () throws -> Void) throws -> MasterKey {
        if let existing = try read(url) { return existing }
        let key = SymmetricKey(size: .bits256)
        // `<name>.tmp-<UUID>`: the boot sweep removes it if a crash leaves it.
        let staged = URL(fileURLWithPath: url.path + OwnerOnlyFile.temporaryMarker + UUID().uuidString)
        try OwnerOnlyFile.write(key.withUnsafeBytes { Data($0) }, to: staged)
        defer { unlink(staged.path) }
        try beforePlacing()
        guard link(staged.path, url.path) == 0 else {
            let failure = errno
            guard failure == EEXIST, let existing = try read(url) else {
                throw BrainFileError.cannotWrite(path: url.path, errno: failure)
            }
            return existing
        }
        try OwnerOnlyDirectory.flushParent(of: url)
        return MasterKey(key: key)
    }

    private static func read(_ url: URL) throws -> MasterKey? {
        guard let data = try OwnerOnlyFile.read(url) else { return nil }
        guard data.count == byteCount else {
            throw BrainFileError.cannotRead(path: url.path, reason: "damaged master key")
        }
        return MasterKey(key: SymmetricKey(data: data))
    }

    // MARK: - Data keys

    /// `dataKey` sealed with AES-GCM (a fresh random nonce) under this key, bound to `account`.
    func wrap(_ dataKey: SymmetricKey, account: AccountId) throws -> Data {
        try dataKey.withUnsafeBytes { raw in
            try SealedCredentialStore.seal(Data(raw), key: key, aad: Self.aad(account))
        }
    }

    /// The data key `wrap` sealed for `account`. Throws when it was sealed under another master key,
    /// for another account, or was changed.
    func unwrap(_ wrapped: Data, account: AccountId) throws -> SymmetricKey {
        let raw = try SealedCredentialStore.open(wrapped, key: key, aad: Self.aad(account))
        guard raw.count == Self.byteCount else { throw SealedCredentialStore.SealError.badLength }
        return SymmetricKey(data: raw)
    }

    private static func aad(_ account: AccountId) -> Data {
        Data("hearth-brain/data-key/v1|\(account.rawValue)".utf8)
    }

    #if DEBUG
    /// The raw key, for the tests that prove it is never written anywhere else. Debug builds only.
    func bytesForTest() -> Data { key.withUnsafeBytes { Data($0) } }
    #endif
}

extension MasterKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "MasterKey(redacted)" }
    public var debugDescription: String { "MasterKey(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}
