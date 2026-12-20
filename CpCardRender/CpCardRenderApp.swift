import SwiftUI
import HearthKit

/// QA-73 render harness (its own app target, in no shipping scheme; it never ships): on launch it
/// draws every card stage with the app's real views (`CpCardView`) through `ImageRenderer`, writes
/// `Documents/card-stages/*.png`, `manifest.json` and `status.txt`, and shows the status.
@main
struct CpCardRenderApp: App {
    init() { HearthFontRegistration.registerIfNeeded() }

    var body: some Scene {
        WindowGroup { CpCardRenderStatusView() }
    }
}

struct CpCardRenderStatusView: View {
    @State private var status = "card-stages-working"

    var body: some View {
        Text(status)
            .font(.caption.monospaced())
            .padding()
            .task { status = CpCardRenderer.run() }
    }
}
