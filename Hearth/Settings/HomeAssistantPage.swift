import SwiftUI
import HearthKit

/// Home Assistant settings page — status-first pushed page that re-skins existing HA connection surfaces.
/// Reuses existing logic from SettingsView, HaSettingsSections, SignInView, entity pickers.
@MainActor
struct HomeAssistantPage: View {
    @State private var config: HaConfig?
    @State private var editScope: String?
    @State private var checking = false
    @State private var heroOverride: HeroPresentation?
    @State private var showSignIn = false
    @State private var showAddress = false
    @State private var showSignInExplainer = false
    @State private var showSignOutConfirm = false
    @State private var saveError: String?
    @State private var resetTask: Task<Void, Never>?
    @State private var entityCount: Int?
    @State private var homeName = HaContactStore.homeName()
    @State private var lastContact = HaContactStore.lastContact()
    @State private var pausedSince = HaContactStore.pausedSince()

    let runtime: any SettingsRuntime
    let onChange: (HaConfig?) -> Void
    let initialReconnect: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(config: HaConfig?, runtime: any SettingsRuntime = LiveSettingsRuntime.shared,
         initialReconnect: Bool = false, onChange: @escaping (HaConfig?) -> Void) {
        _config = State(initialValue: config)
        self.runtime = runtime
        self.initialReconnect = initialReconnect
        self.onChange = onChange
        let current = runtime.loadHa()
        _editScope = State(initialValue: haSameConnection(current?.config, config) ? current?.scope : nil)
        _showSignIn = State(initialValue: initialReconnect)
    }

