import CoreGraphics

/// What gives way, and in which order, when a two-panel widget is short of room (a small iPhone,
/// Larger text, long names). The views offer these to `ViewThatFits` first to last and SwiftUI
/// takes the first that fits the widget's height, so nothing overflows its box.

/// A tile grid (Lights, Quick actions, Favourites).
public struct PanelTileFit: Sendable, Equatable, Hashable {
    /// Grid rows shown; each holds `PanelLimits.tileColumns` tiles.
    public let rows: Int
    /// The pictured tile: glyph above the name (Lights, Favourites), names on two lines (Quick
    /// actions). When false the tile is one line shorter.
    public let roomy: Bool

    public var tileLimit: Int { rows * PanelLimits.tileColumns }

    /// All four tiles as pictured, then all four in the shorter form, then one row of two.
    public static let choices: [PanelTileFit] = [
        PanelTileFit(rows: PanelLimits.tileRows, roomy: true),
        PanelTileFit(rows: PanelLimits.tileRows, roomy: false),
        PanelTileFit(rows: 1, roomy: true),
        PanelTileFit(rows: 1, roomy: false),
    ]
}

/// A row list (Activity, Batteries): three rows, then two, then one.
public enum PanelRowFit {
    public static let choices: [Int] = Array((1...PanelLimits.maxRows).reversed())
}

/// A rail: the glyph and the answer shrink before any line of detail is given up.
public struct PanelRailFit: Sendable, Equatable, Hashable {
    public let iconSize: CGFloat
    /// The answer's size when it fits one line ("3 on").
    public let wordSize: CGFloat
    /// The answer's size when it may wrap ("3 not reporting").
    public let longWordSize: CGFloat
    /// Lines of detail kept; 0: none.
    public let detailLines: Int

    public static let choices: [PanelRailFit] = [
        PanelRailFit(iconSize: 34, wordSize: 25, longWordSize: 20, detailLines: 3),
        PanelRailFit(iconSize: 34, wordSize: 21, longWordSize: 17, detailLines: 3),
        PanelRailFit(iconSize: 26, wordSize: 21, longWordSize: 17, detailLines: 3),
        PanelRailFit(iconSize: 22, wordSize: 18, longWordSize: 15, detailLines: 3),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 3),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 2),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 1),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 0),
    ]
}

/// `items` in rows of `columns`, in order; the last row may be short.
public func panelRows<Item>(_ items: [Item], columns: Int) -> [[Item]] {
    guard columns > 0 else { return [] }
    return stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
}

/// F-106b: what a tile panel draws when a partial read's footer (its notice above its fix key)
/// shares the body: the tile grid, if any rows fit, and the notice's step (the view's forms: 0 the
/// full notice, then its short form at smaller type), or none (the key alone).
public struct PanelTileFooterFit: Sendable, Equatable {
    /// The grid drawn; nil: no tile rows.
    public let tiles: PanelTileFit?
    /// The notice step drawn; nil: no notice (only when nothing else lets the key fit).
    public let notice: Int?

    public init(tiles: PanelTileFit?, notice: Int?) { self.tiles = tiles; self.notice = notice }
}

/// The first layout that fits `available`, in the order things give way (F-106b): the notice
/// shortens, step by step, with the fullest grid; then the rows drop, the notice at its smallest;
/// then the notice above the key alone; last the key alone, which is never cut. `footerHeight`
/// measures a step as drawn, nil when that step can't be drawn (the short form needing two lines).
/// Measured by the view, never tried in `ViewThatFits` (F-100/F-111b).
public func panelTileFooterFit(available: CGFloat, fits: [PanelTileFit], gap: CGFloat, noticeSteps: Int,
                               gridHeight: (PanelTileFit) -> CGFloat,
                               footerHeight: (_ notice: Int?) -> CGFloat?) -> PanelTileFooterFit {
    let steps = Array(0..<max(noticeSteps, 0))
    let drawable = steps.filter { footerHeight($0) != nil }
    let smallest = drawable.last
    var candidates: [PanelTileFooterFit] = []
    let firstSteps: [Int?] = drawable.isEmpty ? [nil] : drawable
    if let first = fits.first { candidates += firstSteps.map { PanelTileFooterFit(tiles: first, notice: $0) } }
    candidates += fits.dropFirst().map { PanelTileFooterFit(tiles: $0, notice: smallest) }
    candidates.append(PanelTileFooterFit(tiles: nil, notice: smallest))
    for candidate in candidates {
        guard let footer = footerHeight(candidate.notice) else { continue }
        let grid = candidate.tiles.map { gridHeight($0) + gap } ?? 0
        if grid + footer <= available { return candidate }
    }
    return PanelTileFooterFit(tiles: nil, notice: nil)
}

