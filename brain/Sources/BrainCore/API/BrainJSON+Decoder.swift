import Foundation

// The decoding half of `BrainJSON`: one strict date rule for every body the brain takes and every
// reply its tests read back, and the `WireBody` entry point the 0.3 routes decode with.

extension BrainJSON {
    /// `yyyy-MM-ddTHH:mm:ss±HH:MM`: whole seconds and a numeric offset, never `Z`, as the encoder writes.
    nonisolated(unsafe) static let offsetDateShape = #/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$/#

    /// The JSON decoder every body and the tests use: a date must match `offsetDateShape`.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            // `try?`: a parse failure is the same refusal as a wrong shape; the text is never echoed.
            guard text.wholeMatch(of: offsetDateShape) != nil, let date = try? Date(text, strategy: .iso8601) else {
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "a date must be ISO-8601 with an offset")
            }
            return date
        }
        return decoder
    }
}

/// A wire shape the brain decodes. Always through `decoded(from:)`, so the date rule is shared.
public protocol WireBody: Decodable {}

extension WireBody {
    public static func decoded(from data: Data) throws -> Self {
        try BrainJSON.decoder().decode(Self.self, from: data)
    }
}

/// A body that breaks a rule: the route answers 400 with `message` (and logs `note` when it has
/// one). `message` names the rule only, never anything the caller sent.
public struct WireBodyRefusal: Error, Sendable, Equatable {
    public let message: String
    public let note: String?

    public init(_ message: String, note: String? = nil) {
        self.message = message
        self.note = note
    }
}

/// Any key, for listing the keys a body names.
struct WireAnyKey: CodingKey {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer {
    /// The value, or nil when it is left out, null or of another type: as today's `as? String`
    /// reads a JSONSerialization object. `try?`: the decoder's error is not needed (and is never
    /// shown); the caller answers with its own rule.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// Whether the key is there with a JSON `null`.
    func isNull(_ key: Key) -> Bool {
        contains(key) && ((try? decodeNil(forKey: key)) ?? false)
    }
}

/// Whether `text` is 1…`range.upperBound` Characters once trimmed, with no control character.
/// Returns the trimmed text.
func wireTrimmedText(_ text: String, length range: ClosedRange<Int>) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard range.contains(trimmed.count),
          !trimmed.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
    return trimmed
}
