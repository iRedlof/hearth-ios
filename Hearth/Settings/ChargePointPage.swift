import SwiftUI
import UIKit
import HearthKit

/// ChargePoint settings page — status-first pushed page re-skinning existing CP logic.
/// Reuses SettingsRuntime.performCpEdit, CpSessionStore, CpSignInView, CpLocationSearchView.
@MainActor
struct ChargePointPage: View {
    @State private var cp: SettingsCpState
    @State private var editError: String?
    @State private var editID = UUID()
    @State private var showSignIn = false
    @State private var showLocation = false
    @State private var showSignInAgain = false
    @State private var showFasterOffers = false
    @State private var showShortcutGuide = false
    @State private var showAcceptOffers = false
    @State private var showSignOutConfirm = false
    @State private var showHelp = false
    @State private var showAccount = false
    /// The live read for the hero: free plugs, and when ChargePoint last answered.
    @State private var live: CpSnapshot?
    @State private var lastChecked: Date?
    @State private var nameDraft: String = ""
    @State private var nameOrigin: CpSettingsOrigin?
    /// "Car's plug holds snooze": the switch, and the car it reads (named from Home Assistant).
    @State private var plugOn = CpPlugStore.enabled(HaConfigStore.load())
    @State private var carName: String?
    /// Live Activities turned off for Hearth: the note under Waitlist. Read again on coming back
    /// from Settings.
    @State private var liveActivitiesOff = !CpLiveActivityController.activitiesEnabled
    /// Hearth Brain runs ChargePoint for this home: the page shows where it runs, never a sign-in.
    @State private var brain: CpBrainStatus?
    /// Which read path the brain probe chose; nil while it runs (`CpSettingsLoad.Phase.checking`).
    @State private var loadPath: CpSettingsLoad.Path?
    /// This iPhone's Hearth Brain account calls (`CpBrainAccountSection`); nil for a mock runtime.
    @State private var brainActions: CpBrainAccountActions?
    @FocusState private var nameFocused: Bool
    @Environment(\.openURL) private var openURL

    let runtime: any SettingsRuntime
    let initialRoute: CpSetupRoute?
    /// Where the Widget row goes (the ChargePoint widget's page); without it the row has no chevron.
    let onRoute: ((HomeRoute) -> Void)?

    @Environment(\.colorScheme) private var scheme

    init(initialRoute: CpSetupRoute? = nil, runtime: any SettingsRuntime = LiveSettingsRuntime.shared,
         onRoute: ((HomeRoute) -> Void)? = nil) {
        self.initialRoute = initialRoute
        self.runtime = runtime
        self.onRoute = onRoute
        let initial = runtime.loadCp()
        _cp = State(initialValue: initial)
        _brain = State(initialValue: runtime.brainStatus())
        _brainActions = State(initialValue: Self.accountActions(runtime))
    }

    /// The live runtime's account calls; a mock runtime (previews, render fixtures) has none, so
    /// it keeps today's rows and never reaches Home Assistant.
    private static func accountActions(_ runtime: any SettingsRuntime) -> CpBrainAccountActions? {
        #if DEBUG
        if let fixture = CpBrainAccountActions.launchFixture { return fixture }
        #endif
        return runtime is LiveSettingsRuntime ? CpBrainAccountActions.live() : nil
    }