    var body: some View {
        HearthPage("Home Assistant") {
            Group {
                hero
                HearthFootnote(HaPageText.usedBy)

                // Connection Group
                HearthGroup("Connection") {
                    Button {
                        showAddress = true
                    } label: {
                        HearthRow(
                            icon: "globe.americas.fill",
                            hue: .blue,
                            title: "Web address",
                            subtitle: config?.baseUrl ?? "Not set"
                        ) {
                            HearthChevron()
                        }
                    }
                    .buttonStyle(.plain)

                    // While sign-in is needed the row says so in amber and signs in again; it
                    // never says "renews by itself" under a hero that says "Needs sign-in".
                    let needsSignIn = status == .needsSignIn
                    Button {
                        if needsSignIn { showSignIn = true } else { showSignInExplainer = true }
                    } label: {
                        HearthRow(
                            icon: needsSignIn ? "exclamationmark.triangle.fill" : "lock.shield.fill",
                            hue: needsSignIn ? .amber : .blue,
                            title: "Sign-in",
                            subtitle: haSignInRowSubtitle(status: status, usesLogin: config?.isSignedIn == true),
                            subtitleWarn: needsSignIn
                        ) {
                            HearthChevron()
                        }
                    }
                    .buttonStyle(.plain)
                }

            }
            .hearthContentAnimation(value: config?.baseUrl, reduceMotion: reduceMotion)
        }
        .task { await loadNames() }
        .task { await loadHomeDetails() }
        .onAppear { synchronizeConfig() }
        .sheet(isPresented: $showSignIn) {
            NavigationStack {
                SignInView(initialURL: config?.baseUrl) {
                    config = runtime.loadHa()?.config
                    onChange(config)
                    showSignIn = false
                }
                .hearthCloseButton("Cancel") { showSignIn = false }
            }
        }
        .sheet(isPresented: $showAddress) {
            AddressSheet(
                currentURL: config?.baseUrl ?? "",
                runtime: runtime,
                onSave: { url in
                    showAddress = false
                    // Trigger the same connect flow as SettingsView
                    showSignIn = true
                }
            )
        }
        .sheet(isPresented: $showSignInExplainer) {
            SignInExplainerSheet(
                homeName: homeName,
                usesLogin: config?.isSignedIn ?? true,
                pausesCount: haWidgetCount,
                onUseLogin: {
                    showSignInExplainer = false
                    showSignIn = true
                },
                onSignOut: {
                    showSignInExplainer = false
                    showSignOutConfirm = true
                }
            )
        }
        .alert("Sign out of Home Assistant?", isPresented: $showSignOutConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Sign out", role: .destructive) {
                signOutHa()
            }
        } message: {
            Text("Your widgets will stop updating until you sign in again.")
        }
        .alert("Couldn't save settings", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    // MARK: - Hero

    private var status: HaConnectionStatus { config.map { haConnectionStatus($0) } ?? .notSetUp }

    /// Placed widgets that read Home Assistant: the hero's count and what signing out pauses.
    private var haWidgetCount: Int {
        guard let config else { return 0 }
        return haWidgetKinds(configuredWidgets(config: config, chargePointSignedIn: false)).count
    }

    @ViewBuilder
    private var hero: some View {
        if let override = heroOverride {
            overrideHero(override)
        } else {
            switch status {
            case .connected:
                SplitStatusHero(tone: .mint, icon: "house.fill", word: status.label,
                             detail: lastContact.map { homeAgoText(since: $0, now: Date()) },
                             title: homeName ?? HaPageText.product,
                             counts: heroCounts) {
                    HeroPillKey(title: checking ? "Checking…" : "Check connection", icon: "arrow.clockwise",
                              busy: checking) { Task { await checkConnection() } }
                }
            case .needsSignIn:
                SplitStatusHero(tone: .yellow, icon: "lock.fill", word: status.label,
                             detail: pausedSince.map { "since \(HearthTimeFormatter.shortTime($0))" },
                             title: pausedWidgetCount(haWidgetCount), note: HaPageText.lastReading) {
                    HeroPillKey(title: "Sign in again", icon: "arrow.right.to.line", prominent: true) { showSignIn = true }
                }
            case .notSetUp:
                SplitStatusHero(tone: .offline, icon: "house.fill", word: status.label, detail: nil,
                             title: HaPageText.product, note: HaPageText.setUpNote) {
                    HeroPillKey(title: "Connect", icon: "arrow.right.to.line", prominent: true) { showSignIn = true }
                }
            }
        }
    }

    /// A check's answer, for a moment: OK, or that the server cannot be reached.
    @ViewBuilder
    private func overrideHero(_ presentation: HeroPresentation) -> some View {
        if presentation.tone == .ok {
            SplitStatusHero(tone: .mint, icon: "checkmark.circle.fill", word: presentation.word,
                         detail: HomeRowText.justNow, title: homeName ?? HaPageText.product, counts: heroCounts) {
                HeroPillKey(title: "Check connection", icon: "arrow.clockwise") { Task { await checkConnection() } }
            }
        } else {
            SplitStatusHero(tone: .offline, icon: "cloud.slash.fill", word: presentation.word,
                         detail: lastContact.map { "last updated \(HearthTimeFormatter.shortTime($0))" },
                         title: "Can't reach \(prettyHost(config?.baseUrl ?? ""))", note: HaPageText.offlineNote) {
                HeroPillKey(title: checking ? "Checking…" : "Try again", icon: "arrow.clockwise", busy: checking) {
                    Task { await checkConnection() }
                }
            }
        }
    }

    private var heroCounts: [HeroCount] {
        var counts: [HeroCount] = []
        if let entityCount { counts.append(.init(value: "\(entityCount)", label: "entities")) }
        counts.append(.init(value: "\(haWidgetCount)", label: haWidgetCount == 1 ? "widget" : "widgets"))
        return counts
    }

    /// The home's name, when Home Assistant was last heard from, and since when sign-in is needed.
    private func loadHomeDetails() async {
        pausedSince = HaContactStore.syncPaused(status, now: Date())
        if let config, status == .connected, let json = try? await HaClient(config).configJson() {
            // A failed read keeps the name already known; the hero says the home's state anyway.
            HaContactStore.saveHomeName(haLocationName(configJson: json) ?? homeName)
        }
        homeName = HaContactStore.homeName()
        lastContact = HaContactStore.lastContact()
    }

    // MARK: - Check Connection

    private func checkConnection() async {
        guard let config, let editScope else { return }
        checking = true
        heroOverride = nil

        // Cancel any pending reset
        resetTask?.cancel()
        resetTask = nil

        do {
            let discovery = try await runtime.discoverHa(config: config, scope: editScope, purpose: .names)
            selectOnlyGarage(discovery, for: config)
            heroOverride = haHeroCheckOK()
            lastContact = HaContactStore.lastContact()
            // Reset to normal after 2 seconds (cancellation-safe)
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                heroOverride = nil
                resetTask = nil
            }
        } catch {
            heroOverride = haHeroOffline()
        }
        checking = false
    }

