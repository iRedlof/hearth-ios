import Foundation

/// How many times a widget's reload control has been tapped. The arrow is drawn turned by that
/// many full turns, plus one while the control is in its tapped ("checking") state. Apple allows
/// a widget animation at most two seconds, so the arrow cannot keep spinning while a check runs
/// (Android swaps it for a spinner); it turns once when tapped and stays there.
public enum RefreshTurns {
    /// Taps on a button that reloads every widget.
    public static let allKey = "widget.refreshTurns.all"

    /// Where one widget kind's taps are kept. An empty kind is the reload-everything button.
    public static func key(kind: String) -> String {
        kind.isEmpty ? allKey : "widget.refreshTurns." + kind
    }

    /// The turns to draw for a kind: its own taps plus every reload-everything tap.
    public static func turns(kind: String, read: (String) -> Int) -> Int {
        kind.isEmpty ? read(allKey) : read(key(kind: kind)) &+ read(allKey)
    }

    /// Record one more tap for a kind.
    public static func bump(kind: String, read: (String) -> Int, write: (String, Int) -> Void) {
        let key = key(kind: kind)
        write(key, read(key) &+ 1)
    }

    /// The arrow's rotation for that many turns.
    public static func degrees(_ turns: Int) -> Double { Double(turns) * 360 }

    /// The arrow's rotation given the control's state. From the tap the arrow is one turn further
    /// on (iOS animates that as a spin); the tap is counted before the fresh drawing, so the new
    /// drawing has the same angle and the arrow does not unwind.
    public static func degrees(turns: Int, checking: Bool) -> Double {
        degrees(turns &+ (checking ? 1 : 0))
    }
}
