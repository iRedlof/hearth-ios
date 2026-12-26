import Foundation

// The Lights widget's order and paging. Android `LightsOrdering.kt` mirrors every rule here, and the
// two lanes share test names and the parity fixture's expected ids (Appendix B).

/// The room a light with no Home Assistant area is shown under. It always sorts after every named
/// room; a real area called "Other" sorts alphabetically like any other.
public let lightsRoomFallback = "Other"

/// Tiles per page: large is 2 × 5, medium 3 × 2.
private let lightsLargePageSize = 10
private let lightsMediumPageSize = 6
/// The most pager dots drawn at once.
private let lightsMediumMaxDots = 7
private let lightsLargeMaxDots = 9

// MARK: - Order

/// Natural, case-folded name order: both names are `lowercased()`, ASCII digit runs compare by value,
/// and every other scalar compares by Unicode scalar value. Digit runs of equal value but different
/// text ("01", "1") compare by their scalars, so the order is total.
public func lightsNameOrder(_ a: String, _ b: String) -> Bool {
    lightsNameCompare(a, b) < 0
}

/// -1, 0 or 1 for `lightsNameOrder`'s rule (Android's `lightsNameCompare`).
func lightsNameCompare(_ a: String, _ b: String) -> Int {
    let x = Array(a.lowercased().unicodeScalars), y = Array(b.lowercased().unicodeScalars)
    var i = 0, j = 0
    while i < x.count, j < y.count {
        if isAsciiDigit(x[i]), isAsciiDigit(y[j]) {
            let runX = digitRun(x, from: i), runY = digitRun(y, from: j)
            let order = digitRunCompare(runX, runY)
            if order != 0 { return order }
            i += runX.count; j += runY.count
        } else {
            if x[i] != y[j] { return x[i].value < y[j].value ? -1 : 1 }
            i += 1; j += 1
        }
    }
    return ((x.count - i) - (y.count - j)).signum()
}

/// The page's lights in widget order, hidden ones left out: lit (`available && on`) first, then room
/// A–Z (no area last), then name, then `entity_id`. The lit group is itself ordered by room and name.
public func orderedLights(_ lights: [Light], hidden: Set<String>) -> [Light] {
    lights.filter { !hidden.contains($0.id) }.sorted(by: lightPrecedes)
}

/// The lit lights' ids, sorted and joined by ",": the page resets when this changes.
public func lightsOnSignature(_ ordered: [Light]) -> String {
    ordered.filter(lightIsLit).map(\.id).sorted(by: scalarOrder).joined(separator: ",")
}

private func lightPrecedes(_ a: Light, _ b: Light) -> Bool {
    if lightIsLit(a) != lightIsLit(b) { return lightIsLit(a) }
    let room = roomCompare(roomName(a), roomName(b))
    if room != 0 { return room < 0 }
    let name = lightsNameCompare(a.name, b.name)
    if name != 0 { return name < 0 }
    return scalarOrder(a.id, b.id)
}

/// A light that counts as on everywhere the widget counts: on and reporting (the lit group, the
/// "3 on" pill and the page-reset signature).
func lightIsLit(_ light: Light) -> Bool { light.available && light.on }

/// The light's area, or nil when it has none (missing, empty or blank).
func roomName(_ light: Light) -> String? {
    guard let area = light.area, !area.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return area
}

/// Named rooms by `lightsNameCompare`; no room after every named one.
func roomCompare(_ a: String?, _ b: String?) -> Int {
    switch (a, b) {
    case let (a?, b?): lightsNameCompare(a, b)
    case (nil, nil): 0
    case (nil, _): 1
    case (_, nil): -1
    }
}

private func isAsciiDigit(_ s: Unicode.Scalar) -> Bool { ("0"..."9").contains(s) }

private func digitRun(_ scalars: [Unicode.Scalar], from start: Int) -> ArraySlice<Unicode.Scalar> {
    let end = scalars[start...].firstIndex { !isAsciiDigit($0) } ?? scalars.count
    return scalars[start..<end]
}

/// By value (any length, no overflow), then by text when the values are equal.
private func digitRunCompare(_ a: ArraySlice<Unicode.Scalar>, _ b: ArraySlice<Unicode.Scalar>) -> Int {
    let x = a.drop(while: { $0 == "0" }), y = b.drop(while: { $0 == "0" })
    if x.count != y.count { return x.count < y.count ? -1 : 1 }
    let value = scalarCompare(x, y)
    return value != 0 ? value : scalarCompare(a, b)
}

