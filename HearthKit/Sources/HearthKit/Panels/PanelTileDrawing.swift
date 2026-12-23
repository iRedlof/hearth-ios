import CoreGraphics
import Foundation

/// One drawing of a tile card (QA-378): its header and its tiles ask for the same plan, which is made once, and each text
/// is measured once for it. A plan tries the same few names at the same few sizes in every grid, and again for each step
/// of a notice: thousands of measurements without this. Made anew for each drawing, never shared or stored.
public final class PanelTileDrawing {
    public typealias Hyphens = @Sendable (_ word: String, _ name: String) -> [String.Index]
    public typealias Card = (_ body: CGSize, _ measure: PanelTileMeasure, _ hyphens: @escaping Hyphens) -> PanelTileCard
    private let measure: PanelTileMeasure
    private let hyphens: Hyphens
    private let card: Card
    private let lock = NSLock()
    /// The last two sizes asked for: the header's, and the tiles' if it was rounded otherwise.
    private var made: [(size: CGSize, drawing: PanelTileCard.Drawing)] = []

    /// Everything but the body's size is fixed here for the whole drawing: the panel, the card's size and look in `card`,
    /// the text size setting and the text scale in `measure`.
    public init(measure: PanelTileMeasure, hyphens: @escaping Hyphens = { panelSystemHyphens($0, name: $1) }, card: @escaping Card) {
        self.measure = measure.kept(); self.hyphens = panelKeptHyphens(hyphens); self.card = card
    }

    /// The card as drawn in a body of `size`. SwiftUI asks more than once, in any order.
    public func callAsFunction(_ size: CGSize) -> PanelTileCard.Drawing {
        lock.lock(); defer { lock.unlock() }
        if let known = made.first(where: { $0.size == size }) { return known.drawing }
        let drawing = card(size, measure, hyphens).drawing()
        made = made.suffix(1) + [(size, drawing)]
        return drawing
    }
}

/// What was asked once, kept as long as its owner.
private final class PanelKept<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Key: Value] = [:]

    func value(_ key: Key, _ make: () -> Value) -> Value {
        lock.lock(); defer { lock.unlock() }
        if let known = values[key] { return known }
        let made = make()
        values[key] = made
        return made
    }
}

/// A text by its exact bytes: `String` also calls "é" and "e" with an accent mark equal, whose indexes differ.
private struct PanelExactText: Hashable {
    let text: String
    init(_ text: String) { self.text = text }
    static func == (a: Self, b: Self) -> Bool { a.text.utf8.elementsEqual(b.text.utf8) }
    func hash(into hasher: inout Hasher) { hasher.combine(text) }
}

private struct PanelNameKey: Hashable {
    let lines: [PanelExactText], step: PanelTileNameStep, scale: CGFloat
    init(_ lines: [String], _ font: PanelTileNameFont) { self.lines = lines.map(PanelExactText.init); step = font.step; scale = font.scale }
}

private struct PanelLineKey: Hashable {
    let text: PanelExactText, scale: CGFloat
    init(_ text: String, _ scale: CGFloat) { self.text = PanelExactText(text); self.scale = scale }
}

private struct PanelWordKey: Hashable {
    let word: PanelExactText, name: PanelExactText
}

extension PanelTileMeasure {
    /// The same measure, asking for each text in each font once.
    func kept() -> PanelTileMeasure {
        let real = self
        let names = PanelKept<PanelNameKey, CGFloat>(), heights = PanelKept<PanelNameKey, CGFloat>()
        let readings = PanelKept<PanelLineKey, CGFloat>(), readingHeights = PanelKept<PanelLineKey, CGFloat>()
        var kept = PanelTileMeasure(
            name: { text, font in names.value(PanelNameKey([text], font)) { real.name(text, font) } },
            nameHeight: { lines, font in heights.value(PanelNameKey(lines, font)) { real.nameHeight(lines, font) } },
            reading: { text, scale in readings.value(PanelLineKey(text, scale)) { real.reading(text, scale) } },
            readingHeight: { text, scale in readingHeights.value(PanelLineKey(text, scale)) { real.readingHeight(text, scale) } },
            moreLineHeight: moreLineHeight)
        kept.action = action?.kept()
        return kept
    }
}

private extension PanelActionMeasure {
    func kept() -> PanelActionMeasure {
        let real = self, glyphs = PanelKept<PanelExactText, CGFloat>(), lines = PanelKept<PanelLineKey, CGFloat>()
        return PanelActionMeasure(glyphWidth: { icon in glyphs.value(PanelExactText(icon)) { real.glyphWidth(icon) } },
                                  line: { text, scale in lines.value(PanelLineKey(text, scale)) { real.line(text, scale) } })
    }
}

/// `hyphens`, asked once for each word of each name.
func panelKeptHyphens(_ hyphens: @escaping PanelTileDrawing.Hyphens) -> PanelTileDrawing.Hyphens {
    let kept = PanelKept<PanelWordKey, [String.Index]>()
    return { word, name in kept.value(PanelWordKey(word: PanelExactText(word), name: PanelExactText(name))) { hyphens(word, name) } }
}
