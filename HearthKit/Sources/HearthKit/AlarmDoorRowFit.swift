import Foundation

/// One way to lay out the single front-door row (name / state / third line, key on the right).
///
/// The row never cuts a name, a state or its third line with "…". Short of room it gives way in
/// this order: the third line goes first (a little smaller where that fits it whole; a missing
/// door's "Pick another in Settings" may then wrap to two lines at a word; else it is dropped,
/// while the state and the key stay), then the key narrows (less padding, its label one size
/// down), then the name steps down a size. A name too long for one line wraps to two at a word,
/// then gives up the door glyph and steps down again; only if two lines still don't fit does
/// the last layout end it in "…" (the one allowed, owner 2026-12-06).
public struct AlarmDoorRowFit: Sendable, Hashable {
    /// The third line ("since 8:36 AM", "Last known · 9:41 AM", "Pick another in Settings") is drawn.
    public let showsDetail: Bool
    /// The third line's size as a share of its normal size.
    public let detailScale: Double
    /// The third line is drawn on two lines, split at a word (`alarmDoorDetailWrapped`).
    public let detailWrapped: Bool
    /// The key's narrow form: `AlarmDoorRowFitMetrics.narrowKeyPadding` and a label one size down.
    public let narrowKey: Bool
    /// The name's size as a share of its normal size.
    public let nameScale: Double
    /// The door glyph left of the name is drawn.
    public let showsGlyph: Bool
    /// The name is drawn on two lines, split at a word (`alarmWrapAtWord`).
    public let nameWrapped: Bool

    public init(showsDetail: Bool, detailScale: Double = 1, detailWrapped: Bool = false,
                narrowKey: Bool, nameScale: Double, showsGlyph: Bool = true, nameWrapped: Bool = false) {
        self.showsDetail = showsDetail
        self.detailScale = detailScale
        self.detailWrapped = detailWrapped
        self.narrowKey = narrowKey
        self.nameScale = nameScale
        self.showsGlyph = showsGlyph
        self.nameWrapped = nameWrapped
    }
}

/// What the single door row's third line is.
public enum AlarmDoorRowDetail: Sendable {
    case none
    /// "since 8:36 AM" or "Last known · 9:41 AM": one line or none.
    case since
    /// A missing door's "Pick another in Settings": one line, two lines, or none.
    case fix
}

public enum AlarmDoorRowFitMetrics {
    /// The narrow key's padding either side of its label (the normal key has
    /// `AlarmDoorRowsMetrics.buttonHorizontalPadding`).
    public static let narrowKeyPadding = 4.0
    /// The third line's smaller size, tried before it wraps or is dropped.
    public static let detailShrink = 0.8
    /// The narrow key's label, one size down: `.footnote` (12pt) for `.groupLabel` (13pt).
    public static let narrowKeyLabelScale = 12.0 / 13.0
    /// The name's sizes, largest first, once the third line and the key have given way; a
    /// wrapped name tries them again.
    public static let nameScales = [1.0, 12.0 / 13.0, 11.0 / 13.0]
}

extension AlarmSnapshot {
    /// What the single door row's third line is (`doorDetailLine`).
    public var doorDetailKind: AlarmDoorRowDetail {
        doorDetailLine == nil ? .none : doorMissing ? .fix : .since
    }
}

/// The single door row's layouts, the first that fits first.
public func alarmDoorRowFits(detail: AlarmDoorRowDetail) -> [AlarmDoorRowFit] {
    let metrics = AlarmDoorRowFitMetrics.self
    let full = AlarmDoorRowFit(showsDetail: true, narrowKey: false, nameScale: 1)
    let smaller = AlarmDoorRowFit(showsDetail: true, detailScale: metrics.detailShrink, narrowKey: false, nameScale: 1)
    let wrapped = AlarmDoorRowFit(showsDetail: true, detailWrapped: true, narrowKey: false, nameScale: 1)
    let dropped = AlarmDoorRowFit(showsDetail: false, narrowKey: false, nameScale: 1)
    let detailGivesWay: [AlarmDoorRowFit] = switch detail {
    case .none: []
    case .since: [smaller, dropped]
    case .fix: [smaller, wrapped, dropped]
    }
    let keepsDetail = detail == .none
    let narrowed = metrics.nameScales.map {
        AlarmDoorRowFit(showsDetail: keepsDetail, narrowKey: true, nameScale: $0)
    }
    let wrappedWithGlyph = AlarmDoorRowFit(showsDetail: keepsDetail, narrowKey: true, nameScale: 1, nameWrapped: true)
    let wrappedName = metrics.nameScales.map {
        AlarmDoorRowFit(showsDetail: keepsDetail, narrowKey: true, nameScale: $0, showsGlyph: false, nameWrapped: true)
    }
    return [full] + detailGivesWay + narrowed + [wrappedWithGlyph] + wrappedName
}

/// `line` on two lines, split at the space that leaves the longer half shortest
/// ("Pick another" / "in Settings"); nil for a single word.
public func alarmWrapAtWord(_ line: String) -> (String, String)? {
    let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard words.count > 1 else { return nil }
    let splits = (1..<words.count).map {
        (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " "))
    }
    return splits.min { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }
}
