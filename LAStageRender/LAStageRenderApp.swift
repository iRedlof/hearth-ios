import SwiftUI
import HearthKit

/// SCRATCH render host (never committed): on launch, draws every ChargePoint Live Activity stage
/// with the app's real views (Shared/CpLiveLockScreenView.swift, Shared/CpLiveIslandViews.swift)
/// through ImageRenderer, writes Documents/la-stages/*.png + manifest.json + status.txt, and shows
/// the status.
@main
struct LAStageRenderApp: App {
    init() { HearthFontRegistration.registerIfNeeded() }

    var body: some Scene {
        WindowGroup { LAStageStatusView() }
    }
}

struct LAStageStatusView: View {
    @State private var status = "la-stages-working"

    var body: some View {
        Text(status)
            .font(.caption.monospaced())
            .padding()
            .task { status = LAStageRenderer.run() }
    }
}
