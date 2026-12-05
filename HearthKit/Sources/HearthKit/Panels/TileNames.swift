import Foundation

/// TIS40 (2026-12-05): a tile widget never shows a raw entity id, and only two items on the same
/// widget that show exactly the same name get a short tie-breaker on their second line.

/// One item a widget names: its entity id, the name it shows, and its area when Home Assistant
/// gives one.
public struct TileNameItem: Sendable, Equatable {
    public let id: String
    public let name: String
    public let area: String?

    public init(id: String, name: String, area: String? = nil) {
        self.id = id; self.name = name; self.area = area
    }
}

private enum TileNameCopy {
    static let separator = " · "
}

/// An entity id as words: the domain dropped, underscores as spaces, the first letter capitalised
/// ("switch.fixture_3" → "Fixture 3"). An id with nothing after its domain keeps the id.
public func tileCleanedId(_ id: String) -> String {
    let parts = id.split(separator: ".", maxSplits: 1)
    let base = parts.count == 2 ? parts[1] : Substring(id)
    let words = base.split(whereSeparator: { $0 == "_" || $0.isWhitespace }).joined(separator: " ")
    guard let first = words.first else { return id }
    return first.uppercased() + words.dropFirst()
}

/// The name an item shows: its friendly name, or, with none (blank or the id itself), its cleaned id.
public func tileDisplayName(id: String, name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed == id ? tileCleanedId(id) : name
}

/// The key two names are compared by: the same words in any case are the same name.
private func tileNameKey(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

/// For each item, in order: nil while no other item on the widget shows the same name; otherwise
/// its area, when Home Assistant gives one that no other same-named item shares, else its cleaned
/// id without the words its name already says ("light.desk_lamp_2" named "Desk lamp" → "2"), as
/// Android does, so it stays short; the whole cleaned id if that short form would itself be shared.
/// Whole words only.
public func tileTieBreakers(_ items: [TileNameItem]) -> [String?] {
    let groups = Dictionary(grouping: items, by: { tileNameKey($0.name) })
    return items.map { item in
        let group = groups[tileNameKey(item.name)] ?? []
        guard group.count > 1 else { return nil }
        if let area = item.area?.trimmingCharacters(in: .whitespacesAndNewlines), !area.isEmpty,
           group.filter({ tileNameKey($0.area ?? "") == tileNameKey(area) }).count == 1 {
            return area
        }
        let short = tileIdTieBreaker(id: item.id, name: item.name)
        let shared = group.filter { tileNameKey(tileIdTieBreaker(id: $0.id, name: $0.name)) == tileNameKey(short) }
        return shared.count == 1 ? short : tileCleanedId(item.id)
    }
}

/// The cleaned id, less the words the name already says; all of it when the name says every word.
private func tileIdTieBreaker(id: String, name: String) -> String {
    let said = Set(name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    let words = tileCleanedId(id).split(separator: " ")
    let left = words.filter { !said.contains($0.lowercased()) }
    guard !left.isEmpty, left.count < words.count else { return tileCleanedId(id) }
    let joined = left.joined(separator: " ")
    return joined.prefix(1).uppercased() + joined.dropFirst()
}

/// The second line with its tie-breaker after the state ("On · 80% · Fixture 3"); the state alone
/// when there is none.
public func tileReadingLine(reading: String, tieBreaker: String?) -> String {
    guard let tieBreaker, !tieBreaker.isEmpty else { return reading }
    return reading.isEmpty ? tieBreaker : reading + TileNameCopy.separator + tieBreaker
}

/// "Fixture battery 1" → "Fixture battery 1 · ": the tie-breaker a list row shows before its name.
public func tileRowPrefix(_ tieBreaker: String?) -> String? {
    guard let tieBreaker, !tieBreaker.isEmpty else { return nil }
    return tieBreaker + TileNameCopy.separator
}
