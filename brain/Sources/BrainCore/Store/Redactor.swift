import Foundation

/// Removes secrets (password, email, session ids, cookie values, tokens) from text before the
/// brain stores or returns it. It fails closed in two layers:
///
/// 1. **Known secrets** (at least `minimumSecretLength` characters; shorter ones are ignored for
///    literal matching, because masking every "12345" in a log would destroy it). Each is matched
///    in any encoding a character can take: as written, percent-encoded (`%2B`, form `+` for a
///    space), JSON-escaped (`\/`, `\"`) or `\u00XX`-escaped, mixed freely, ignoring case.
/// 2. **By name and shape**, whether or not anyone registered the value: what follows
///    `coulomb_sess=`, `auth-session=`, `datadome=`, `password=` (also as `%3D`), the JSON fields
///    `password`, `sessionId`, `ssoSessionId`, `Authorization`, `cp-session-token` (plain, inside
///    escaped JSON, or percent-encoded), the headers `cp-session-token:` and `Authorization:`,
///    `Bearer `, and anything shaped like an email address.
///
/// Removing a little too much is always preferred to keeping a secret. Each rule first checks for
/// a cheap literal clue (lower-cased bytes), so plain log lines skip the regexes.
public enum Redactor {
    /// What a removed secret is replaced with.
    public static let mask = "[redacted]"
    /// Registered secrets shorter than this are not matched literally.
    public static let minimumSecretLength = 6

    public static func scrub(_ s: String, secrets: [String]) -> String {
        scrub(s, rules: RedactionRules(secrets: secrets))
    }

    static func scrub(_ s: String, rules: RedactionRules) -> String {
        // The clue bytes are recomputed only after a rule actually changed the text.
        let start = (text: s, clues: ClueBytes(s))
        let known = rules.secrets.reduce(start) { state, secret in
            secret.mayAppear(in: state.clues) ? ClueBytes.after(secret.scrub(state.text), state) : state
        }
        return rules.keyed.reduce(known) { state, rule in
            rule.mayApply(to: state.clues) ? ClueBytes.after(rule.scrub(state.text), state) : state
        }.text
    }
}

/// The compiled rules for a list of known secrets (longest first, so a longer secret that
/// contains a shorter one is removed whole) plus the key-based rules.
///
/// Not `Sendable`: Swift's `Regex` is not, so every owner (the event store actor) compiles and
/// keeps its own copy and no regex is ever shared between threads.
struct RedactionRules {
    let source: [String]
    let secrets: [SecretPattern]
    let keyed = KeyedRedaction.makeRules()

    init(secrets: [String]) {
        source = secrets
        let usable = Set(secrets.filter { $0.count >= Redactor.minimumSecretLength })
        self.secrets = usable
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
            .map(SecretPattern.init)
    }
}

/// Lower-cased UTF-8 of a text, searched for the rules' literal clues.
struct ClueBytes {
    let bytes: [UInt8]

    init(_ text: String) { bytes = Array(text.lowercased().utf8) }

    /// A plain byte search: the generic `firstRange(of:)` costs microseconds per call, and every
    /// string field runs about a hundred of these.
    func contains(_ clue: [UInt8]) -> Bool {
        guard let first = clue.first, clue.count <= bytes.count else { return clue.isEmpty }
        return bytes.withUnsafeBufferPointer { text in
            clue.withUnsafeBufferPointer { needle in
                (0...(text.count - needle.count)).contains { start in
                    text[start] == first && (1..<needle.count).allSatisfy { text[start + $0] == needle[$0] }
                }
            }
        }
    }

    /// The state after a rule ran: unchanged text keeps its clue bytes.
    static func after(_ text: String, _ state: (text: String, clues: ClueBytes)) -> (text: String, clues: ClueBytes) {
        text == state.text ? state : (text, ClueBytes(text))
    }
}

/// One known secret, matched in any mix of the encodings its characters can take.
struct SecretPattern {
    private let secret: String
    /// The secret's longest run of ASCII letters and digits, lower-cased. Every encoding keeps
    /// those as they are, so text without it cannot hold the secret and skips the regex.
    private let anchor: [UInt8]
    /// Nil only if the pattern failed to compile, which escaped code points cannot cause; the
    /// secret is then still removed as written.
    private let regex: Regex<Substring>?

    init(_ secret: String) {
        self.secret = secret
        let runs = secret.split(whereSeparator: { (c: Character) in !(c.isASCII && (c.isLetter || c.isNumber)) })
        anchor = Array((runs.max { $0.count < $1.count }.map(String.init) ?? "").lowercased().utf8)
        let pattern = secret.unicodeScalars.map(Self.alternatives).joined()
        regex = try? Regex(pattern, as: Substring.self).ignoresCase()
    }

    func mayAppear(in clues: ClueBytes) -> Bool { anchor.isEmpty || clues.contains(anchor) }

    func scrub(_ text: String) -> String {
        guard let regex else {
            return text.replacingOccurrences(of: secret, with: Redactor.mask, options: [.caseInsensitive, .literal])
        }
        return text.replacing(regex, with: Redactor.mask)
    }

