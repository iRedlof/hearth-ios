import Foundation

// MARK: The tracker's node colours (F-102)

/// Where a milestone stands in a run: passed, the one the run is on, or still to come.
public enum CpTrackerNode: Equatable, Sendable {
    case done, current, ahead

    /// `milestone`'s place in `state`. Not started (F-98): every milestone is ahead.
    public init(_ milestone: CpTrackerMilestone, in state: CpTrackerState) {
        guard let current = state.current else { self = .ahead; return }
        if milestone == current { self = .current }
        else { self = milestone.rawValue < current.rawValue ? .done : .ahead }
    }
}

/// The tracker's filled-node colours (ARGB). F-102 (owner, 2026-12-20): a milestone that has
/// happened keeps the run colour, so done nodes fill in the same orange as the current node. The
/// current node still reads as "where you are": it's larger and carries its side-state badge.
/// When the run is overdue only the current Done node turns red. Monochrome rendering doesn't use
/// these colours.
public enum CpTrackerPalette {
    /// Overdue's red, as approved: a status colour that's the same on every card style (as the
    /// run's orange is), never a dark-background fill.
    public static let overdueARGB: UInt32 = 0xFFFF5A4E
    /// The glyph on every filled node, done or current: white, as approved. On the overdue red it
    /// holds 3.08:1. On the run's orange it's 2.45:1, a known gap (QA-88). The rail text and
    /// VoiceOver carry the same state, so the tracker isn't its only carrier.
    public static let filledGlyphARGB: UInt32 = 0xFFFFFFFF

    /// The fill of `milestone`'s node in `state` on a run coloured `accentARGB`. Nil means the node
    /// is ahead (outlined, no fill).
    public static func fillARGB(_ milestone: CpTrackerMilestone, in state: CpTrackerState,
                                accentARGB: UInt32) -> UInt32? {
        switch CpTrackerNode(milestone, in: state) {
        case .done: accentARGB
        case .current: state.marker == .overdue ? overdueARGB : accentARGB
        case .ahead: nil
        }
    }
}