    var body: some View {
        HearthPage("ChargePoint") {
            if let brain {
                // Hearth Brain runs ChargePoint: no sign-in, no on-device Auto on this phone.
                brainHero(brain)
                brainGroup(brain)
                // This iPhone's own account on the brain, then the Waitlist rows (spec §7).
                CpBrainAccountSection(enabled: brain.verdict.mode == .on && !brain.verdict.haSignInNeeded,
                                      actions: brainActions, opensExcluded: initialRoute == .excludedChargers) { indented in
                    commuteLink(indented: indented)
                }
                if liveActivitiesOff { liveActivitiesOffNote }
                widgetGroup
            } else if phase == .checking {
                // Until the probe says who owns ChargePoint, nothing here touches ChargePoint.
                checkingGroup
            } else {
                hero
                phoneContent
            }
        }
        #if DEBUG
        // Render harness: `-cpPageScrollBottom` opens the page scrolled to its end. Inert without it.
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-cpPageScrollBottom") ? .bottom : nil)
        #endif
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showHelp = true } label: {
                    Image(systemName: "questionmark.circle")
                }
                .accessibilityLabel("Help and diagnostics")
            }
        }
        // The brain probe first, then one read path (CpSettingsLoad): in brain mode the phone's own
        // ChargePoint read never starts. A setup route (sign-in, place) opens only on the phone path.
        .task {
            await CpSettingsLoad.run(
                probe: { await runtime.refreshBrainMode() }, limit: runtime.brainProbeLimit,
                runsOnBrain: { runtime.brainStatus() != nil },
                decided: { path in
                    brain = runtime.brainStatus()
                    loadPath = path
                    if path == .phone { openInitialRoute() }
                },
                phone: { await loadLive() },
                brain: { brain = await runtime.readBrainStatus() })
        }
        // Brain mode arrived (or came back) while a ChargePoint sign-in or account sheet was open:
        // close it, the brain owns ChargePoint now.
        .onChange(of: brain != nil) { _, runsOnBrain in
            guard runsOnBrain else { return }
            showSignIn = false
            showSignInAgain = false
            showAccount = false
            showLocation = false
            showAcceptOffers = false
            showSignOutConfirm = false
            showFasterOffers = false
        }
        .sheet(isPresented: $showHelp) {
            // The recent confirm runs from the phone's diagnostics ring (F-96), under the block.
            CpHelpSheet(diagnostics: cpDiagnosticsText(diagnosticsInput) + "\n\n" + CpPhoneLog.confirmRunsText())
        }
        .sheet(isPresented: $showAccount) {
            CpAccountSheet(email: cp.session.email, status: signInSubtitle,
                           onSignInAgain: {
                               showAccount = false
                               showSignInAgain = true
                           },
                           onSignOut: {
                               showAccount = false
                               showSignOutConfirm = true
                           })
        }
        // The widget and the "Check ChargePoint now" action change ChargePoint while this page sits
        // open behind the Home Screen. Coming back must show what is stored now, not what was
        // loaded when the page first appeared (seen on a phone: Diagnostics a day out of date).
        // (The scene-phase environment value does not change inside a sheet, so listen for the
        // app becoming active instead.)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            cp = runtime.loadCp()
            liveActivitiesOff = !CpLiveActivityController.activitiesEnabled
            Task { brain = await runtime.readBrainStatus() }
        }
        .onAppear {
            editID = UUID()
            cp = runtime.loadCp()
            nameDraft = cp.location?.label ?? ""

            #if DEBUG
            // Render harness: open the Faster Offers sheet at launch so the walker can capture it.
            // Inert without the launch argument.
            if ProcessInfo.processInfo.arguments.contains("-cpShowFasterOffers") { showFasterOffers = true }
            if ProcessInfo.processInfo.arguments.contains("-cpShowShortcutGuide") { showShortcutGuide = true }
            if ProcessInfo.processInfo.arguments.contains("-cpShowPlace") { showLocation = true }
            #endif
        }
        // Signed in with no place yet: Pick your place opens next by itself (step 2 of 2).
        .sheet(isPresented: $showSignIn, onDismiss: {
            if brain == nil && cp.session.isSignedIn && cp.location == nil { showLocation = true }
        }) {
            NavigationStack {
                CpSignInView(expected: cp.origin) {
                    cp = runtime.loadCp()
                    showSignIn = false
                }
                .hearthCloseButton("Cancel") { showSignIn = false }
            }
        }
        .sheet(isPresented: $showSignInAgain) {
            NavigationStack {
                CpSignInView(expected: cp.origin) {
                    cp = runtime.loadCp()
                    showSignInAgain = false
                }
                .hearthCloseButton("Cancel") { showSignInAgain = false }
            }
        }
        .sheet(isPresented: $showLocation) {
            NavigationStack {
                CpLocationSearchView(expected: cp.origin) {
                    cp = runtime.loadCp()
                    showLocation = false
                }
                .hearthCloseButton("Cancel") { showLocation = false }
            }
        }
        .sheet(isPresented: $showFasterOffers) {
            FasterOffersSheet()
        }
        .sheet(isPresented: $showShortcutGuide) {
            CpShortcutGuideSheet()
        }
        .sheet(isPresented: $showAcceptOffers) {
            AcceptOffersSheet(
                mode: cp.acceptMode,
                onSave: { mode, _, _ in
                    showAcceptOffers = false
                    perform(.acceptMode(mode))
                },
                onCancel: { showAcceptOffers = false }
            )
        }
        .alert("Sign out of ChargePoint?", isPresented: $showSignOutConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Sign out", role: .destructive) {
                perform(.signOut)
            }
        } message: {
            Text("Your ChargePoint widgets will stop updating until you sign in again.")
        }
        .alert("Couldn't update ChargePoint", isPresented: Binding(
            get: { editError != nil },
            set: { if !$0 { editError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(editError ?? "")
        }
    }

    /// The page without Hearth Brain: today's sign-in, waitlist and widget sections.
    @ViewBuilder
    private var phoneContent: some View {
        if !cp.session.isSignedIn {
            // Not set up / needs sign in
            setupCard
            HearthFootnote("Waitlist and alerts appear after setup.")
        } else {
            // Connected. Sign out is in the Sign-in row's sheet; diagnostics behind the ? key.
            accountGroup
            waitlistGroup
            if liveActivitiesOff { liveActivitiesOffNote }
            widgetGroup
        }
    }

    /// The setup sheet `initialRoute` asks for (sign-in or place). Only outside brain mode.
    private func openInitialRoute() {
        switch initialRoute {
        case .signin?: showSignIn = true
        case .location?: showLocation = true
        // Excluded chargers is the brain's (`CpBrainAccountSection.opensExcluded`); the phone has none.
        case .excludedChargers?, nil: break
        }
    }

    /// What the page draws now (`CpSettingsLoad.Phase`).
    private var phase: CpSettingsLoad.Phase {
        CpSettingsLoad.phase(probeNeeded: runtime.brainProbeNeeded, decided: loadPath)
    }

    /// The neutral state while the brain probe runs (at most `CpSettingsLoad.probeLimit`).
    private var checkingGroup: some View {
        HearthGroup("ChargePoint") {
            HearthRow(icon: "c.circle.fill", hue: .orange, title: CpBrainSettingsText.checkingTitle,
                      subtitle: CpBrainSettingsText.checkingSubtitle) {
                ProgressView()
            }
            .accessibilityIdentifier("cp.checking")
        }
    }

    // MARK: - Hearth Brain

    /// The orange split card in brain mode: the brain's state on the rail, what it does (or what
    /// is wrong) on the panel.
    private func brainHero(_ brain: CpBrainStatus) -> some View {
        SplitStatusHero(tone: .orange, icon: "c.circle.fill", word: brain.pill, detail: "Hearth Brain",
                        title: "ChargePoint",
                        note: brain.heroNote) { EmptyView() }
    }

    /// Replaces the Sign-in row: where ChargePoint runs and its health, the last sync, and the
    /// Hearth Brain page (where its sign-in and place are changed).
    private func brainGroup(_ brain: CpBrainStatus) -> some View {
        HearthGroup("Account") {
            HearthRow(icon: "server.rack", hue: .purple, title: brain.runsOnTitle, subtitle: brain.health,
                      subtitleWarn: brain.healthWarn) { EmptyView() }
                .accessibilityIdentifier("cp.brain.runsOn")
            if brain.verdict.mode == .on { CpPushStatusRow() }
            HearthRow(icon: "arrow.triangle.2.circlepath", hue: .neutral, title: CpBrainSettingsText.lastSyncTitle,
                      subtitle: brain.lastSyncText(now: Date())) { EmptyView() }
            if let page = brain.brainPage {
                Button { openURL(page) } label: {
                    HearthRow(icon: "safari", hue: .blue, title: brain.brainPageTitle,
                              subtitle: brain.brainPageSubtitle) { HearthChevron() }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens in Safari")
            }
            if brain.verdict.mode == .unreachable {
                // The way out while the brain is silent (spec §5.5): ChargePoint's own app.
                Button { openChargePointApp() } label: {
                    HearthRow(icon: "c.circle.fill", hue: .orange, title: CpBrainSettingsText.openChargePoint,
                              subtitle: CpBrainSettingsText.openChargePointSubtitle) { HearthChevron() }
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Morning commute stays in brain mode: Hearth sends its Auto on/off to the brain. Indented
    /// under the account's Auto-waitlist when that row shows.
    private func commuteLink(indented: Bool) -> some View {
        NavigationLink {
            MorningCommutePage()
        } label: {
            HearthRow(icon: "figure.walk", hue: .blue, title: "Morning commute",
                      subtitle: commuteRowSubtitle(enabled: CommuteStore.enabled, place: cp.location?.title)) {
                HearthChevron()
            }
            .padding(.leading, indented ? HearthMetrics.childRowIndent : 0)
        }
        .buttonStyle(.plain)
    }

    private func openChargePointApp() {
        guard let url = URL(string: "\(cpAppScheme)://"), let targets = cpExternalOpenTargets(for: url) else { return }
        openFirst(targets)
    }

    // MARK: - Connection Status

    private var connectionStatus: CpConnectionStatus {
        cpConnectionStatus(for: cp.session)
    }

    private var placeName: String? {
        guard let location = cp.location else { return nil }
        return location.label.isEmpty ? location.name : location.label
    }

    private var minutesLeft: Int? {
        cp.session.token.isEmpty ? nil : CpToken.minutesLeft(token: cp.session.token, now: Date())
    }

    /// ChargePoint's own orange split card: logo glyph, the bold status word and how fresh it is
    /// on the rail; the place and its live facts on the panel.
    @ViewBuilder
    private var hero: some View {
        switch connectionStatus {
        case .connected:
            SplitStatusHero(tone: .orange, icon: "c.circle.fill", word: connectionStatus.label,
                            detail: lastChecked.map { homeAgoText(since: $0, now: Date()) },
                            title: placeName ?? "ChargePoint", counts: heroCounts) { EmptyView() }
        case .needsSignIn:
            SplitStatusHero(tone: .orange, icon: "c.circle.fill", word: connectionStatus.label, detail: nil,
                            title: placeName ?? "ChargePoint", note: "Sign in again to join the waitlist.") {
                HeroPillKey(title: "Sign in again", icon: "arrow.right.to.line", prominent: true) { showSignInAgain = true }
            }
        case .notSetUp:
            SplitStatusHero(tone: .orange, icon: "c.circle.fill", word: connectionStatus.label, detail: "ChargePoint",
                            title: "Join the work charger line",
                            note: "Hearth watches the waitlist and tells you when a plug is yours.") { EmptyView() }
        }
    }

    private var heroCounts: [HeroCount] {
        var counts: [HeroCount] = []
        if let plugs = live?.plugsFree, plugs.hasSuffix(" free") {
            counts.append(.init(value: String(plugs.dropLast(" free".count)), label: "plugs free"))
        }
        if let minutesLeft {
            counts.append(.init(value: cpSignInLeftText(minutesLeft: minutesLeft), label: "sign-in good for"))
        }
        return counts
    }

    /// One read for the hero's facts. A failed read leaves them out; the page still works.
    private func loadLive() async {
        // Never the phone's ChargePoint read while Hearth Brain owns ChargePoint.
        guard brain == nil, cp.session.isSignedIn else { return }
        if CpPlugStore.carSetUp(HaConfigStore.load()) {
            carName = await fetchCarReadings(HaConfigStore.load()).currentCar?.name
        }
        let snapshot = await runtime.loadLiveCp()
        live = snapshot
        if !snapshot.stale { lastChecked = Date() }
    }

    // MARK: - Setup Card

    @ViewBuilder
    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Show unavailable message if applicable
            if cp.unavailable {
                Text("ChargePoint unavailable")
                    .font(HearthFont.cardHeading.font)
                    .foregroundStyle(HearthColor.red(scheme))
                Text("Shared storage unavailable. Open sign in to reset.")
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
            }

            // Show "Stop Auto" if signed out but auto still on
            if cp.auto {
                Text("Auto is on")
                    .font(HearthFont.cardHeading.font)
                    .foregroundStyle(HearthColor.ink(scheme))
                Text("Sign in to continue, or stop Auto.")
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                Button("Stop Auto") {
                    perform(.auto(.pause, cp.renderedOrigin))
                }
                .hearthInline()
                .padding(.top, 4)
            }

            Text("Set up in 2 steps")
                .font(HearthFont.cardHeading.font)
                .foregroundStyle(HearthColor.ink(scheme))
                .padding(.top, cp.unavailable || cp.auto ? 12 : 0)

            VStack(spacing: 0) {
                setupStep(1, title: "Sign in to ChargePoint", helper: "Opens ChargePoint's own sign-in",
                          current: true) {
                    Button("Sign in") { showSignIn = true }
                        .hearthInkSmall()
                }
                Rectangle()
                    .fill(HearthColor.line(scheme))
                    .frame(height: 1)
                    .padding(.leading, 44)
                setupStep(2, title: "Pick your place", helper: "Near you or a Home Assistant place", current: false) { EmptyView() }
            }
        }
        .padding(HearthMetrics.rowSidePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HearthColor.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    /// One setup step: the step still to do has a filled badge, its title in medium weight, a helper under it.
    private func setupStep<Key: View>(_ number: Int, title: String, helper: String, current: Bool,
                                      @ViewBuilder key: () -> Key) -> some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(HearthFont.iconMedium.font.weight(.semibold))
                .foregroundStyle(current ? HearthColor.onAccent(scheme) : HearthColor.sub(scheme))
                .frame(width: 32, height: 32)
                .background(current ? HearthColor.ink(scheme) : HearthColor.tint(scheme))
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(HearthFont.rowTitle.font.weight(.medium))
                    .foregroundStyle(HearthColor.ink(scheme))
                Text(helper)
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
            }
            Spacer()
            key()
        }
        .padding(.vertical, 10)
    }

    // MARK: - Account Group

    @ViewBuilder
    private var accountGroup: some View {
        HearthGroup("Account") {
            Button {
                showLocation = true
            } label: {
                HearthRow(
                    icon: "mappin",
                    hue: .orange,
                    title: "Place",
                    subtitle: locationSubtitle
                ) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)

            if cp.location != nil {
                HStack(spacing: 14) {
                    IconTile(systemName: "pencil", hue: .neutral)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Name (optional)")
                            .font(HearthFont.subtitle.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                        TextField("", text: $nameDraft,
                                  prompt: Text("Office charger").foregroundStyle(HearthColor.mute(scheme)))
                            .font(HearthFont.rowTitle.font)
                            .foregroundStyle(HearthColor.ink(scheme))
                            .focused($nameFocused)
                            .onSubmit { nameFocused = false }
                            .onChange(of: nameFocused) { _, editing in
                                if editing { nameOrigin = cp.origin } else { saveName() }
                            }
                            .accessibilityLabel("Name (optional)")
                    }
                }
                .padding(.horizontal, HearthMetrics.rowSidePadding)
                .padding(.vertical, HearthMetrics.mediumPadding)
                .frame(minHeight: HearthMetrics.rowMinHeight)
            }

            // Opens the account sheet, where Sign out lives (as on Android).
            Button { showAccount = true } label: {
                HearthRow(icon: "person.fill", hue: .neutral, title: "Sign-in", subtitle: signInSubtitle) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var locationSubtitle: String {
        guard let location = cp.location else {
            return "Not set"
        }
        let displayName = location.label.isEmpty ? location.name : location.label
        return cpPlaceRowSubtitle(name: displayName, address: location.address)
    }

    private var signInSubtitle: String {
        cpSignInRowSubtitle(session: cp.session,
                            minutesLeft: CpToken.minutesLeft(token: cp.session.token, now: Date()))
    }

    // MARK: - Waitlist Group

    /// Auto-waitlist: a switch only while there is a place in line to arm (or Auto to turn off).
    /// Never a join from here: not in line, the row says Auto turns on with the card's "Join &
    /// auto-run", which asks first (`CpSettingsAutoRow`).
    @ViewBuilder
    private var autoWaitlistRow: some View {
        let inLine = cp.autoControl != .join
        switch CpSettingsAutoRow(autoOn: cp.auto, inLine: inLine) {
        case .toggle(let on):
            HearthRow(
                icon: "arrow.clockwise",
                hue: .orange,
                title: "Auto-waitlist",
                subtitle: CpSettingsAutoText.toggleSubtitle
            ) {
                HearthSwitch(isOn: Binding(
                    get: { on },
                    set: { next in
                        guard let desired = CpSettingsAutoRow.desired(on: next, inLine: inLine) else { return }
                        perform(.auto(desired, cp.renderedOrigin))
                    }
                ))
            }
            .disabled(!cp.auto && (cp.autoControl == .disabled || cp.renderedOrigin == nil))
        case .joinFirst:
            HearthRow(icon: "arrow.clockwise", hue: .orange, title: "Auto-waitlist",
                      subtitle: CpSettingsAutoText.joinFirst) { EmptyView() }
        }
    }

    @ViewBuilder
    private var waitlistGroup: some View {
        HearthGroup("Waitlist") {
            autoWaitlistRow
            // Home Assistant signed in, no brain-mode answer kept yet: the phone's Auto is held.
            if let line = CpBrainModeCache.autoWaitsLine { HearthFootnote(line, icon: "pause.circle") }

            // Part of Auto-waitlist: indented under it.
            NavigationLink {
                MorningCommutePage()
            } label: {
                HearthRow(icon: "figure.walk", hue: .blue, title: "Morning commute",
                          subtitle: commuteRowSubtitle(enabled: CommuteStore.enabled, place: cp.location?.title)) {
                    HearthChevron()
                }
                .padding(.leading, HearthMetrics.childRowIndent)
            }
            .buttonStyle(.plain)

            Button {
                showAcceptOffers = true
            } label: {
                HearthRow(
                    icon: "checkmark.circle",
                    hue: .green,
                    title: "Accept offers",
                    subtitle: cp.auto ? cp.acceptMode.title : "Turn on Auto-waitlist first",
                    subtitleWarn: !cp.auto
                ) {
                    if cp.auto {
                        HearthChevron()
                    }
                }
                .padding(.leading, HearthMetrics.childRowIndent)
            }
            .buttonStyle(.plain)
            .disabled(!cp.auto)

            plugRows

            Button {
                showFasterOffers = true
            } label: {
                HearthRow(
                    icon: "bolt.fill",
                    hue: .orange,
                    title: "Faster offers",
                    subtitle: "How Auto-waitlist answers offers for you"
                ) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)

            Button {
                showShortcutGuide = true
            } label: {
                HearthRow(
                    icon: "message.fill",
                    hue: .green,
                    title: "Catch offers in seconds",
                    subtitle: "Run Hearth’s check when ChargePoint texts you"
                ) {
                    HearthChevron()
                }
                .padding(.leading, HearthMetrics.childRowIndent)
            }
            .buttonStyle(.plain)

            NavigationLink {
                ChargePointAlertsPage(runtime: runtime)
            } label: {
                HearthRow(icon: "bell.fill", hue: .red, title: "Alerts", subtitle: cpAlertsRowSubtitle(cp.alerts)) {
                    HearthChevron()
                }
            }
            .buttonStyle(.plain)
        }
    }

    /// "Car's plug holds snooze" and its "Plug automation", indented under Auto-waitlist (Android's
    /// rows). The car's charge cable and zone come from Home Assistant's Car reading.
    @ViewBuilder
    private var plugRows: some View {
        let carSetUp = CpPlugStore.carSetUp(HaConfigStore.load())
        let enabled = cp.auto && cp.session.isSignedIn && carSetUp
        HearthRow(
            icon: "powerplug.fill",
            hue: .green,
            title: "Car’s plug holds snooze",
            subtitle: cpPlugRowSubtitle(auto: cp.auto, carSetUp: carSetUp, on: plugOn, carName: carName),
            subtitleWarn: cp.auto && !carSetUp
        ) {
            HearthSwitch(isOn: Binding(
                get: { plugOn && enabled },
                set: { on in
                    CpPlugStore.stored = on
                    plugOn = CpPlugStore.enabled(HaConfigStore.load())
                }
            ))
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .padding(.leading, HearthMetrics.childRowIndent)

        if enabled && plugOn {
            // Android copies an automation that pings the phone when the car is plugged in at
            // Work. iOS has no such wake-up, so the plug is read at each refresh instead.
            HearthRow(icon: "homekit", hue: .neutral, title: "Plug automation",
                      subtitle: CP_PLUG_AUTOMATION_IOS)
                .padding(.leading, HearthMetrics.childRowIndent)
        }
    }

    // MARK: - Widget Group

    @ViewBuilder
    private var widgetGroup: some View {
        HearthGroup("Widget") {
            Button { onRoute?(.widget(.chargePoint)) } label: {
                HearthRow(icon: "paintpalette.fill", hue: .neutral, title: "ChargePoint",
                          subtitle: "On your home screen") {
                    if onRoute != nil { HearthChevron() }
                }
            }
            .buttonStyle(.plain)
            .disabled(onRoute == nil)
        }
    }

    /// Live Activities are off for Hearth: say where to turn them on, with a way there.
    @ViewBuilder
    private var liveActivitiesOffNote: some View {
        HearthFootnote(cpLiveActivitiesOffNote, icon: "rectangle.badge.xmark")
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }
        .hearthInkSmall()
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    // MARK: - Diagnostics

    private var diagnosticsInput: CpDiagnosticsInput {
        let session = cp.session
        let minutesLeft = session.token.isEmpty ? nil : CpToken.minutesLeft(token: session.token, now: Date())
        let attempt = cp.lastFailure.map { failure in
            CpDiagnosticsAttempt(at: HearthTimeFormatter.shortTime(failure.attemptedAt),
                                 host: failure.host, status: failure.status,
                                 reason: failure.presentation.reason,
                                 request: failure.request, detail: failure.detail)
        }
        let info = Bundle.main.infoDictionary
        return CpDiagnosticsInput(
            tokenPresent: !session.token.isEmpty,
            userIDPresent: session.userId != 0,
            expired: session.expired,
            minutesLeft: minutesLeft,
            lastAttempt: attempt,
            lastAction: cp.lastAction,
            lastAutoAction: cp.lastAutoAction,
            lastUnauthorized: cp.lastUnauthorized,
            hoursSinceRenewal: cpHoursSinceRenewal(renewedAtMs: session.renewedAt, now: Date()),
            liveActivityFromWidget: CpLiveDiagnostics.load(),
            liveActivityStart: CpLiveDiagnostics.loadStart(),
            checkNowRuns: CpLiveDiagnostics.loadCheckNowRuns(),
            appVersion: info?["CFBundleShortVersionString"] as? String ?? "—",
            build: info?["CFBundleVersion"] as? String ?? "—"
        )
    }

    // MARK: - Edit Helpers

    private func perform(_ edit: SettingsCpEdit, expected supplied: CpSettingsOrigin? = nil) {
        performer.perform(edit, expected: supplied)
    }

    private var performer: CpEditPerformer {
        CpEditPerformer(runtime: runtime, cp: $cp, editError: $editError, editID: $editID)
    }

    private func saveName() {
        guard nameDraft != cp.location?.label else { return }
        guard let origin = nameOrigin else { return }
        nameOrigin = nil
        perform(.locationName(nameDraft), expected: origin)
    }
}

// MARK: - Accept Offers Sheet

/// "Accept offers": when Auto-waitlist takes an offer. Nothing is saved until Save. Shared with
/// the Hearth Brain account rows (`CpBrainAccountSection`), which word the footnote for the brain.
@MainActor
struct AcceptOffersSheet: View {
    static let phoneFootnote = "Hearth acts when your ChargePoint widget refreshes, and iPhone decides when that is. Waiting for the last 2 minutes can miss an offer. Right away starts your time to plug in sooner."

    @State private var mode: CpAcceptMode
    /// The mode as the sheet opened with it: a change asks before a swipe drops it (A10).
    private let openedMode: CpAcceptMode
    /// "Full speed only" (Hearth Brain 0.3.9); nil: no switch (the phone's own Auto, or an older brain).
    @State private var fullSpeedOnly: Bool?
    /// "Full speed only" as the sheet opened with it: Save sends it only when the owner changed it.
    @State private var openedFullSpeedOnly: Bool?
    let footnote: String
    let onSave: (CpAcceptMode, _ fullSpeedOnly: Bool?, _ opened: Bool?) -> Void
    let onCancel: () -> Void

    init(mode: CpAcceptMode, footnote: String = phoneFootnote, fullSpeedOnly: Bool? = nil,
         onSave: @escaping (CpAcceptMode, _ fullSpeedOnly: Bool?, _ opened: Bool?) -> Void,
         onCancel: @escaping () -> Void) {
        _mode = State(initialValue: mode)
        openedMode = mode
        _fullSpeedOnly = State(initialValue: fullSpeedOnly)
        _openedFullSpeedOnly = State(initialValue: fullSpeedOnly)
        self.footnote = footnote
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            HearthPage("Accept offers") {
                VStack(spacing: HearthMetrics.labelSpacing) {
                    HearthGroup(dividerInset: HearthMetrics.rowSidePadding) {
                        ForEach(CpAcceptMode.allCases, id: \.self) { choice($0) }
                    }
                    HearthFootnote(footnote)
                }
                if let on = fullSpeedOnly {
                    // Under the choice: Auto snoozes an offer that would charge at about half.
                    HearthGroup {
                        HearthRow(icon: "bolt.fill", hue: .green, title: CpAvoidSharedText.fullSpeedTitle,
                                  subtitle: CpAvoidSharedText.fullSpeedSubtitle) {
                            HearthSwitch(isOn: Binding(get: { on }, set: { fullSpeedOnly = $0 }))
                                .accessibilityLabel(CpAvoidSharedText.fullSpeedTitle)
                        }
                    }
                    .accessibilityIdentifier("cp.accept.fullSpeedOnly")
                }
            }
            .hearthCloseButton("Cancel", action: onCancel)
            .hearthSaveButton { onSave(mode, fullSpeedOnly, openedFullSpeedOnly) }
        }
        .hearthDiscardGuard(hasChanges: hasChanges, onDiscard: onCancel)
    }

    /// A choice or the switch differs from how the sheet opened (A10).
    var hasChanges: Bool { mode != openedMode || fullSpeedOnly != openedFullSpeedOnly }

    private func choice(_ option: CpAcceptMode) -> some View {
        Button {
            mode = option
        } label: {
            HearthChoiceRow(option.title, subtitle: option.detail, selected: mode == option)
        }
        .buttonStyle(.plain)
        .accessibilityValue(mode == option ? "Selected" : "Not selected")
    }
}

// MARK: - Faster Offers Sheet

/// What Faster offers does, short: a sheet over the page, plain lines (nothing in it is tappable).
@MainActor
private struct FasterOffersSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HearthPage("Faster offers", subtitle: "Offers answered for you, without waiting on you") {
                VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
                    HearthFootnote("Auto-waitlist accepts or snoozes offers within seconds.", icon: "clock.fill")
                    HearthFootnote("Faster than tapping yourself, so your odds are better.", icon: "sparkle")
                    HearthFootnote("Runs in the background; no need to keep the app open.", icon: "battery.100")
                    HearthFootnote("Auto-waitlist runs when your ChargePoint widget refreshes, which happens by itself through the day.",
                                   icon: "arrow.clockwise")
                }
            }
            .hearthCloseButton { dismiss() }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Account Sheet

/// The Sign-in row's sheet: who is signed in, how long for, sign in again, and Sign out.
@MainActor
private struct CpAccountSheet: View {
    let email: String
    let status: String
    let onSignInAgain: () -> Void
    let onSignOut: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            HearthPage("Sign-in", subtitle: "How Hearth talks to ChargePoint") {
                HearthGroup {
                    HearthRow(icon: "person.fill", hue: .neutral,
                              title: email.isEmpty ? "Signed in" : email, subtitle: status)
                    Button(action: onSignInAgain) {
                        HearthRow(icon: "arrow.right.to.line", hue: .blue, title: "Sign in again",
                                  subtitle: "Opens ChargePoint's own sign-in") { HearthChevron() }
                    }
                    .buttonStyle(.plain)
                }
                Button("Sign out", action: onSignOut)
                    .hearthDestructive()
            }
            .hearthCloseButton { dismiss() }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Help Sheet

/// Behind the ? key: what ChargePoint's state looks like to this phone, to copy into a report.
@MainActor
private struct CpHelpSheet: View {
    let diagnostics: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            HearthPage("Help", subtitle: "If ChargePoint isn't working, copy this into your report") {
                HearthGroup("Diagnostics") {
                    VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
                        Text(diagnostics)
                            .font(HearthFont.subtitle.font)
                            .foregroundStyle(HearthColor.sub(scheme))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        // Share sends the same text Copy copies: no token, account, site or charger
                        // (public hosts and HTTP statuses only), F-96.
                        HStack(spacing: HearthMetrics.mediumPadding) {
                            Button("Copy diagnostics") { UIPasteboard.general.string = diagnostics }
                                .hearthInline()
                            ShareLink("Share", item: diagnostics)
                                .hearthInline()
                        }
                    }
                    .padding(.horizontal, HearthMetrics.rowSidePadding)
                    .padding(.vertical, HearthMetrics.mediumPadding)
                }
            }
            .hearthCloseButton { dismiss() }
        }
    }
}

// MARK: - Previews

#Preview("Connected - Light") {
    NavigationStack {
        ChargePointPage(runtime: MockCpRuntime(
            session: CpSession(token: "mock", userId: 1, email: "user@example.com"),
            location: CpLocation(name: "Office Building", address: "123 Main St", deviceIds: [1, 2, 3, 4], bounds: cpBounds(lat: 0, lon: 0), label: "Office"),
            auto: true,
            alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: false, second: true),
            autoControl: .stop
        ))
    }
    .preferredColorScheme(.light)
}

#Preview("Connected - Dark") {
    NavigationStack {
        ChargePointPage(runtime: MockCpRuntime(
            session: CpSession(token: "mock", userId: 1, email: "user@example.com"),
            location: CpLocation(name: "Office Building", address: "123 Main St", deviceIds: [1, 2, 3, 4], bounds: cpBounds(lat: 0, lon: 0), label: "Office"),
            auto: true,
            alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: false, second: true),
            autoControl: .stop
        ))
    }
    .preferredColorScheme(.dark)
}

