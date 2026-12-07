import Foundation

/// Whose style the Card style page edits, and how its rows describe that.

/// Which scope the page edits the moment it opens: the shared "all cards" style ONLY on the
/// All-cards page (`kind` nil). A widget opens on "Just this card", so changing one widget's look
/// never restyles the rest (`cardStyleFollowsAll` in `CardStyles.kt`).
public func cardStyleFollowsAll(forKind kind: HomeWidgetKind?) -> Bool {
    kind == nil
}

/// Where a change on the page is saved.
public enum CardStyleSaveTarget: Sendable, Equatable {
    case allCards
    case own(HomeWidgetKind)
}

public func cardStyleSaveTarget(kind: HomeWidgetKind?, follows: Bool) -> CardStyleSaveTarget {
    guard let kind, !follows else { return .allCards }
    return .own(kind)
}

/// Each widget's own style as stored, keyed by `HomeWidgetKind` raw value. A key that is no longer
/// a widget kind (Glance and Doors were removed) is dropped, so the other cards keep their styles and the next
/// save forgets it.
public func cardStyleOverrides(fromStored data: Data) throws -> [String: CardStyle] {
    try JSONDecoder().decode([String: CardStyle].self, from: data)
        .filter { HomeWidgetKind(rawValue: $0.key) != nil }
}

/// The per-widget "Card style" row's subtitle (`SettingsList.kt:277-279`).
public func cardStyleEntrySubtitle(own: CardStyle?) -> String {
    own.map { "Its own: \($0.summary)" } ?? "Follows All cards"
}

/// The text under "This card uses" (`CardStylePage.kt:151-154`).
public func cardStyleScopeHelper(follows: Bool, name: String) -> String {
    follows
        ? "Changes below restyle all your cards. Pick \"Just this card\" to style \(name) on its own."
        : "Changes below restyle only \(name)."
}

/// The line under "Background": what the picked option does, one short line as on Android.
public func cardStyleBackgroundLine(_ background: CardBackground) -> String {
    switch background {
    case .status: "By state: a dark body; the coloured side shows the state."
    case .colour: "Colour: one of 8 below; Snow is the light one."
    case .black: "Black: solid black; the coloured side stays coloured."
    }
}

/// "Applies to all 6 cards": what an All-cards change reaches.
public func cardStyleAppliesLine(count: Int) -> String {
    count == 1 ? "Applies to your 1 card" : "Applies to all \(count) cards"
}

/// The small-print switch, named after what the cards really show.
public enum CardSmallPrintText {
    public static let title = "Show “Checked” time"
    public static func subtitle(thisCard: Bool) -> String {
        "Small print on \(thisCard ? "this card" : "every card"), like “Checked 9:41 AM”"
    }
}

/// The order the Card style preview offers the widgets, the house first (Android's chips).
public func cardStylePreviewOrder(_ kinds: [HomeWidgetKind]) -> [HomeWidgetKind] {
    let order: [HomeWidgetKind] = [.alarm, .thermostat, .lights, .car, .chargePoint, .quick, .favourites, .activity, .battery]
    return order.filter(kinds.contains)
}

/// The All-cards preview's ‹ › stepper: wraps around the added widgets, and stays in range when
/// their number changes.
public func cardStylePreviewIndex(_ current: Int, step: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    let clamped = min(max(current, 0), count - 1)
    return ((clamped + step) % count + count) % count
}
