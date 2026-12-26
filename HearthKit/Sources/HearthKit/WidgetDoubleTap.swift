import Foundation

/// A key that takes the place of the one just tapped is not taken for this long: the second tap of a
/// double tap lands on it (`AlarmDrawnKeys`, QA-253). ChargePoint's step has the same second.
public let widgetDoubleTapWindow: TimeInterval = 1

/// Whether a key that took another's place at `since` is still too new for a tap at `tapped`, by the rule of `AlarmDrawnKeys`.
/// nil, not known, never blocks, nor does a time after the tap (the clock was set back).
func widgetKeyIsNew(since: Date?, tapped: Date) -> Bool {
    since.map { (0..<widgetDoubleTapWindow).contains(tapped.timeIntervalSince($0)) } ?? false
}

/// A drawing first noted later than this after the command isn't the key's first: that note was lost
/// (a failed write), and the key has been there all along.
let widgetFirstDrawingLatest: TimeInterval = 5

/// Whether a tap whose action started at `tapped` is the double tap's second half. The second runs from
/// when the first tap was accepted, or from when its replacement key was first drawn if that came later: a
/// card can be drawn late, and nobody can tap a key before it is there. A drawing time after the tap (the
/// clock was set back) or past `widgetFirstDrawingLatest` doesn't count.
public func widgetIsDoubleTap(accepted: Date, firstDrawn: Date?, tapped: Date) -> Bool {
    let counts = firstDrawn.map { $0 <= tapped && $0.timeIntervalSince(accepted) <= widgetFirstDrawingLatest } ?? false
    let from = counts ? max(firstDrawn ?? accepted, accepted) : accepted
    return tapped.timeIntervalSince(from) < widgetDoubleTapWindow
}
