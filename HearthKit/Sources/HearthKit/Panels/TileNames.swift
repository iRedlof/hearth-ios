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

/// For each item, in order: nil while no other item on the widget shows the same name. Otherwise
/// each same-named item gets one of, in turn, the first set that tells every one of them apart
/// without repeating the name:
/// 1. its area, when Home Assistant gives one no sibling shares, else its cleaned id less the words
///    its name already says ("light.desk_lamp_2" named "Desk lamp" → "2"), as Android does;
/// 2. the same with the whole cleaned id;
/// 3. its position among them in the widget's order: "1", "2", "3"…
public func tileTieBreakers(_ items: [TileNameItem]) -> [String?] {
    let groups = Dictionary(grouping: items.indices, by: { tileNameKey(items[$0].name) })
    var ties = [String?](repeating: nil, count: items.count)
    for indices in groups.values where indices.count > 1 {
        let group = indices.sorted().map { items[$0] }
        let chosen = tileDistinct(group, group.map { tileAreaOrId($0, in: group, id: tileIdTieBreaker) })
            ?? tileDistinct(group, group.map { tileAreaOrId($0, in: group, id: { id, _ in tileCleanedId(id) }) })
            ?? group.indices.map { String($0 + 1) }
        zip(indices.sorted(), chosen).forEach { ties[$0] = $1 }
    }
    return ties
}

/// An item's area when no sibling shares it, else what `id` makes of its entity id (nil: nothing).
private func tileAreaOrId(_ item: TileNameItem, in group: [TileNameItem],
                          id: (String, String) -> String?) -> String? {
    if let area = item.area?.trimmingCharacters(in: .whitespacesAndNewlines), !area.isEmpty,
       group.filter({ tileNameKey($0.area ?? "") == tileNameKey(area) }).count == 1 {
        return area
    }
    return id(item.id, item.name)
}

/// The tie-breakers among the items shown together: one is kept only while another shown item has
/// the same name. They were chosen from the whole list, so an item keeps the same one on any page.
public func tileShownTieBreakers(names: [String], ties: [String?]) -> [String?] {
    let counts = Dictionary(grouping: names, by: tileNameKey).mapValues(\.count)
    return zip(names, ties).map { name, tie in (counts[tileNameKey(name)] ?? 0) > 1 ? tie : nil }
}

/// The tie-breakers when every one exists, none repeats its item's name, and no two are the same.
private func tileDistinct(_ group: [TileNameItem], _ ties: [String?]) -> [String]? {
    let found = ties.compactMap { $0 }.filter { !$0.isEmpty }
    guard found.count == group.count,
          zip(group, found).allSatisfy({ tileNameKey($0.name) != tileNameKey($1) }),
          Set(found.map(tileNameKey)).count == found.count else { return nil }
    return found
}

/// The cleaned id, less the words the name already says; nil when it says nothing more.
private func tileIdTieBreaker(id: String, name: String) -> String? {
    let said = Set(name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    let left = tileCleanedId(id).split(separator: " ").filter { !said.contains($0.lowercased()) }
    guard !left.isEmpty else { return nil }
    let joined = left.joined(separator: " ")
    return joined.prefix(1).uppercased() + joined.dropFirst()
}

/// The second line with its tie-breaker, most complete first, for a view that keeps the first that
/// fits. Identity beats detail: the details after the state word go first ("On · 80% · Fixture 3"
/// → "On · Fixture 3"), then the state word ("Fixture 3"); the tie-breaker is never dropped.
/// Without a tie-breaker, the state line alone.
public func tileReadingLines(reading: String, tieBreaker: String?) -> [String] {
    guard let tieBreaker, !tieBreaker.isEmpty else { return [reading] }
    let parts = reading.components(separatedBy: TileNameCopy.separator).filter { !$0.isEmpty }
    let kept = stride(from: parts.count, through: 0, by: -1).map { Array(parts.prefix($0)) }
    return kept.map { ($0 + [tieBreaker]).joined(separator: TileNameCopy.separator) }
}

/// "Fixture battery 1" → "Fixture battery 1 · ": the tie-breaker a list row shows before its name.
public func tileRowPrefix(_ tieBreaker: String?) -> String? {
    guard let tieBreaker, !tieBreaker.isEmpty else { return nil }
    return tieBreaker + TileNameCopy.separator
}
