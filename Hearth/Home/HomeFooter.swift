import SwiftUI
import HearthKit

/// Version footer: the version, and "Check for updates" where there is somewhere to check.
struct HomeFooter: View {
    @Environment(\.colorScheme) var colorScheme

    private var versionText: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let buildVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return hearthVersionString(short: shortVersion, build: buildVersion)
    }

    /// TestFlight is where this build's updates arrive; other builds have nothing to check.
    private var updateSource: HearthUpdateSource {
        hearthUpdateSource(receiptName: Bundle.main.appStoreReceiptURL?.lastPathComponent,
                           hasEmbeddedProfile: Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") != nil)
    }

    var body: some View {
        VStack(spacing: 8) {
            Text(versionText)
                .font(HearthFont.subtitle.font)
                .foregroundStyle(HearthColor.mute(colorScheme))

            if let url = updateSource.url {
                Link(destination: url) {
                    Text("Check for updates")
                        .font(HearthFont.subtitle.font)
                        .foregroundStyle(HearthColor.mute(colorScheme))
                }
                .accessibilityHint("Opens TestFlight")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
    }
}

#Preview("Light") {
    HomeFooter()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    HomeFooter()
        .preferredColorScheme(.dark)
}
