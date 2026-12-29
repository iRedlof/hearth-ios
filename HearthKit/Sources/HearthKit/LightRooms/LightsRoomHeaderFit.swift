import CoreGraphics
import Foundation

/// The header's words as fitted. What isn't here isn't drawn, and is spoken.
public struct LightsRoomHeaderFit: Equatable, Sendable {
    /// Between a room's name and its "1/2".
    public static let partGap: CGFloat = 4

    public let status: String?
    /// "of 32", "3 offline" or both.
    public let detail: String?
    public let showsStamp: Bool
    public let titleSize: CGFloat
    /// The name broken into the lines it is drawn on.
    public let title: String
    /// How large the status and the detail are.
    public let scale: CGFloat
    /// How large a room's "1/2" is.
    public let partScale: CGFloat
    /// False when even the smallest doesn't fit: the view logs it, and the tests forbid it.
    public let isWhole: Bool
}

/// Fits the header's one row, giving words up in the spec's order (§4). The title, the back key and ↻ never go.
struct LightsRoomHeaderFitter {
    static let titleSizes: [CGFloat] = [16, 14.5, 13]
    /// On two lines, 9 pt or more.
    private static let smallTitles: [CGFloat] = [12, 11, 10, 9]
    /// The words' last sizes, 9 pt or more.
    private static let tightScales: [CGFloat] = [0.94, 0.88, 0.82]
    /// Two title lines may stand this far out of the row.
    private static let titleOverhang: CGFloat = 4
    /// Only the smallest widget (292 pt, 266 without its padding) is narrower than this.
    private static let smallestWidth: CGFloat = 280
    private static let comparedAt: CGFloat = 20

    let panel: LightsRoomPanel
    let width: CGFloat
    let metrics: LightsRoomMetrics
    let measured: LightsMeasured
    /// Card style's small print is off: "Checked" isn't drawn, so it takes no room.
    var hidesStamp = false

    private struct Words {
        var status: String?, detail: String?, stamp = false, scale: CGFloat = 1, partScale: CGFloat = 1

        /// None of them larger than `limit`.
        func beside(_ limit: CGFloat) -> Words {
            Words(status: status, detail: detail, stamp: stamp, scale: min(scale, limit), partScale: min(partScale, limit))
        }
    }

    func fit() -> LightsRoomHeaderFit {
        let forms = panel.status?.forms ?? [], smallest = Self.titleSizes[Self.titleSizes.count - 1]
        // "All off · 32" gives its count up with "of 32"; the other words only after the title shrank.
        let bare = panel.status?.tone == .quiet ? forms.last : forms.first
        var steps: [(Words, CGFloat)] = [
            (Words(status: forms.first, detail: detail, stamp: drawsStamp), Self.titleSizes[0]),
            (Words(status: forms.first, detail: panel.total, stamp: drawsStamp), Self.titleSizes[0]),
            (Words(status: forms.first, detail: panel.total), Self.titleSizes[0]),
        ]
        steps += Self.titleSizes.map { (Words(status: bare), $0) }
        steps += forms.dropFirst().map { (Words(status: $0), smallest) }
        for (words, size) in steps {
            let words = words.beside(limit(size))
            if rowWidth(words, size) <= width { return made(words, size) }
        }
        if let fit = twoLines(Words(status: forms.last)) { return fit }
        for scale in Self.tightScales {
            let words = Words(status: forms.last, scale: scale)
            let beside = words.beside(limit(smallest))
            if rowWidth(beside, smallest) <= width { return made(beside, smallest) }
            if let fit = twoLines(words) { return fit }
        }
        return made(Words(status: forms.last, scale: Self.tightScales[Self.tightScales.count - 1]), smallest, isWhole: false)
    }

    /// On the smallest widget nothing beside a room's name on one line is larger than the name, but 9 pt or more.
    private func limit(_ titleSize: CGFloat) -> CGFloat {
        guard case .back = panel.title, width < Self.smallestWidth else { return 1 }
        // Lines are measured in whole points, rounded up: compared 20 times as large, less that point, the words never end up larger.
        let ratio = (measured.titleLine(titleSize * Self.comparedAt) - 1) / measured.line(.count, Self.comparedAt)
        return min(1, max(Self.tightScales[Self.tightScales.count - 1], ratio))
    }

    private var drawsStamp: Bool { panel.checked != nil && !hidesStamp }

    private var detail: String? {
        let parts = [panel.total, panel.offline].compactMap { $0 }
        // "All off · 32" has no "of 32" for it to follow, and no pill to set it apart.
        let lead = panel.total == nil && panel.status?.tone == .quiet ? "· " : ""
        return parts.isEmpty ? nil : lead + parts.joined(separator: " · ")
    }

    /// A room's name on two lines beside the shortest count.
    private func twoLines(_ words: Words) -> LightsRoomHeaderFit? {
        guard case .back(let name) = panel.title else { return nil }
        let left = width - (rowWidth(words, Self.smallTitles[0]) - measured.title(name, Self.smallTitles[0]))
        for size in Self.smallTitles where 2 * measured.titleLine(size) <= metrics.headerHeight + Self.titleOverhang {
            if let lines = panelWrappedLines(name, width: left, lines: 2, measure: { measured.title($0, size) }), lines.joined(separator: " ") == name {
                return made(words, size, title: lines.joined(separator: "\n"))
            }
        }
        return nil
    }

    private func made(_ words: Words, _ size: CGFloat, title: String? = nil, isWhole: Bool = true) -> LightsRoomHeaderFit {
        LightsRoomHeaderFit(status: words.status, detail: words.detail, showsStamp: words.stamp, titleSize: size, title: title ?? name,
                            scale: words.scale, partScale: words.partScale, isWhole: isWhole)
    }

    // MARK: - Widths

    private var name: String {
        switch panel.title {
        case .home: LightsRoomCopy.title
        case .back(let name): name
        }
    }

    private func rowWidth(_ words: Words, _ size: CGFloat) -> CGFloat {
        let extra = panel.title == .home ? metrics.titleChevron : metrics.headerHeight + metrics.titleGap
        let part = panel.part.map { measured.width($0, .reading, words.partScale) + LightsRoomHeaderFit.partGap } ?? 0
        return measured.title(name, size) + extra + part + middle(words) + metrics.headerGap + (words.stamp ? stamp : 0)
            + (panel.showsReload ? metrics.headerHeight : 0)
    }

    private func middle(_ words: Words) -> CGFloat {
        let hasPill = panel.status?.tone == .lit || panel.status?.tone == .was
        let status = words.status.map { measured.width($0, .count, words.scale) + (hasPill ? 2 * metrics.pillHorizontal * words.scale : 0) }
        let parts = [status, words.detail.map { measured.width($0, .reading, words.scale) }].compactMap { $0 }
        return parts.isEmpty ? 0 : metrics.titleGap + parts.reduce(0, +) + CGFloat(parts.count - 1) * metrics.countGap
    }

    private var stamp: CGFloat {
        guard let checked = panel.checked else { return 0 }
        return max(measured.width(LightsRoomCopy.checked, .reading), measured.width(checked, .reading)) + metrics.stampGap
    }
}
