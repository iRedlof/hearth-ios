import SwiftUI
import HearthKit

/// Amber banner shown when a connection needs sign-in.
/// Displays a lock icon, title, affected widgets detail, and a "Sign in" button.
struct SignInBanner: View {
    private let title: String
    private let detail: String?
    private let onFix: () -> Void

    init(title: String, detail: String? = nil, onFix: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.onFix = onFix
    }

    var body: some View {
        HearthBanner(icon: "lock.fill", title: title, detail: detail, actionTitle: "Sign in", action: onFix)
    }
}

// MARK: - Previews

#Preview("Sign-in banner — Light") {
    SignInBanner(
        title: "Home Assistant needs sign-in",
        detail: "Home alarm, Hallway thermostat, Lights and My car are paused",
        onFix: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("Sign-in banner — Dark") {
    SignInBanner(
        title: "Home Assistant needs sign-in",
        detail: "Home alarm, Hallway thermostat, Lights and My car are paused",
        onFix: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}

#Preview("No detail — Light") {
    SignInBanner(
        title: "ChargePoint needs sign-in",
        onFix: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("No detail — Dark") {
    SignInBanner(
        title: "ChargePoint needs sign-in",
        onFix: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}
