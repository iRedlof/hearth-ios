import SwiftUI
import HearthKit

/// Large "Hearth" title for the Home screen. Nothing beside it, as on Android: sign out lives in
/// Home Assistant → Sign-in, and a pull on the page refreshes it.
struct HomeHeader: View {
    @Environment(\.colorScheme) var colorScheme

    var body: some View {
        Text("Hearth")
            .font(HearthFont.largeTitle.font)
            .foregroundStyle(HearthColor.ink(colorScheme))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.pagePadding)
            .padding(.top, 20)
            .accessibilityAddTraits(.isHeader)
    }
}

#Preview("Light") {
    HomeHeader()
        .preferredColorScheme(.light)
}

#Preview("Dark") {
    HomeHeader()
        .preferredColorScheme(.dark)
}