#Preview("Needs Sign-in - Light") {
    NavigationStack {
        ChargePointPage(runtime: MockCpRuntime(
            session: CpSession(token: "", userId: 1, email: "user@example.com", expired: true),
            location: CpLocation(name: "Office Building", address: "123 Main St", deviceIds: [1, 2], bounds: cpBounds(lat: 0, lon: 0), label: "Office"),
            auto: false,
            alerts: CpAlertPrefs(offer: false, accepted: false, snoozed: false, second: false),
            autoControl: .signin
        ))
    }
    .preferredColorScheme(.light)
}

#Preview("Not Set Up - Light") {
    NavigationStack {
        ChargePointPage(runtime: MockCpRuntime(
            session: CpSession(),
            location: nil,
            auto: false,
            alerts: CpAlertPrefs(offer: false, accepted: false, snoozed: false, second: false),
            autoControl: .disabled
        ))
    }
    .preferredColorScheme(.light)
}

#Preview("Auto OFF - Light") {
    NavigationStack {
        ChargePointPage(runtime: MockCpRuntime(
            session: CpSession(token: "mock", userId: 1, email: "user@example.com"),
            location: CpLocation(name: "Office Building", address: "123 Main St", deviceIds: [1, 2], bounds: cpBounds(lat: 0, lon: 0), label: "Office"),
            auto: false,
            alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: false, second: true),
            autoControl: .resume
        ))
    }
    .preferredColorScheme(.light)
}

