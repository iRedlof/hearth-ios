import Crypto
import Foundation

/// Why an APNs key was refused. Never carries the key.
public enum ApnsKeyError: Error, Equatable, Sendable, CustomStringConvertible {
    case badKeyId, badTeamId, notP256

    public var description: String {
        switch self {
        case .badKeyId: "keyId must be the key's 10-character ID (capital letters and digits)"
        case .badTeamId: "teamId must be the 10-character Team ID (capital letters and digits)"
        case .notP256: "key must be the .p8 file's text: an APNs (P-256) private key"
        }
    }
}

/// The owner's APNs auth key ("Hearth Brain push"), in `/data/apns-key.json` (0600, backup-excluded).
/// Set once through `PUT /v1/push/key`; its PEM is a registered secret, never logged or echoed.
public struct ApnsKey: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    static let idLength = 10
    /// A P-256 PKCS#8 PEM is about 240 bytes; far larger is not a .p8.
    static let maxPEMBytes = 2048
    static let header = "-----BEGIN PRIVATE KEY-----"
    static let footer = "-----END PRIVATE KEY-----"

    public let keyId: String
    public let teamId: String
    /// The key in canonical PEM (64-character lines).
    let pem: String

    private init(keyId: String, teamId: String, pem: String) {
        self.keyId = keyId
        self.teamId = teamId
        self.pem = pem
    }

    /// A key APNSwift can sign with: the IDs are Apple's 10-character form, and the PEM loads as a
    /// P-256 private key (line breaks lost in a paste are put back).
    public static func validated(keyId: String, teamId: String, pem: String) throws(ApnsKeyError) -> ApnsKey {
        guard isAppleId(keyId) else { throw .badKeyId }
        guard isAppleId(teamId) else { throw .badTeamId }
        guard pem.utf8.count <= maxPEMBytes, let canonical = canonicalPEM(pem),
              (try? P256.Signing.PrivateKey(pemRepresentation: canonical)) != nil else { throw .notP256 }
        return ApnsKey(keyId: keyId, teamId: teamId, pem: canonical)
    }

    /// Never the key: a key printed by accident shows its IDs only.
    public var description: String { "ApnsKey(keyId: \(keyId), teamId: \(teamId), key: <redacted>)" }
    public var debugDescription: String { description }

    /// Every form the key could be logged in: the PEM, and its body on one line.
    var secretForms: [String] {
        [pem, pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()]
    }

    /// The signing key. Throws only for a file changed behind the brain's back.
    func signingKey() throws -> P256.Signing.PrivateKey {
        try P256.Signing.PrivateKey(pemRepresentation: pem)
    }

    private static func isAppleId(_ text: String) -> Bool {
        text.count == idLength && text.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    /// The PEM with its body rewrapped at 64 characters, or nil when it has no PKCS#8 frame.
    private static func canonicalPEM(_ text: String) -> String? {
        guard let start = text.range(of: header), let end = text.range(of: footer, range: start.upperBound..<text.endIndex)
        else { return nil }
        let body = text[start.upperBound..<end.lowerBound].filter { !$0.isWhitespace }
        guard !body.isEmpty else { return nil }
        var lines: [String] = []
        var rest = Substring(body)
        while !rest.isEmpty {
            lines.append(String(rest.prefix(64)))
            rest = rest.dropFirst(64)
        }
        return ([header] + lines + [footer]).joined(separator: "\n") + "\n"
    }

    private enum CodingKeys: String, CodingKey { case version, keyId, teamId, pem }
    static let currentVersion = 1

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try KeptFileVersion.check(c.decode(Int.self, forKey: .version), current: Self.currentVersion)
        self = try Self.validated(keyId: c.decode(String.self, forKey: .keyId),
                                  teamId: c.decode(String.self, forKey: .teamId),
                                  pem: c.decode(String.self, forKey: .pem))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .version)
        try c.encode(keyId, forKey: .keyId)
        try c.encode(teamId, forKey: .teamId)
        try c.encode(pem, forKey: .pem)
    }
}
