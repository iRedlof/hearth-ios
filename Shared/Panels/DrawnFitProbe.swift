import SwiftUI

extension View {
    /// DEBUG builds only: a measured line's width (`need`, the widest of its lines as measured) and
    /// the words it draws, as its accessibility value, so a render test can prove it was drawn
    /// whole: its frame at least as wide as measured and no "…" (QA-154, F-108b/d). Release builds
    /// carry nothing.
    func drawnFit(need: CGFloat, drawn: [String]) -> some View {
        #if DEBUG
        accessibilityValue("fit:need=\(String(format: "%.1f", Double(need)));drawn=\(drawn.joined(separator: " / "))")
        #else
        self
        #endif
    }
}