// MARK: - Mock Runtime

@MainActor
private final class MockCpRuntime: SettingsRuntime {
    var cp: SettingsCpState

    init(session: CpSession, location: CpLocation?, auto: Bool, alerts: CpAlertPrefs, autoControl: CpAutoControl) {
        self.cp = SettingsCpState(
            session: session,
            location: location,
            auto: auto,
            alerts: alerts,
            origin: nil,  // Not needed for preview
            renderedOrigin: nil,  // Not needed for preview
            autoControl: autoControl
        )
    }

    func loadHa() -> HaStoreSnapshot? { nil }
    func saveHaEdit(expectedScope: String?, edit: SettingsHaEdit) throws -> HaConfig? { nil }
    func discoverHa(config: HaConfig, scope: String?, purpose: SettingsDiscoveryPurpose) async throws -> SettingsDiscovery {
        throw HaError("Mock")
    }
    func loadCp() -> SettingsCpState { cp }
    func performCpEdit(_ edit: SettingsCpEdit, expected: CpSettingsOrigin?) async throws -> SettingsCpState {
        switch edit {
        case .auto(let desired, _):
            cp.auto = desired != .pause
            return cp
        case .signOut:
            cp.session = CpSession()
            return cp
        default:
            return cp
        }
    }
    func openSetupRoute(_ route: SettingsSetupRoute) -> SettingsSetupDestination { .live }
    func refreshWidgets(kinds: Set<String>) {}
}
