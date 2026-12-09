import SwiftUI
import UIKit
import HearthKit

/// The Hearth Brain group's push row (Phase 3b, I7): "Pushes: on", or "Pushes: off" with what to
/// change ("Allow notifications", "Live Activities off", or what Hearth Brain said). Read when the
/// page shows and on each return to the app; a tap on a switch to change opens Hearth's Settings.
struct CpPushStatusRow: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var row: CpPushRow?

    var body: some View {
        Group {
            if let row, row.opensSettings {
                Button { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } } label: {
                    content(row) { HearthChevron() }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Hearth in Settings")
            } else {
                content(row) { EmptyView() }
            }
        }
        .accessibilityIdentifier("cp.brain.pushes")
        .task { row = await CpPushCenter.row() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { row = await CpPushCenter.row() }
        }
        // A registration finishing while the page is open (the first one, or a failure).
        .onReceive(NotificationCenter.default.publisher(for: CpPushCenter.outcomeDidChange)) { _ in
            Task { row = await CpPushCenter.row() }
        }
    }

    private func content<Trailing: View>(_ row: CpPushRow?, @ViewBuilder trailing: @escaping () -> Trailing) -> some View {
        HearthRow(icon: "bell.badge", hue: .red, title: row?.title ?? CpPushText.off,
                  subtitle: row?.subtitle ?? CpPushText.registering, subtitleWarn: row?.warn ?? false,
                  trailing: trailing)
    }
}
