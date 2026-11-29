import Foundation

/// How many times a widget's reload control has been tapped. The control's ring and dot take
/// this count as their identity, so the drawing that follows a tap is a new ring and dot: iOS
/// animates the old ring away as one ripple. A widget cannot run a looping animation of its own
/// (Android swaps its arrow for a spinner while it checks), and an automatic refresh, which no
/// tap counted, changes nothing and so stays still.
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
}
