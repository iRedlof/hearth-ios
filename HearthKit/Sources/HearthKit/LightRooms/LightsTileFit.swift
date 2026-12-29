import CoreGraphics
import Foundation

/// Words ready to draw: broken into lines by hand, at `scale` of their style's size.
public struct LightsFittedText: Equatable, Sendable {
    public let text: String
    public let scale: CGFloat

    public init(text: String, scale: CGFloat) { self.text = text; self.scale = scale }
}

/// A tile's two lines as fitted. `height` is what they take together.
public struct LightsTileText: Equatable, Sendable {
    public let name: LightsFittedText
    public let reading: LightsFittedText
    public let height: CGFloat
}

/// Fits the words of tiles into cells of one size. No "…" and nothing cut: it fits whole, or not at all.
struct LightsTileFit {
    /// 9 pt at the plain text size: a name is 12 pt, a state line 11.
    static let nameFloor: CGFloat = 0.75, readingFloor: CGFloat = 0.82
    /// All names of a page step down together…
    private static let sharedSteps: [CGFloat] = [1, 0.94, 0.88]
    /// …and then only those that still don't fit go to the floor, on three lines.
    private static let mixedSteps: [CGFloat] = [0.88, 0.82, nameFloor]
    /// Only for a single cell that is still too small, which takes the phone's largest text: the tile would
    /// be missing without them. At the very large text sizes they are over 9 pt as drawn: the last needs text grown 1.9 times.
    private static let lastSteps: [CGFloat] = [0.68, 0.6, 0.52, 0.45, 0.4]
    /// A room's count keeps its "on" down to these where the phone's text is large, never under the plain text size.
    private static let countSteps: [CGFloat] = [0.76, 0.7, 0.65, 0.6]
    /// Kept free above and below a tile's words.
    private static let slack: CGFloat = 3

    let metrics: LightsRoomMetrics
    let measured: LightsMeasured

    /// The names' lines and sizes for every tile, or nil when one can't be shown whole. `words` are all a
    /// tile may ever have to say in this cell; each must fit in some form, so no state changes the grid.
    /// `splits`: a word may break across lines.
    func names(_ tiles: [LightsRoomTile], words: (LightsRoomTile) -> [[String]], size: CGSize,
               splits: Bool = false) -> [LightsFittedText]? {
        guard size.width > 2 * metrics.tilePadding, size.height > 0 else { return nil }
        func fit(_ tile: LightsRoomTile, _ scale: CGFloat, _ lines: Int, _ splits: Bool = false) -> LightsFittedText? {
            name(tile, words(tile), size, scale, lines, splits: splits)
        }
        for scale in Self.sharedSteps {
            if let all = allOrNothing(tiles, { fit($0, scale, 2) }) { return all }
        }
        for scale in Self.mixedSteps {
            if let all = allOrNothing(tiles, { fit($0, scale, 2) ?? fit($0, Self.nameFloor, 3, splits) }) { return all }
        }
        guard splits else { return nil }
        for scale in Self.lastSteps {
            if let all = allOrNothing(tiles, { fit($0, scale, 3, true) }) { return all }
        }
        return nil
    }

    /// `tile` with its name as fitted, saying what it says now.
    func text(_ tile: LightsRoomTile, name: LightsFittedText, size: CGSize) -> LightsTileText {
        let lines = name.text.isEmpty ? 0 : name.text.split(separator: "\n").count
        // Smaller only here: the grid is chosen without it, so it stays the same.
        let top = reading(tile.readings, tile, size, name.scale, smaller: opens(tile) ? Self.countSteps.filter { $0 * textGrowth >= 1 } : [])
            // Only when even the last resort is too small for it.
            ?? (LightsFittedText(text: tile.readings.last ?? "", scale: Self.readingFloor), rowHeight(tile, Self.readingFloor))
        return LightsTileText(name: name, reading: top.0, height: top.1 + (lines == 0 ? 0 : nameHeight(lines, name.scale) + gap(tile)))
    }

