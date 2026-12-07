import Foundation

/// One way to lay out the single front-door row (name / state / third line, key on the right).
///
/// The row never cuts a name, a state or its third line with "…". Short of room it gives way in
/// this order: the third line goes first (a little smaller where that fits it whole; a missing
/// door's "Pick another in Settings" may then wrap to two lines at a word; else it is dropped,
/// while the state and the key stay), then the key narrows (less padding, its label one size
/// down), and last the name steps down a size, keeping its whole text.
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

    public init(showsDetail: Bool, detailScale: Double = 1, detailWrapped: Bool = false,
                narrowKey: Bool, nameScale: Double) {
        self.showsDetail = showsDetail
        self.detailScale = detailScale
        self.detailWrapped = detailWrapped
        self.narrowKey = narrowKey
        self.nameScale = nameScale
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
    /// The name's sizes, largest first, once the third line and the key have given way.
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
    let narrowed = metrics.nameScales.map {
        AlarmDoorRowFit(showsDetail: detail == .none, narrowKey: true, nameScale: $0)
    }
    return [full] + detailGivesWay + narrowed
}

/// `line` on two lines, split at the space that leaves the longer half shortest
/// ("Pick another" / "in Settings"); nil for a single word.
public func alarmDoorDetailWrapped(_ line: String) -> (String, String)? {
    let words = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard words.count > 1 else { return nil }
    let splits = (1..<words.count).map {
        (words[..<$0].joined(separator: " "), words[$0...].joined(separator: " "))
    }
    return splits.min { max($0.0.count, $0.1.count) < max($1.0.count, $1.1.count) }
}
