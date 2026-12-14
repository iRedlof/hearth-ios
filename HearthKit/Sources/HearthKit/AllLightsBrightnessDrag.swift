import Foundation

/// What a drag that began on the brightness bar is doing.
public enum BrightnessDragIntent: Equatable, Sendable {
    /// Too short to tell yet.
    case undecided
    /// Mostly sideways: it sets the level.
    case adjust
    /// Mostly up or down: the page scrolls and the level is left alone.
    case scroll
}

/// How far a finger moves on the bar before the drag counts, in points. A tap moves less and does nothing.
public let brightnessDragSlop: Double = 8

/// A drag's intent from how far it has moved: undecided under `brightnessDragSlop`, then
/// `adjust` when it is more sideways than vertical, else `scroll` (the page wins a 45° tie).
public func brightnessDragIntent(dx: Double, dy: Double) -> BrightnessDragIntent {
    guard max(abs(dx), abs(dy)) >= brightnessDragSlop else { return .undecided }
    return abs(dx) > abs(dy) ? .adjust : .scroll
}
