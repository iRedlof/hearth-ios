import Foundation

/// The scrub every text field of a phone diagnostics entry goes through, on the phone before it is
/// kept and again on the brain before it is journaled (brain 0.3.26). It removes, by shape and
/// whether or not anyone knows the value: email addresses, `Bearer` values, cookie and password
/// pairs, URLs, host names, IP addresses, UUIDs (an install id selects an account), JWTs (a Home
/// Assistant token) and long token-like runs (push tokens, session ids). Removing a little too much
/// is always preferred to keeping a secret: a word with a dot and a TLD-like tail is a host.
///
/// `forbidden(in:)` is the check the tests run over whole encoded bodies.
public enum CpPhoneDiagnosticText {
    public static let mask = "[redacted]"
    public static let hostMask = "[host]"
    public static let urlMask = "[url]"
    public static let idMask = "[id]"

    /// `text` with every forbidden shape replaced, single-spaced and trimmed, at most `limit`
    /// characters.
    public static func scrub(_ text: String, limit: Int = CpPhoneDiagnosticPolicy.maxMessageLength) -> String {
        var out = text
        if mayHoldSecret(text) {
            for rule in rules { out = out.replacing(rule.pattern, with: rule.replacement) }
        }
        let words = out.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return String(words.prefix(max(0, limit)))
    }

    /// Every forbidden shape found in `text` (empty when it is clean).
    public static func forbidden(in text: String) -> [String] {
        checks.flatMap { check in text.matches(of: check).map { String($0.output) } }
    }

    // Built once. `Regex` is a value type whose compiled program is immutable after it is built; it is
    // only read here (matching never mutates it), so sharing these between threads is safe.
    nonisolated(unsafe) private static let checks: [Regex<Substring>] = [
        #/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/#,
        #/(?i)bearer\s+(?!\[)\S+/#,
        #/[A-Za-z0-9_\-+=]{24,}/#,
        #/[A-Za-z][A-Za-z0-9+.\-]*:\/\//#,
        #/\b\d{1,3}(?:\.\d{1,3}){3}\b/#,
        #/(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/#,
        #/(?i)\b(?:[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?\.)+[a-z][a-z0-9\-]*[a-z0-9]\b/#,
        #/(?i)(?:coulomb_sess|auth-session|datadome|password|session_id|_token)\s*[=:]\s*(?!\[)\S+/#,
        #/(?i)[0-9a-f]{1,4}::?[0-9a-f]{1,4}:[0-9a-f:]+/#,
    ]

    /// The cheap clue every rule needs: a separator a URL, email, host, address, pair or UUID has,
    /// a word a keyed rule names, or a run of 16 letters and digits (a token). Plain words, places
    /// and numbers skip the regexes.
    static func mayHoldSecret(_ text: String) -> Bool {
        var run = 0
        for scalar in text.unicodeScalars {
            if "@.:/=-%\\".unicodeScalars.contains(scalar) { return true }
            if scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) {
                run += 1
                if run >= 16 { return true }
            } else {
                run = 0
            }
        }
        let lower = text.lowercased()
        return ["bearer", "token", "session", "password", "datadome", "coulomb"].contains { lower.contains($0) }
    }

    private struct Rule {
        let pattern: Regex<Substring>
        let replacement: String
    }

    /// In order: what holds a host or a token inside it (URLs, emails, pairs) goes first.
    nonisolated(unsafe) private static let rules: [Rule] = [
        Rule(pattern: #/[A-Za-z][A-Za-z0-9+.\-]*:\/\/\S*/#, replacement: urlMask),
        Rule(pattern: #/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/#, replacement: mask),
        Rule(pattern: #/(?i)\bbearer\s+\S+/#, replacement: "Bearer " + mask),
        Rule(pattern: #/(?i)\b(?:coulomb_sess|auth-session|datadome|password|[a-z_\-]*token|session[a-z_\-]*)\s*[=:]\s*\S+/#,
             replacement: mask),
        Rule(pattern: #/(?i)\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/#, replacement: idMask),
        Rule(pattern: #/eyJ[A-Za-z0-9_\-]*(?:\.[A-Za-z0-9_\-]*)*/#, replacement: mask),
        Rule(pattern: #/[A-Za-z0-9_\-+\/=]{32,}/#, replacement: mask),
        Rule(pattern: #/(?=[A-Za-z0-9_\-+\/=]*\d)[A-Za-z0-9_\-+\/=]{20,}/#, replacement: mask),
        Rule(pattern: #/(?i)[0-9a-f]{16,}/#, replacement: mask),
        Rule(pattern: #/\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b/#, replacement: hostMask),
        Rule(pattern: #/(?i)\[[0-9a-f:.]+\](?::\d+)?/#, replacement: hostMask),
        Rule(pattern: #/(?i)\b(?:[0-9a-f]{1,4}:){3,}[0-9a-f:]*/#, replacement: hostMask),
        Rule(pattern: #/(?i)::(?:[0-9a-f]{1,4}:?)+/#, replacement: hostMask),
        Rule(pattern: #/(?i)\b(?:[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?\.)+[a-z][a-z0-9\-]*[a-z0-9]\b(?::\d+)?/#,
             replacement: hostMask),
    ]
}
