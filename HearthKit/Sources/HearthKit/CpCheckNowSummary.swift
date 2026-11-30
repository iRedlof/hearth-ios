import Foundation

/// One spoken or shown sentence for what ChargePoint says right now, for the "Check ChargePoint
/// now" action (Siri, Shortcuts, an automation). Built from the same snapshot the widget draws,
/// so the two cannot disagree.
public func cpCheckNowSummary(_ snapshot: CpSnapshot) -> String {
    if let described = snapshot.statusDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !described.isEmpty {
        return sentence(described)
    }
    let answer = [snapshot.bigAnswer, snapshot.unit]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    let detail = snapshot.sub.split(whereSeparator: \.isNewline).joined(separator: " ")
        .trimmingCharacters(in: .whitespaces)
    let parts = [answer, detail].filter { !$0.isEmpty }
    guard !parts.isEmpty else { return "ChargePoint has nothing to report." }
    return parts.map(sentence).joined(separator: " ")
}

private func sentence(_ text: String) -> String {
    guard let last = text.last else { return text }
    return ".!?…".contains(last) ? text : text + "."
}