    /// The ways one character can appear once something has URL- or JSON-encoded it.
    private static func alternatives(_ scalar: Unicode.Scalar) -> String {
        if scalar.isASCII, scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) {
            return String(scalar)
        }
        let literal = "\\u{\(hex(scalar.value))}"
        let percent = String(scalar).utf8.map { "%" + hex(UInt32($0), width: 2) }.joined()
        let jsonUnicode = scalar.value <= 0xFFFF ? ["\\\\u" + hex(scalar.value, width: 4)] : []
        let formSpace = scalar == " " ? ["\\+"] : []
        let forms = [literal, percent, "\\\\" + literal] + jsonUnicode + formSpace
        return "(?:" + forms.joined(separator: "|") + ")"
    }

    private static func hex(_ value: UInt32, width: Int = 1) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

/// Masks secrets by the name in front of them or by their shape, independent of any list.
struct KeyedRedaction {
    /// Lower-cased literals; the rule only runs when the text contains one of them.
    let clues: [[UInt8]]
    let regex: Regex<(Substring, Substring)>
    /// What replaces a match, given the kept prefix (capture 1).
    let replacement: (Substring) -> String

    func mayApply(to text: ClueBytes) -> Bool { clues.contains(where: text.contains) }

    func scrub(_ text: String) -> String {
        text.replacing(regex) { replacement($0.1) }
    }

    /// Lower-cased clue words for the cookie/form rules and the JSON rules.
    private static let cookieNames = ["password", "sessionid", "coulomb_sess", "auth-session", "datadome"]
    private static let jsonNames = cookieNames + ["authorization", "cp-session-token"]
    private static let mask = Redactor.mask

    static func makeRules() -> [KeyedRedaction] { [
        // coulomb_sess=..., auth-session=..., datadome=..., password=... (cookies, forms, URLs)
        KeyedRedaction(
            clues: cookieNames.map { $0 + "=" },
            regex: #/(?i)((?:coulomb_sess|auth-session|datadome|password|ssoSessionId|sessionId)=)[^;&\s"',]+/#,
            replacement: { $0 + mask }),
        // coulomb_sess%3D...%3B (the same, percent-encoded once more); the value ends at an encoded
        // separator (%3B ; %26 & %2C , %20 space %22 ").
        KeyedRedaction(
            clues: cookieNames.map { $0 + "%3d" },
            regex: #/(?i)((?:coulomb_sess|auth-session|datadome|password|ssoSessionId|sessionId)%3D)(?:(?!%3B|%26|%2C|%20|%22)[^;&\s"',])+/#,
            replacement: { $0 + mask }),
        // "password": "...", "sessionId": 123, "Authorization": "Basic ..." (JSON)
        KeyedRedaction(
            clues: jsonNames.map { $0 + "\"" },
            regex: #/(?i)("(?:password|ssoSessionId|sessionId|coulomb_sess|auth-session|datadome|authorization|cp-session-token)"\s*:\s*)(?:"(?:[^"\\]|\\.)*"|[^,}\]\s]+)/#,
            replacement: { $0 + "\"" + mask + "\"" }),
        // {\"sessionId\":\"...\"} (JSON inside a JSON string)
        KeyedRedaction(
            clues: jsonNames.map { $0 + "\\\"" },
            regex: #/(?i)(\\"(?:password|ssoSessionId|sessionId|coulomb_sess|auth-session|datadome|authorization|cp-session-token)\\"\s*:\s*)(?:\\"(?:[^\\]|\\[^"])*\\"|[^,}\]\s\\]+)/#,
            replacement: { $0 + "\\\"" + mask + "\\\"" }),
        // %22sessionId%22%3A%22...%22 (JSON percent-encoded into a URL or form)
        KeyedRedaction(
            clues: jsonNames.map { $0 + "%22" },
            regex: #/(?i)(%22(?:password|ssoSessionId|sessionId|coulomb_sess|auth-session|datadome|authorization|cp-session-token)%22(?:%20)*%3A(?:%20)*)(?:%22(?:(?!%22).)*%22|(?:(?!%2C|%7D|%26)[^&\s])+)/#,
            replacement: { $0 + "%22" + mask + "%22" }),
        // cp-session-token: ..., Authorization: ... (headers, to the end of the line)
        KeyedRedaction(
            clues: ["cp-session-token", "authorization"],
            regex: #/(?i)((?:cp-session-token|authorization)\s*:\s*)[^\r\n"\\]+/#,
            replacement: { $0 + mask }),
        KeyedRedaction(
            clues: ["bearer"],
            regex: #/(?i)(\bbearer\s+)[a-z0-9._~+\/=\-]+/#,
            replacement: { $0 + mask }),
        // Anything shaped like an email, also with an encoded @ or dot. The capture is empty.
        KeyedRedaction(
            clues: ["@", "%40", "\\u0040"],
            regex: #/(?i)()[a-z0-9._%+\-\\]+(?:@|%40|\\u0040)[a-z0-9.\-\\]+(?:\.|%2e|\\u002e)[a-z]{2,}/#,
            replacement: { _ in mask }),
    ] }

    private init(
        clues: [String], regex: Regex<(Substring, Substring)>, replacement: @escaping (Substring) -> String
    ) {
        self.clues = clues.map { Array($0.utf8) }
        self.regex = regex
        self.replacement = replacement
    }
}
