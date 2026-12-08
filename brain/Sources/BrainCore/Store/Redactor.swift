import Foundation

/// Removes secrets (password, email, session ids, cookie values, tokens) from text before the
/// brain stores or returns it.
///
/// Each secret is removed in every form it is likely to take once something has encoded it:
/// as written, percent-encoded (RFC 3986, `encodeURIComponent` and form encoding, where a space is
/// `+`) and JSON-escaped (with and without `\/`, and with `\u00XX` escapes). Matching ignores case,
/// so an email typed in another case and lower-case percent escapes are caught too. Removing
/// a little too much is always preferred to keeping a secret.
public enum Redactor {
    /// What a removed secret is replaced with.
    public static let mask = "[redacted]"

    public static func scrub(_ s: String, secrets: [String]) -> String {
        scrub(s, forms: forms(of: secrets))
    }

    /// Every form of every non-empty secret, longest first, so a longer secret that contains a
    /// shorter one is removed whole.
    static func forms(of secrets: [String]) -> [String] {
        let all = secrets.filter { !$0.isEmpty }.flatMap(variants(of:))
        let unique = Array(Set(all))
        return unique.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    }

    static func scrub(_ s: String, forms: [String]) -> String {
        forms.reduce(s) { text, form in
            text.replacingOccurrences(of: form, with: mask, options: [.caseInsensitive, .literal])
        }
    }

    // MARK: - Encoded forms

    private static let rfc3986Unreserved = CharacterSet(charactersIn: alphanumerics + "-._~")
    private static let uriComponentUnreserved = CharacterSet(charactersIn: alphanumerics + "-_.!~*'()")
    private static let alphanumerics = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

    private static func variants(of secret: String) -> [String] {
        let percent = [rfc3986Unreserved, uriComponentUnreserved]
            .compactMap { secret.addingPercentEncoding(withAllowedCharacters: $0) }
        let formEncoded = percent.map { $0.replacingOccurrences(of: "%20", with: "+") }
        let json = [jsonEscaped(secret, escapeSlash: false), jsonEscaped(secret, escapeSlash: true),
                    unicodeEscaped(secret)]
        return [secret] + percent + formEncoded + json
    }

    private static func jsonEscaped(_ s: String, escapeSlash: Bool) -> String {
        s.unicodeScalars.map { scalar -> String in
            switch scalar {
            case "\\": return "\\\\"
            case "\"": return "\\\""
            case "/": return escapeSlash ? "\\/" : "/"
            case "\n": return "\\n"
            case "\r": return "\\r"
            case "\t": return "\\t"
            case _ where scalar.value < 0x20: return unicodeEscape(scalar)
            default: return String(scalar)
            }
        }.joined()
    }

    /// Every ASCII character other than a letter or digit as `\u00XX`.
    private static func unicodeEscaped(_ s: String) -> String {
        s.unicodeScalars.map { scalar -> String in
            let isPlain = scalar.isASCII && alphanumerics.unicodeScalars.contains(scalar)
            return isPlain || !scalar.isASCII ? String(scalar) : unicodeEscape(scalar)
        }.joined()
    }

    private static func unicodeEscape(_ scalar: Unicode.Scalar) -> String {
        let hex = String(scalar.value, radix: 16)
        return "\\u" + String(repeating: "0", count: max(0, 4 - hex.count)) + hex
    }
}
