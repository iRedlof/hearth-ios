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