    // MARK: - Helper Functions

    /// The hero's "N entities", and the names the widget pages' pickers show. Devices are chosen
    /// on each widget's own page (Android's way), so this page has no Devices list.
    private func loadNames() async {
        guard let config, config.hasAuth, entityCount == nil,
              let discovery = try? await runtime.discoverHa(
                config: config,
                scope: editScope,
                purpose: .names
              ) else { return }
        entityCount = discovery.entities.count
        PickerNameCache.remember(discovery.entities)
        lastContact = HaContactStore.lastContact()
        selectOnlyGarage(discovery, for: config)
    }

    /// Never chosen, and Home Assistant offers one garage: it becomes the Garage door row's choice.
    private func selectOnlyGarage(_ discovery: SettingsDiscovery, for config: HaConfig) {
        guard let next = GarageAutoSelect.run(discovery: discovery, config: config, scope: editScope,
                                              runtime: runtime) else { return }
        self.config = next
        onChange(next)
    }

    private func synchronizeConfig() {
        guard let current = runtime.loadHa(),
              current.scope == editScope,
              let latest = current.config,
              haSameConnection(config, latest) else { return }
        config = latest
        onChange(latest)
    }

    private func signOutHa() {
        do {
            config = try runtime.saveHaEdit(expectedScope: runtime.loadHa()?.scope, edit: .signOut)
            HaContactStore.clear()
            runtime.refreshWidgets(kinds: [])
            onChange(config)
        } catch {
            saveError = friendlyError(error)
        }
    }

    private func prettyHost(_ url: String) -> String {
        URL(string: url)?.host ?? url
    }
}

// MARK: - Address Sheet

