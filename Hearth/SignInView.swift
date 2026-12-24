import SwiftUI
import UIKit
import AuthenticationServices
import WidgetKit
import HearthKit

/// Browser-based Home Assistant sign-in (OAuth / IndieAuth, as on Android).
/// HA hosts its own login page, which we open in an `ASWebAuthenticationSession`; on success HA
/// redirects to `hearth://auth-callback?code=…&state=…`, and we exchange the code for a refresh
/// token (persisted to the App Group so the widget can use it too). No long-lived token to paste.
///
/// This view lives in the app target (not `Shared/`) because `ASWebAuthenticationSession`
/// presentation and `UIApplication` are unavailable in the widget extension.
struct SignInView: View {
    var onSignedIn: () -> Void

    @StateObject private var auth = AuthCoordinator()
    @StateObject private var search = HaLanSearch()
    @State private var urlText = ""

    /// The address was just chosen elsewhere (the Web address sheet): open its sign-in at once.
    private let opensAtOnce: Bool

    init(initialURL: String? = nil, opensAtOnce: Bool = false, onSignedIn: @escaping () -> Void) {
        self.onSignedIn = onSignedIn
        self.opensAtOnce = opensAtOnce
        if let initialURL, !initialURL.isEmpty { _urlText = State(initialValue: initialURL) }
    }

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "house.lodge.fill")
                .font(HearthFont.heroLarge.font)
                .foregroundStyle(.tint)
            Text(HaSignInText.title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text(HaSignInText.body)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text(HaSignInText.fieldLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField(HaSignInText.placeholder, text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .submitLabel(.go)
                    .onSubmit { auth.signIn(base: urlText) }
                // Hearth's groups carry the page inset; this screen has its own padding already.
                // Tapping one of several servers found is the choice: its sign-in opens straight away.
                HaDiscoveryPanel(search: search, address: urlText) { picked in
                    urlText = picked
                    auth.signIn(base: picked)
                }
                .padding(.horizontal, -HearthMetrics.groupInset)
                .padding(.top, 4)
            }
            .padding(.top, 8)

            Button {
                auth.signIn(base: urlText)
            } label: {
                HStack(spacing: 8) {
                    if auth.busy { ProgressView().tint(.white) }
                    Text(auth.busy ? HaSignInText.opening : HaSignInText.signIn)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(auth.busy || urlText.trimmingCharacters(in: .whitespaces).isEmpty)

            if !auth.status.isEmpty {
                Text(auth.status)
                    .font(.footnote)
                    .foregroundStyle(auth.isError ? HearthColor.red(.dark) : HearthColor.sub(.dark))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(28)
        .background(HearthColor.page(.dark).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            auth.onSignedIn = onSignedIn
            if opensAtOnce { auth.signIn(base: urlText) }
        }
        .onChange(of: urlText) { _, _ in if auth.isError { auth.clearStatus() } }
        // First run: look for Home Assistant on this Wi-Fi by itself (Android's set-up does).
        .haAutoDiscover(search, text: $urlText)
    }
}

/// Owns the `ASWebAuthenticationSession` and the sign-in state. A `@MainActor` reference type so the
/// mutable UI state (`busy`/`status`) is actor-isolated — this avoids the Swift 6 "mutating captured
/// `self`" trouble you hit when driving an escaping completion handler from a SwiftUI `struct` View.
@MainActor
final class AuthCoordinator: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published var busy = false
    @Published var status = ""
    @Published var isError = false
    var onSignedIn: (() -> Void)?

    private var session: ASWebAuthenticationSession?

    func signIn(base rawBase: String) {
        guard !busy else { return }
        let base: String
        switch haSignInAddress(rawBase) {
        case .ready(let address): base = address
        case .empty: return
        case .homeWifiOnly: set(HaSignInText.homeWifiOnly, error: true); return
        case .invalid: set(HaSignInText.invalid, error: true); return
        }
        let state = UUID().uuidString
        guard let authURL = HaAuth.authorizeURL(base, state: state) else {
            set(HaSignInText.invalid, error: true); return
        }
        set(HaSignInText.openingDetail, error: false)
        busy = true

        // The completion closure runs outside the main actor; extract only Sendable values
        // (URL/Bool/String) and hop back onto the main actor before touching @Published state.
        let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: "hearth") { [weak self] callback, error in
            let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
            let failed = error != nil && !cancelled
            Task { @MainActor in
                self?.finish(base: base, state: state, callback: callback, cancelled: cancelled, failed: failed)
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false   // reuse any existing HA browser cookie
        self.session = session
        session.start()
    }

    private func finish(base: String, state: String, callback: URL?, cancelled: Bool, failed: Bool) {
        if cancelled { busy = false; set(HaSignInText.cancelled, error: false); return }
        if failed {
            busy = false; set(HaSignInText.unreachable, error: true); return
        }
        guard let callback,
              let comps = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              let code = comps.queryItems?.first(where: { $0.name == "code" })?.value,
              comps.queryItems?.first(where: { $0.name == "state" })?.value == state else {
            // A mismatched/absent `state` means the response wasn't the one we initiated — reject it.
            busy = false; set(HaSignInText.unfinished, error: true); return
        }
        Task { await exchange(base: base, code: code) }
    }

    private func exchange(base: String, code: String) async {
        do {
            let tokens = try await HaAuth.exchange(base, code)
            guard let refresh = tokens.refresh, !refresh.isEmpty else {
                busy = false
                set(HaSignInText.unfinished, error: true)
                return
            }
            var cfg = HaConfigStore.load() ?? HaConfig(baseUrl: "", token: "", entityId: "")
            cfg.baseUrl = base
            cfg.refreshToken = refresh
            cfg.token = ""                       // OAuth supersedes any long-lived token
            try HaConfigStore.save(cfg)
            await HaAuth.shared.forget()          // drop any stale cached access token
            WidgetReloads.all(.app)
            busy = false
            set(HaSignInText.signedIn, error: false)
            onSignedIn?()
        } catch {
            busy = false
            set(haSignInFailureText(error), error: true)
        }
    }

    private func set(_ text: String, error: Bool) { status = text; isError = error }
    func clearStatus() { set("", error: false) }

    // Called by the system on the main thread to find a window to present over.
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
            return windows.first(where: { $0.isKeyWindow }) ?? windows.first ?? ASPresentationAnchor()
        }
    }
}

private enum TrialOnly {
    static let words = "HEARTH CHECKS THE HOUSE"
    static func reloads() {
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.lights")
        WidgetCenter.shared
            .reloadTimelines(ofKind: "com.rohit.hearth.lights")
    }
}
