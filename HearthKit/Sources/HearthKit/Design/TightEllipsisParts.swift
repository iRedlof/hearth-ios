import Foundation

/// Roboto Flex draws "…" (U+2026) as three full-width full stops, so "Locking…" reads as
/// "Locking..." beside Android's tight ellipsis. A card draws text that may hold "…" from these
/// parts: each "…" becomes three stops, the first two kerned together (`tightEllipsisKerning`)
/// to the tight ellipsis's width. The strings themselves keep the single "…" character.
public struct TightEllipsisPart: Sendable, Equatable {
    public let text: String
    /// Kerned by `tightEllipsisKerning` × the type size.
    public let kerned: Bool

    public init(_ text: String, kerned: Bool = false) {
        self.text = text; self.kerned = kerned
    }
}

/// The kerning between an ellipsis's stops, as a share of the type size (matched to Android's "…").
public let tightEllipsisKerning = -0.07

private let ellipsis = "…"
private let stop = "."

/// `string` split into the runs a tight ellipsis is drawn from; empty runs are left out, so an
/// empty string has no parts and a string without "…" is one plain part.
public func tightEllipsisParts(_ string: String) -> [TightEllipsisPart] {
    string.components(separatedBy: ellipsis).enumerated().flatMap { index, text in
        let dots = index > 0 ? [TightEllipsisPart(stop + stop, kerned: true), TightEllipsisPart(stop)] : []
        return dots + (text.isEmpty ? [] : [TightEllipsisPart(text)])
    }
}

/// The most cuts a truncating line offers its layout: enough for any name a tile or row holds.
public let tightTruncationCandidateLimit = 80

/// `string`, then each shorter cut of it ending in "…", longest first, for a view that keeps the
/// first that fits. A cut never ends in a space before its "…"; a string that is already short
/// enough is simply the first candidate.
public func tightTruncationCandidates(_ string: String) -> [String] {
    let characters = Array(string)
    guard characters.count > 1 else { return [string] }
    let cuts = stride(from: characters.count - 1, through: 1, by: -1).prefix(tightTruncationCandidateLimit).compactMap { length -> String? in
        let head = String(characters.prefix(length)).trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? nil : head + ellipsis
    }
    var seen = Set<String>()
    return ([string] + cuts).filter { seen.insert($0).inserted }
}
