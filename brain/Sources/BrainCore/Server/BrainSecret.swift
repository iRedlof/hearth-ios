import Foundation

/// The shared secret between the brain and the `hearth_brain` integration (`/data/secret`):
/// 32 random bytes from the system CSPRNG, as 64 lowercase hex characters, owner-only (0600),
/// created on first boot and reused after. The integration learns it through Supervisor
/// discovery; it is never logged (it is registered with the `SecretRegistry` at boot).
public struct BrainSecret: Sendable, Equatable {
    public enum Origin: Sendable, Equatable {
        case created, reused
        /// The file was not a secret (damaged by hand or a crash before the atomic writer): a new
        /// one replaced it, and discovery hands the integration the new value.
        case replacedDamaged
    }

    public static let byteCount = 32

    public let value: String
    public let origin: Origin

    public init(value: String, origin: Origin) {
        self.value = value
        self.origin = origin
    }

    public static func loadOrCreate(at url: URL) throws -> BrainSecret {
        if let data = try OwnerOnlyFile.read(url) {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if isWellFormed(text) { return BrainSecret(value: text, origin: .reused) }
            return BrainSecret(value: try create(at: url), origin: .replacedDamaged)
        }
        return BrainSecret(value: try create(at: url), origin: .created)
    }

    static func isWellFormed(_ text: String) -> Bool {
        text.utf8.count == byteCount * 2 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// `SystemRandomNumberGenerator` is the platform CSPRNG (`getrandom(2)` on Linux,
    /// `arc4random_buf` on Darwin), documented as cryptographically secure on every platform.
    private static func create(at url: URL) throws -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let hex = bytes.map { byte in
            let text = String(byte, radix: 16)
            return text.count == 1 ? "0" + text : text
        }.joined()
        try OwnerOnlyFile.write(Data(hex.utf8), to: url)
        return hex
    }
}
