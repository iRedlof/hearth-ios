import SwiftUI
import HearthKit

/// The Connections section of the iOS Home dashboard.
/// Displays Home Assistant and ChargePoint connection status with tappable rows. The pill says the
/// state; the subtitle under each name says something the pill does not (`haConnectionSubtitle`).
struct ConnectionsSection: View {
    private let ha: HaConnectionStatus
    private let cp: CpConnectionStatus
    private let haSubtitle: String
    private let cpSubtitle: String
    /// Home Assistant did not answer the last check: the row says Offline, as the page does.
    private let haOffline: Bool
    /// Hearth Brain runs ChargePoint: the row says so, with the brain's state on the pill.
    private let cpBrain: CpBrainStatus?
    private let onTap: (HomeRoute) -> Void

    init(
        ha: HaConnectionStatus,
        cp: CpConnectionStatus,
        haSubtitle: String? = nil,
        cpSubtitle: String? = nil,
        haOffline: Bool = false,
        cpBrain: CpBrainStatus? = nil,
        onTap: @escaping (HomeRoute) -> Void
    ) {
        self.ha = ha
        self.cp = cp
        self.haSubtitle = haSubtitle ?? haConnectionSubtitle(ha, homeName: nil, lastContact: nil, pausedSince: nil, now: Date())
        self.cpSubtitle = cpSubtitle ?? cpConnectionSubtitle(cp, site: nil, plugsFree: nil)
        self.haOffline = haOffline
        self.cpBrain = cpBrain
        self.onTap = onTap
    }

    var body: some View {
        HearthGroup("Connections") {
            Button {
                onTap(.homeAssistant)
            } label: {
                HearthRow(
                    icon: "homekit",
                    hue: .blue,
                    title: "Home Assistant",
                    subtitle: haSubtitle
                ) {
                    if haOffline {
                        StatusPill(haHeroOffline().word, tone: haHeroOffline().tone)
                    } else {
                        StatusPill(ha.label, tone: ha.tone)
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                onTap(.chargePoint)
            } label: {
                HearthRow(
                    icon: "c.circle.fill",
                    hue: .orange,
                    title: "ChargePoint",
                    subtitle: cpBrain?.homeSubtitle ?? cpSubtitle,
                    subtitleWarn: cpBrain?.healthWarn ?? (cp == .needsSignIn)
                ) {
                    if let cpBrain {
                        StatusPill(cpBrain.pill, tone: cpBrain.pillTone)
                    } else {
                        StatusPill(cp.label, tone: cp.tone)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Previews

#Preview("Connected + Needs Sign-In — Light") {
    ConnectionsSection(
        ha: .connected,
        cp: .needsSignIn,
        onTap: { _ in }
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("Connected + Needs Sign-In — Dark") {
    ConnectionsSection(
        ha: .connected,
        cp: .needsSignIn,
        onTap: { _ in }
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}

#Preview("Not Set Up — Light") {
    ConnectionsSection(
        ha: .notSetUp,
        cp: .notSetUp,
        onTap: { _ in }
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("Not Set Up — Dark") {
    ConnectionsSection(
        ha: .notSetUp,
        cp: .notSetUp,
        onTap: { _ in }
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}
