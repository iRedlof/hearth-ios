import CoreGraphics

/// The slot a two-panel card is drawn in. Medium is the designed card. Large (Lights, Favourites
/// and Activity, which shipped large first) is its own layout: more tiles or rows, and type,
/// glyphs and gaps grown by `growth`. A tile is never stretched to fill a tall slot.
public enum PanelSize: Sendable, Equatable {
    case medium
    case large

    /// What a large card's type, glyphs and gaps are multiplied by: Android's collection-type cap
    /// (`BeaconScale` CONTROL_TYPE_CAP), the most a list or grid card's text grows.
    public var growth: CGFloat {
        switch self {
        case .medium: 1
        case .large: PanelSizeLimits.largeGrowth
        }
    }

    /// The tile grids offered to `ViewThatFits`, fullest first. Large tries four rows of two, then
    /// three, before the medium card's own layouts (Larger text, long names).
    public var tileChoices: [PanelTileFit] {
        switch self {
        case .medium: PanelTileFit.choices
        case .large:
            PanelSizeLimits.largeTileRows.flatMap { rows in
                [PanelTileFit(rows: rows, roomy: true), PanelTileFit(rows: rows, roomy: false)]
            } + PanelTileFit.choices
        }
    }

    /// Row lists (Activity) offered to `ViewThatFits`, most rows first.
    public var rowChoices: [Int] {
        switch self {
        case .medium: PanelRowFit.choices
        case .large: Array((1...PanelSizeLimits.largeMaxRows).reversed())
        }
    }
}

public enum PanelSizeLimits {
    public static let largeGrowth: CGFloat = 1.12
    /// A large grid's row counts, tried before the medium ones.
    public static let largeTileRows = [4, 3]
    /// The most rows a large list holds.
    public static let largeMaxRows = 10
}
