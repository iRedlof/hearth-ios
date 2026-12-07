import Foundation

/// One way to lay out the single front-door row (name / state / "since …", key on the right).
///
/// The row never cuts a name or a status with "…". Short of width it gives way in this order:
/// the third line ("since …", or a missing door's "Pick another in Settings") goes first (set a
/// little smaller where that fits it whole, else dropped; the state and the key stay),
/// then the key narrows (less padding, its label one size down), and last the name steps down a
/// size, keeping its whole text.
public struct AlarmDoorRowFit: Sendable, Hashable {
    /// The third line ("since 8:36 AM", "Last known · 9:41 AM", "Pick another in Settings") is drawn.
    public let showsDetail: Bool
    /// The third line's size as a share of its normal size.
    public let detailScale: Double
    /// The key's narrow form: `AlarmDoorRowFitMetrics.narrowKeyPadding` and a label one size down.
    public let narrowKey: Bool
    /// The name's size as a share of its normal size.
    public let nameScale: Double

    public init(showsDetail: Bool, detailScale: Double = 1, narrowKey: Bool, nameScale: Double) {
        self.showsDetail = showsDetail
        self.detailScale = detailScale
        self.narrowKey = narrowKey
        self.nameScale = nameScale
    }
}

public enum AlarmDoorRowFitMetrics {
    /// The narrow key's padding either side of its label (the normal key has
    /// `AlarmDoorRowsMetrics.buttonHorizontalPadding`).
    public static let narrowKeyPadding = 4.0
    /// The third line's smaller size, tried before it is dropped.
    public static let detailShrink = 0.8
    /// The narrow key's label, one size down: `.footnote` (12pt) for `.groupLabel` (13pt).
    public static let narrowKeyLabelScale = 12.0 / 13.0
    /// The name's sizes, largest first, once the "since" line and the key have given way.
    public static let nameScales = [1.0, 12.0 / 13.0, 11.0 / 13.0]
}

/// The single door row's layouts, the first that fits first. `detailDroppable` is true when the
/// row has a third line, which gives way before the key or the name.
public func alarmDoorRowFits(detailDroppable: Bool) -> [AlarmDoorRowFit] {
    let metrics = AlarmDoorRowFitMetrics.self
    let full = AlarmDoorRowFit(showsDetail: true, narrowKey: false, nameScale: 1)
    let keepsDetail = !detailDroppable
    let sinceGivesWay = detailDroppable ? [
        AlarmDoorRowFit(showsDetail: true, detailScale: metrics.detailShrink, narrowKey: false, nameScale: 1),
        AlarmDoorRowFit(showsDetail: false, narrowKey: false, nameScale: 1)
    ] : []
    let narrowed = metrics.nameScales.map {
        AlarmDoorRowFit(showsDetail: keepsDetail, narrowKey: true, nameScale: $0)
    }
    return [full] + sinceGivesWay + narrowed
}
