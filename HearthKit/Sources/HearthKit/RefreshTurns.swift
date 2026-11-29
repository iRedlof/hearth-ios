import Foundation

/// How many times a widget's reload button has been tapped. The button's arrow is drawn turned by
/// that many full turns, so each tap's fresh drawing differs from the last by exactly one turn —
/// which iOS animates as a single spin when the new reading lands. A widget cannot run a looping
/// animation of its own (Android swaps the arrow for a spinner while it checks).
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
}