@MainActor
private struct AddressSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var urlText: String
    @StateObject private var search = HaLanSearch()

    private let currentURL: String
    let runtime: any SettingsRuntime
    let onSave: (String) -> Void

    init(currentURL: String, runtime: any SettingsRuntime, onSave: @escaping (String) -> Void) {
        _urlText = State(initialValue: currentURL)
        self.currentURL = currentURL
        self.runtime = runtime
        self.onSave = onSave
    }

    /// Save does something only once the address is new: until then it is dimmed, as on Android.
    private var unchanged: Bool {
        let typed = urlText.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty || typed == currentURL.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        NavigationStack {
            HearthPage("Web address", subtitle: HaPageText.addressHelper) {
                HearthGroup {
                    TextField("", text: $urlText,
                              prompt: Text("https://home.example.com").foregroundStyle(HearthColor.mute(scheme)))
                        .font(HearthFont.rowTitle.font)
                        .foregroundStyle(HearthColor.ink(scheme))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityLabel("Web address")
                        .padding(.horizontal, HearthMetrics.rowSidePadding)
                        .frame(minHeight: HearthMetrics.rowMinHeight)
                }
                searchSection
            }
            .hearthCloseButton("Cancel") { dismiss() }
            .hearthSaveButton(disabled: unchanged) {
                onSave(urlText)
            }
            .onDisappear { search.stop() }
        }
    }

    @ViewBuilder
    private var searchSection: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.smallPadding) {
            Button {
                search.start()
            } label: {
                HStack(spacing: 6) {
                    if search.phase == .searching {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "wifi").font(HearthFont.footnote.font.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    Text(search.phase == .searching ? "Searching…" : "Search my Wi-Fi")
                }
            }
            .hearthInkSmall()
            .disabled(search.phase == .searching)
            .padding(.horizontal, HearthMetrics.groupInset)
            HearthFootnote(HaPageText.searchCaption)
        }
        if !search.results.isEmpty {
            HearthGroup("On this Wi-Fi", dividerInset: HearthMetrics.rowSidePadding) {
                ForEach(search.results) { result in
                    Button { urlText = result.address } label: {
                        HearthChoiceRow(result.name, subtitle: result.address, selected: urlText == result.address)
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if search.phase == .done {
            HearthFootnote(HaPageText.nothingFound)
        } else if case .failed(let message) = search.phase {
            HearthFootnote(message)
        }
    }
}

// MARK: - Sign-in Sheet

/// How Hearth signs in to this home: the current method, the other one, and Sign out with what it
/// pauses.
@MainActor
private struct SignInExplainerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    let homeName: String?
    let usesLogin: Bool
    let pausesCount: Int
    let onUseLogin: () -> Void
    let onSignOut: () -> Void

    var body: some View {
        NavigationStack {
            HearthPage("Sign-in", subtitle: haSignInSheetSubtitle(homeName: homeName)) {
                HearthGroup {
                    if usesLogin {
                        HearthRow(icon: "checkmark.circle", hue: .green,
                                  title: "You sign in with Home Assistant login",
                                  subtitle: "Renews by itself")
                    } else {
                        HearthRow(icon: "checkmark.circle", hue: .green,
                                  title: "You sign in with an access token",
                                  subtitle: "From your Home Assistant profile")
                    }
                }

                HearthGroup {
                    if usesLogin {
                        HearthRow(icon: "key", hue: .purple,
                                  title: "Use an access token instead",
                                  subtitle: "Advanced · paste a token from your profile")
                    } else {
                        Button(action: onUseLogin) {
                            HearthRow(icon: "arrow.right.to.line", hue: .blue,
                                      title: "Use Home Assistant login instead",
                                      subtitle: "Recommended · renews by itself") { HearthChevron() }
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(spacing: 4) {
                    Button("Sign out") {
                        onSignOut()
                    }
                    .hearthDestructive()
                    if let consequence = haSignOutConsequence(pausesCount: pausesCount) {
                        Text(consequence)
                            .font(HearthFont.subtitle.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                    }
                }
            }
            .hearthCloseButton { dismiss() }
        }
    }
}

// MARK: - Previews

#Preview("Connected - Light") {
    NavigationStack {
        HomeAssistantPage(
            config: HaConfig(
                baseUrl: "https://home.example.net",
                token: "",
                entityId: "alarm_control_panel.ha",
                refreshToken: "mock_token"
            ),
            runtime: LiveSettingsRuntime.shared
        ) { _ in }
    }
    .preferredColorScheme(.light)
}

#Preview("Connected - Dark") {
    NavigationStack {
        HomeAssistantPage(
            config: HaConfig(
                baseUrl: "https://home.example.net",
                token: "",
                entityId: "alarm_control_panel.ha",
                refreshToken: "mock_token"
            ),
            runtime: LiveSettingsRuntime.shared
        ) { _ in }
    }
    .preferredColorScheme(.dark)
}

#Preview("Needs Sign-in - Light") {
    NavigationStack {
        HomeAssistantPage(
            config: HaConfig(
                baseUrl: "https://home.example.net",
                token: "",
                entityId: ""
            ),
            runtime: LiveSettingsRuntime.shared
        ) { _ in }
    }
    .preferredColorScheme(.light)
}

#Preview("Not Set Up - Light") {
    NavigationStack {
        HomeAssistantPage(
            config: nil,
            runtime: LiveSettingsRuntime.shared
        ) { _ in }
    }
    .preferredColorScheme(.light)
}

#Preview("Not Set Up - Dark") {
    NavigationStack {
        HomeAssistantPage(
            config: nil,
            runtime: LiveSettingsRuntime.shared
        ) { _ in }
    }
    .preferredColorScheme(.dark)
}