private func scalarCompare(_ a: some Collection<Unicode.Scalar>, _ b: some Collection<Unicode.Scalar>) -> Int {
    for (x, y) in zip(a, b) where x != y { return x.value < y.value ? -1 : 1 }
    return (a.count - b.count).signum()
}

func scalarOrder(_ a: String, _ b: String) -> Bool { scalarCompare(a.unicodeScalars, b.unicodeScalars) < 0 }

// MARK: - Pages

public func lightsPageSize(_ size: PanelSize) -> Int {
    switch size {
    case .medium: lightsMediumPageSize
    case .large: lightsLargePageSize
    }
}

/// Pages needed for `items`; at least 1, so an empty list still has its (empty) first page.
public func lightsPageCount(items: Int, pageSize: Int) -> Int {
    guard pageSize > 0, items > 0 else { return 1 }
    return (items + pageSize - 1) / pageSize
}

/// One page of `ordered` (the lights, or the tiles drawn for them); [] when `page` is out of range
/// (callers resolve the page first).
public func lightsPage<Item>(_ ordered: [Item], page: Int, pageSize: Int) -> [Item] {
    guard pageSize > 0, page >= 0 else { return [] }
    let (start, overflow) = page.multipliedReportingOverflow(by: pageSize)
    guard !overflow, start < ordered.count else { return [] }
    return Array(ordered[start..<min(start + pageSize, ordered.count)])
}

/// The stored page and the lit set it was turned under, and after a tap on a light the order kept (`LightsOrderHold`).
public struct LightsPageState: Codable, Equatable, Sendable {
    public let page: Int
    public let onSignature: String
    public let hold: LightsOrderHold?
    /// The waits it shows and the keys that took their places (QA-535); nil: neither.
    public let newKeys: LightsNewKeys?
    public init(page: Int, onSignature: String, hold: LightsOrderHold? = nil, newKeys: LightsNewKeys? = nil) {
        self.page = page; self.onSignature = onSignature; self.hold = hold; self.newKeys = newKeys
    }

    func with(newKeys: LightsNewKeys?) -> LightsPageState {
        LightsPageState(page: page, onSignature: onSignature, hold: hold, newKeys: newKeys)
    }
}

/// Back to the first page when nothing is stored or the lit set changed; otherwise the stored page,
/// clamped to `0..<pageCount` (lights hidden or removed while on the last page). For an order that isn't held
/// (`lightsPagedPanel`): a held one keeps its page though the lit set changed.
public func resolveLightsPage(_ stored: LightsPageState?, onSignature: String, pageCount: Int) -> LightsPageState {
    guard let stored, stored.onSignature == onSignature else { return LightsPageState(page: 0, onSignature: onSignature) }
    return LightsPageState(page: lightsClampedPage(stored.page, pageCount: pageCount), onSignature: onSignature)
}

func lightsClampedPage(_ page: Int, pageCount: Int) -> Int { min(max(page, 0), max(pageCount, 1) - 1) }

// MARK: - Stored page

/// The family name a page record and `LightsPageIntent` carry: "medium" or "large".
public func lightsPageFamily(_ size: PanelSize) -> String {
    switch size {
    case .medium: "medium"
    case .large: "large"
    }
}

/// The size `lightsPageFamily` named, or nil for any other text (an intent from an unknown family).
public func lightsPageFamilySize(_ family: String) -> PanelSize? {
    switch family {
    case "medium": .medium
    case "large": .large
    default: nil
    }
}

/// The App Group key of a widget kind's stored page, one per family. A `StaticConfiguration` has no
/// instance id, so two Lights widgets of the same family share one page (ruling R6).
public func lightsPageKey(kind: String, size: PanelSize) -> String {
    "lightsPage.\(kind).\(lightsPageFamily(size))"
}

// MARK: - Pager dots

/// One dot per page in a window of at most `maxDots`, centred on `page` and shifted to stay inside
/// `0..<pages`; `true` marks the current page.
public func pagerDots(page: Int, pages: Int, maxDots: Int) -> [Bool] {
    guard pages > 0, maxDots > 0 else { return [] }
    let count = min(pages, maxDots)
    let start = min(max(page - count / 2, 0), pages - count)
    return (start..<(start + count)).map { $0 == page }
}

public func lightsPagerMaxDots(_ size: PanelSize) -> Int {
    switch size {
    case .medium: lightsMediumMaxDots
    case .large: lightsLargeMaxDots
    }
}
