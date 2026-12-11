import Crypto
import Foundation

/// The opaque id of a bound phone (`AccountPhone.id`): the first 12 Crockford base32 characters
/// of HMAC-SHA256(per-brain key, lowercase installId). Stable for the brain, distinct per install,
/// and never the installId itself, which selects an account and is a secret. Production keys it
/// with the brain's shared secret (`/data/secret`), so another brain gives other ids.
public struct PhoneIds: Sendable {
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let length = 12

    private let key: SymmetricKey

    public init(key: Data) { self.key = SymmetricKey(data: key) }

    public func id(_ install: UUID) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(install.uuidString.lowercased().utf8), using: key)
        var bits = 0
        var value = 0
        var out = ""
        for byte in mac {
            value = (value << 8) | Int(byte)
            bits += 8
            while bits >= 5, out.count < Self.length {
                bits -= 5
                out.append(Self.alphabet[(value >> bits) & 31])
            }
            value &= (1 << bits) - 1
            if out.count == Self.length { break }
        }
        return out
    }
}