    /// `text` with its state words no larger than `scale`.
    func text(_ text: LightsTileText, of tile: LightsRoomTile, readingAtMost scale: CGFloat) -> LightsTileText {
        guard scale < text.reading.scale else { return text }
        return LightsTileText(name: text.name, reading: LightsFittedText(text: text.reading.text, scale: scale),
                              height: text.height - rowHeight(tile, text.reading.scale) + rowHeight(tile, scale))
    }

    // MARK: - One tile

    private func name(_ tile: LightsRoomTile, _ words: [[String]], _ size: CGSize, _ scale: CGFloat, _ lines: Int,
                      splits: Bool) -> LightsFittedText? {
        let wrapped = panelWrappedLines(tile.name, width: size.width - 2 * metrics.tilePadding, lines: lines) { measured.width($0, .name, scale) }
        let whole = wrapped.flatMap { splits || $0.joined(separator: " ") == tile.name ? $0 : nil }
        // The offline cell's names may give way; its count never does.
        guard let shown = whole ?? (tile.kind == .offline ? [] : nil) else { return nil }
        var tallest: CGFloat = 0
        for forms in words {
            guard let row = reading(forms, tile, size, scale) else { return nil }
            tallest = max(tallest, row.1)
        }
        let height = tallest + (shown.isEmpty ? 0 : nameHeight(shown.count, scale) + gap(tile))
        guard height <= size.height - Self.slack else {
            return tile.kind == .offline && tallest <= size.height ? LightsFittedText(text: "", scale: scale) : nil
        }
        return LightsFittedText(text: shown.joined(separator: "\n"), scale: scale)
    }

    private func reading(_ forms: [String], _ tile: LightsRoomTile, _ size: CGSize, _ nameScale: CGFloat,
                         smaller: [CGFloat] = []) -> (LightsFittedText, CGFloat)? {
        let floor = nameScale < Self.nameFloor ? nameScale : Self.readingFloor, largest = max(nameScale, floor)
        let width = size.width - 2 * metrics.tilePadding - (opens(tile) ? metrics.chevron : metrics.disk + metrics.diskGap)
        for form in forms {
            let style: LightsTextStyle = isInPill(tile, form) ? .count : .reading
            for scale in [largest] + ([0.94, 0.88, floor] + smaller).filter({ $0 < largest }) {
                let room = width - (isInPill(tile, form) ? 2 * metrics.pillHorizontal * scale : 0)
                if measured.width(form, style, scale) <= room { return (LightsFittedText(text: form, scale: scale), rowHeight(tile, scale)) }
            }
        }
        return nil
    }

    /// How far the phone's text size has grown a line past the card's own.
    private var textGrowth: CGFloat { measured.line(.reading) / (LightsRoomMetrics.plainLine * metrics.growth) }

    /// Only a live count has the pill. A dark room may get one, so this goes by the words.
    private func isInPill(_ tile: LightsRoomTile, _ form: String) -> Bool {
        opens(tile) && form.first?.isNumber == true
    }

    private func opens(_ tile: LightsRoomTile) -> Bool { if case .opens = tile.kind { true } else { false } }
    private func gap(_ tile: LightsRoomTile) -> CGFloat { opens(tile) ? metrics.roomGap : metrics.lineGap }
    private func nameHeight(_ lines: Int, _ scale: CGFloat) -> CGFloat { CGFloat(lines) * measured.line(.name, scale) }

    private func rowHeight(_ tile: LightsRoomTile, _ scale: CGFloat) -> CGFloat {
        let line = measured.line(opens(tile) ? .count : .reading, scale)
        return opens(tile) ? line + 2 * metrics.pillVertical * scale : max(metrics.disk, line)
    }

    private func allOrNothing<Value>(_ tiles: [LightsRoomTile], _ fit: (LightsRoomTile) -> Value?) -> [Value]? {
        var all: [Value] = []
        for tile in tiles {
            guard let value = fit(tile) else { return nil }
            all.append(value)
        }
        return all
    }
}