/// The grid with no footer: the first that fits `available`, else the barest.
public func panelTileFit(available: CGFloat, fits: [PanelTileFit], gridHeight: (PanelTileFit) -> CGFloat) -> PanelTileFit {
    fits.first { gridHeight($0) <= available } ?? fits.last ?? PanelTileFit(rows: 1, roomy: false)
}

/// A notice's short form (F-106b, QA-154, F-106g, the same on Android): one or two words for
/// what went wrong ("Offline", "No response", "Refused", "Unavailable", "Couldn't update",
/// "Signed out", "Token rejected", "Not found"); any other notice its first words, before the colon or the dot.
/// VoiceOver keeps the full notice.
public func panelShortNotice(_ message: String) -> String {
    let head = panelNoticeHead(message)
    let lower = head.lowercased()
    if head.hasPrefix("Can't reach Home Assistant") { return "Offline" }
    if lower.contains("didn't respond") { return "No response" }
    if lower.contains("refused") || panelNoticeReplyCode(head) == 403 { return "Refused" }
    if head == "Home Assistant unavailable" || panelNoticeReplyCode(head).map({ $0 == 429 || (500...599).contains($0) }) == true {
        return PanelCopy.unavailable
    }
    if head.hasPrefix("Couldn't") || head.hasPrefix("Couldn’t") { return "Couldn't update" }
    if head.hasPrefix("Signed out") { return "Signed out" }
    // A 401 on a pasted token: the token was refused, not a sign-in that lapsed.
    if head.hasPrefix("Sign-in rejected") { return "Token rejected" }
    if head.hasPrefix("Not found") { return "Not found" }
    let cut = head.range(of: ":")?.lowerBound
    return cut.map { String(head[..<$0]).trimmingCharacters(in: .whitespaces) } ?? head
}

/// The notice without its "· last checked …" part.
private func panelNoticeHead(_ message: String) -> String {
    message.range(of: " · ").map { String(message[..<$0.lowerBound]).trimmingCharacters(in: .whitespaces) } ?? message
}

/// "Home Assistant replied 503": the code Home Assistant answered with.
private func panelNoticeReplyCode(_ head: String) -> Int? {
    let prefix = "Home Assistant replied "
    return head.hasPrefix(prefix) ? Int(head.dropFirst(prefix.count)) : nil
}

/// Which words a notice step draws (F-106g): the whole notice, the error without its
/// "· last checked …" part, or its short form.
public enum PanelNoticeForm: Sendable, Equatable {
    case full, withoutTime, short
}

/// The words of `message` in `form`.
public func panelNoticeText(_ message: String, _ form: PanelNoticeForm) -> String {
    switch form {
    case .full: message
    case .withoutTime: panelNoticeHead(message)
    case .short: panelShortNotice(message)
    }
}

/// One way to draw a notice: its form, at a scale of the caption type, on at most so many lines
/// (F-106g: the full form, then the error alone, on two; the short form on one, smaller in steps).
public struct PanelNoticeStep: Sendable, Equatable {
    public let form: PanelNoticeForm
    public let scale: CGFloat
    public let lines: Int

    public static let all = [PanelNoticeStep(form: .full, scale: 1, lines: 2), PanelNoticeStep(form: .withoutTime, scale: 1, lines: 2),
                             PanelNoticeStep(form: .short, scale: 1, lines: 1), PanelNoticeStep(form: .short, scale: 0.85, lines: 1),
                             PanelNoticeStep(form: .short, scale: 0.7, lines: 1)]
}

/// A notice as drawn: its step (into `PanelNoticeStep.all`) and its lines as broken.
public struct PanelNoticeFit: Sendable, Equatable {
    public let step: Int
    public let lines: [String]

    public init(step: Int, lines: [String]) { self.step = step; self.lines = lines }
}

/// QA-154: the first step whose words break whole into its lines in `room` (its text's width at
/// that step, beside the glyph) and with which the body still fits (`fits(step, lines)`). Nil: not
/// even the short form fits; the notice isn't drawn rather than drawn cut. Never "…".
public func panelNoticeFit(_ message: String, room: (Int) -> CGFloat, measure: (String, CGFloat) -> CGFloat,
                           fits: (_ step: Int, _ lines: Int) -> Bool) -> PanelNoticeFit? {
    for (index, step) in PanelNoticeStep.all.enumerated() {
        let text = panelNoticeText(message, step.form)
        guard let lines = panelWholeWordLines(text, width: room(index), lines: step.lines,
                                              measure: { measure($0, step.scale) }),
              fits(index, lines.count) else { continue }
        return PanelNoticeFit(step: index, lines: lines)
    }
    return nil
}
