import SwiftUI

/// The fix: set where the widget sets it, around the styled card.
@MainActor enum Tree {
    static let name = "fix"
    static func loading(_ content: some View) -> some View {
        content.background(KeysProbe()).environment(\.drawsKeysOnly, true)
    }
}

private struct KeysProbe: View {
    @Environment(\.drawsKeysOnly) private var drawsKeysOnly
    var body: some View {
        let _ = (TreeProbe.seen = "\(drawsKeysOnly)")
        Color.clear
    }
}
