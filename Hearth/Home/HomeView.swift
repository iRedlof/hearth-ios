import SwiftUI
import WidgetKit
import os
import UserNotifications
import HearthKit

/// Auth state tracking for sign-in toast detection
private enum AuthState: Equatable {
    case signedOut
    case signedIn
    case expired
}

/// The iOS Home dashboard: assembles all Phase-2 components (header, widgets strip, connections, every day, look, footer).
/// Fetches live snapshots (car, alarm, CP, thermostat) and maps them to WidgetHealth + stateLine for the widgets strip.
struct HomeView: View {
    let config: HaConfig
    var onRoute: (HomeRoute) -> Void
    var onRefresh: (() -> Void)?

    @State private var car: CarSnapshot?
    @State private var alarm: AlarmSnapshot?
    /// The tile's picture while the alarm is read again: the last state in its old-reading look.
    @State private var alarmAwaiting: AlarmSnapshot?
    @State private var alarmReads = HomeAlarmReads()
    /// The one read that follows a card's running step.
    @State private var alarmFollowUp: Task<Void, Never>?
    @State private var homeReturn = HomeReturn()
    @StateObject private var thermostat = ThermostatLiveModel()
    @State private var cp: CpSnapshot?
    @State private var cpSignedIn = (try? CpSessionStore.context().session.isSignedIn) == true
    @State private var loading = true
    @State private var loadID = UUID()
    @State private var toastMessage: String?
    @State private var previousAuthState: AuthState?
    @State private var previousWidgetHealth: [HomeWidgetKind: WidgetHealth] = [:]
    @StateObject private var preview = CardStylePreviewModel()
    @State private var homeName = HaContactStore.homeName()
    @State private var lastContact = HaContactStore.lastContact()
    @State private var pausedSince = HaContactStore.pausedSince()
    @State private var notificationsAllowed = true
    @State private var haOffline = false
    /// Whether a Hearth widget is on the Home Screen; nil until iOS says (or when it can't).
    @State private var widgetPlaced: Bool?
    /// The dashboard kinds iOS says are on the Home Screen (`WidgetCenter`); "Your widgets" lists
    /// them first, configured or not.
    /// Starts from the last answer (`PlacedWidgetKindsCache`), so the strip does not reorder
    /// while iOS is asked again on launch.
    @State private var placedKinds: [HomeWidgetKind] = PlacedWidgetKindsCache.load()
    /// Non-nil while Hearth Brain runs ChargePoint (the cached verdict); the Connections row says so.
    @State private var cpBrain = CpBrainModeCache.status()
    /// Home Assistant set up and no brain-mode verdict yet (first launch): the ChargePoint card says
    /// "Checking" until Home's first read after the probe, never the phone path (`CpHomeCheck`).
    @State private var cpChecking = Self.cpCheckNeeded()
    @ObservedObject private var refreshSignal = RefreshSignal.shared

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HomeHeader()

                // First-run Get-started OR Sign-in banner
                let ha = haConnectionStatus(config)
                let kinds = stripKinds
                // Single source of truth: the stored session drives the Connections row and the tile.
                let cpStatus = currentCpStatus()

                if ha == .needsSignIn {
                    signInBanner()
                } else if !startSteps(haConnected: ha == .connected).isEmpty {
                    GetStartedCard(steps: startSteps(haConnected: ha == .connected)) { step in
                        switch step {
                        case .connectHomeAssistant: onRoute(.homeAssistant)
                        case .chooseDevices: onRoute(.chooseDevices)
                        case .addWidget: onRoute(.addWidget)
                        }
                    }
                }

                GoodnightNotificationsLine(enabled: GoodnightStore.load().enabled, hasAlarm: config.isComplete,
                                           notificationsAllowed: $notificationsAllowed)

                // Your widgets header + strip
                YourWidgetsHeader(onAdd: { onRoute(.addWidget) })
                YourWidgetsStrip(items: builtItems(), previews: previewData(kinds),
                                 thermostat: thermostat.entry, onTap: onRoute)

                // Connections section
                ConnectionsSection(
                    ha: ha,
                    cp: cpStatus,
                    haSubtitle: haOffline && ha == .connected
                        ? haOfflineSubtitle(host: URL(string: config.baseUrl)?.host ?? "", lastContact: lastContact)
                        : haConnectionSubtitle(ha, homeName: homeName, lastContact: lastContact,
                                               pausedSince: pausedSince, now: Date()),
                    cpSubtitle: cpConnectionSubtitle(cpStatus, site: cp?.site, plugsFree: cp?.plugsFree),
                    haOffline: haOffline && ha == .connected,
                    cpBrain: cpBrain,
                    onTap: onRoute
                )

                // Every day section
                EveryDaySection(haReady: ha != .notSetUp, notificationsAllowed: notificationsAllowed, onTap: onRoute)

                // Look section
                LookSection(style: CardStyleStore.global(), onTap: onRoute)

                    HomeFooter()
                }
            }
            .refreshable { await refresh() }
            .background(HearthColor.page(scheme).ignoresSafeArea())

            if let message = toastMessage {
                ToastOverlay(message: message) {
                    toastMessage = nil
                }
                .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                .hearthContentAnimation(value: toastMessage, reduceMotion: reduceMotion)
            }
        }
        .task(id: config) { await load() }
        .onDisappear { thermostat.close() }
        // Back from the Home Screen (a widget may have just been added): look again.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await loadPlacement() }
                Task { notificationsAllowed = await GoodnightNotificationsLine.areAllowed() }
            }
            if homeReturn.phaseChanged(active: phase == .active, hasReading: alarm != nil) {
                rereadAlarm(.comingBack)
            }
        }
        .onChange(of: refreshSignal.alarmTick) { rereadAlarm(.goodnightEnded) }
        .onChange(of: refreshSignal.tick) { Task { await load() } }
        .onChange(of: refreshSignal.thermostatRefresh) {
            if let request = refreshSignal.thermostatRefresh {
                thermostat.refresh(request, source: .dashboardRefresh)
                RefreshSignal.shared.thermostatRefresh = nil
            }
        }
        .onChange(of: config) { _, newConfig in
            detectSignInTransition(newConfig: newConfig)
        }
    }

    // MARK: - Helpers

    /// Get started's steps still to do: devices the confirm left, and a widget to place.
    private func startSteps(haConnected: Bool) -> [GetStartedStep] {
        getStartedSteps(haConnected: haConnected,
                        devicesToChoose: haDevicesToChoose(waiting: FirstRunStore.devicesToChoose, config: config),
                        widgetPlaced: widgetPlaced)
    }

    private func loadPlacement() async {
        let placed: [WidgetInfo]? = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                switch result {
                case .success(let widgets): continuation.resume(returning: widgets)
                case .failure(let error):
                    // If iOS cannot say, make no claim either way, and keep the last answer.
                    Self.logger.error("Placed widgets unavailable: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: nil)
                }
            }
        }
        widgetPlaced = placed.map { !$0.isEmpty }
        guard let placed else { return }
        placedKinds = placedWidgetKinds(placed.map(\.kind))
        PlacedWidgetKindsCache.save(placedKinds)
    }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "Home")

    /// "Your widgets": the widgets on the Home Screen, then the configured ones not placed.
    private var stripKinds: [HomeWidgetKind] {
        yourWidgetKinds(placed: placedKinds,
                        configured: configuredWidgets(config: config, chargePointSignedIn: chargePointSignedIn))
    }

    /// The ChargePoint widget counts as set up: the phone's sign-in, or Hearth Brain running it.
    private var chargePointSignedIn: Bool { cpHomeChargePointSignedIn(phoneSignedIn: cpSignedIn, brain: cpBrain) }

    /// The one ChargePoint status all Home surfaces read, from the current stored session.
    private func currentCpStatus() -> CpConnectionStatus {
        guard let session = try? CpSessionStore.context().session else { return .notSetUp }
        return cpConnectionStatus(for: session)
    }

    private func builtItems() -> [HomeWidgetItem] {
        let kinds = stripKinds
        var readings: [HomeWidgetKind: WidgetReading] = [:]

        if let car {
            let health = widgetHealth(stale: car.stale, error: car.error != nil, needsSettings: car.needsSettings, needsSignIn: car.needsSignIn)
            let stateLine = car.stale ? "Stale data" : car.chargeLine
            readings[.car] = WidgetReading(health: health, stateLine: stateLine)
        }

        if let alarm {
            let health = widgetHealth(stale: alarm.stale, error: alarm.error != nil, needsSettings: alarm.needsSettings, needsSignIn: alarm.needsSignIn)
            // Its place in the strip stays while it is read again.
            let stateLine = alarm.stale || alarmReads.awaiting ? "Stale data" : alarm.stateWord
            readings[.alarm] = WidgetReading(health: health, stateLine: stateLine)
        }

        if let entry = thermostat.entry {
            let presentation = entry.presentation
            let thermostatError = presentation.recovery != .none
            let health = widgetHealth(stale: false, error: thermostatError, needsSettings: presentation.configuration != .ready, needsSignIn: presentation.configuration == .needsAuthentication)
            let stateLine: String
            if let temp = presentation.room.value, case .number(let val) = temp {
                stateLine = "\(Int(val.rounded()))°"
            } else if let state = presentation.state, let action = state.action {
                stateLine = action.capitalized
            } else if let state = presentation.state {
                stateLine = state.mode.capitalized
            } else {
                stateLine = "Unavailable"
            }
            readings[.thermostat] = WidgetReading(health: health, stateLine: stateLine)
        }

        if cpChecking {
            readings[.chargePoint] = WidgetReading(health: .ok, stateLine: CpHomeCheck.stateLine)
        } else if let cp {
            // CP snapshot uses `stale` for error state, no separate error field. The tile agrees with
            // the Connections row and the widget by deriving needs-sign-in from the same status.
            let needsSignIn = cpHomeNeedsSignIn(phone: currentCpStatus(), brain: cpBrain)
            let health = widgetHealth(stale: cp.stale, error: false, needsSettings: false, needsSignIn: needsSignIn)
            let stateLine = cpTileStateLine(bigAnswer: cp.bigAnswer, unit: cp.unit, stale: cp.stale)
            readings[.chargePoint] = WidgetReading(health: health, stateLine: stateLine)
        }

        // Signed out: every widget that reads Home Assistant shows its last reading, paused.
        if haConnectionStatus(config) == .needsSignIn {
            for kind in haWidgetKinds(kinds) {
                readings[kind] = WidgetReading(health: .paused, stateLine: HomeRowText.pausedCard)
            }
        }

        // A widget waiting for setup says so in its own word ("Connect", "Sign in", "Choose
        // favourites") and opens the page that sets it up.
        let ha = haConnectionStatus(config)
        let setups = Dictionary(uniqueKeysWithValues: kinds.compactMap { kind in
            homeWidgetSetup(kind, config: config, ha: ha, chargePointSignedIn: chargePointSignedIn).map { (kind, $0) }
        })
        return yourWidgetItems(kinds: kinds, placed: placedKinds, readings: readings, setups: setups)
    }

    /// The data each mini card's picture draws: Home's own reads for the car, alarm and
    /// ChargePoint, the preview model's for the rest (the thermostat draws its live entry).
    private func previewData(_ kinds: [HomeWidgetKind]) -> [HomeWidgetKind: CardStylePreviewData] {
        var data = preview.data
        if let car { data[.car] = .car(car) }
        if let alarm { data[.alarm] = .alarm(alarmReads.awaiting ? alarmAwaiting ?? alarm : alarm) }
        if cpChecking { data[.chargePoint] = .chargePoint(CpHomeCheck.card) }
        else if let cp { data[.chargePoint] = .chargePoint(cp) }
        return data.filter { kinds.contains($0.key) }
    }

    /// A pull on the page: what the old ⋯ Refresh did, then Home's own reads again.
    private func refresh() async {
        // Brain mode: ask Hearth Brain for the plug counts first (when due); Home's read follows.
        await CpBrainPlugRefresh.ask(.pullToRefresh, bumpApp: false, via: .card)
        onRefresh?()
        await load()
    }

    @ViewBuilder
    private func signInBanner() -> some View {
        let haStatus = haConnectionStatus(config)
        if haStatus == .needsSignIn {
            let detail = pausedWidgetsLine(configuredWidgets(config: config, chargePointSignedIn: chargePointSignedIn))
            SignInBanner(
                title: "Home Assistant needs sign-in",
                detail: detail
            ) {
                onRoute(.homeAssistant)
            }
        }
        // CP banner would go here if needed
    }

    /// The alarm alone, after Goodnight and on every return to Hearth: a read, never a command.
    private func rereadAlarm(_ reason: HomeAlarmReads.Reason) {
        guard config.isComplete else { return }
        let now = Date()
        let read = alarmReads.begin(reason, now: now)
        alarmAwaiting = AlarmLiveSnapshot.awaitingRead()
        // Its own task, never cancelled, so the old-reading look always ends.
        Task { takeAlarm(await AlarmLiveSnapshot.fetch(now: now), from: read) }
    }

    private func takeAlarm(_ snapshot: AlarmSnapshot?, from read: Int) {
        guard alarmReads.takes(read, checkedAt: AlarmLiveSnapshot.lastCheck(), failed: alarmAnswerFailed(snapshot)) else { return }
        alarm = snapshot.map { AlarmLiveSnapshot.currentFeedback($0) }
        guard alarmReads.awaiting else { return }
        alarmAwaiting = AlarmLiveSnapshot.awaitingRead()
        readAlarmAfterStep()
    }

    private func readAlarmAfterStep() {
        guard alarmFollowUp == nil else { return }
        alarmFollowUp = Task {
            let ended = await AlarmLiveSnapshot.stepsEnded()
            alarmFollowUp = nil
            if alarmReads.readsAgain(after: ended) { rereadAlarm(.comingBack) }
        }
    }

    private func load() async {
        thermostat.loadCache()
        let requestID = UUID()
        loadID = requestID
        loading = true
        let now = Date(), selected = config
        let alarmRead = alarmReads.begin(.refresh, now: now)
        // No verdict yet: ask Hearth Brain first (shared with the app's own probe, at most
        // `CpSettingsLoad.probeLimit`) so the read goes the right way; "Checking" meanwhile.
        let probeFirst = Self.cpCheckNeeded()
        cpChecking = probeFirst
        await withTaskGroup(of: CardResult.self) { group in
            group.addTask { .car(await CarLiveSnapshot.fetch(now: now)) }
            group.addTask { .alarm(selected.isComplete ? await AlarmLiveSnapshot.fetch(now: now) : nil) }
            group.addTask {
                if probeFirst { await CpSettingsLoad.probe { _ = await CpBrainModeCache.refresh() } }
                return .chargePoint(await CpLiveSnapshot.fetch(now: now))
            }
            for await result in group {
                guard !Task.isCancelled, loadID == requestID else { group.cancelAll(); return }
                switch result {
                case .car(let snapshot): car = snapshot
                case .alarm(let snapshot): takeAlarm(snapshot, from: alarmRead)
                case .chargePoint(let snapshot):
                    cp = snapshot
                    // After the probe: the verdict with the card it chose, so a brain card is never
                    // drawn as the phone's, nor the reverse.
                    if probeFirst { cpBrain = CpBrainModeCache.status(); cpChecking = false }
                }
            }
        }
        await loadHomeDetails(now: now)
        await loadPlacement()
        if loadID == requestID {
            loading = false
            cpBrain = CpBrainModeCache.status()
            // A background refresh may have set `expired`; keep the signed-in flag honest so the
            // Connections row and the widget configuration match what the widget now shows.
            cpSignedIn = (try? CpSessionStore.context().session.isSignedIn) == true
            // Snapshot widget health when signed out/expired for future comparison
            let currentState = authState(from: config)
            if currentState == .signedOut || currentState == .expired {
                previousWidgetHealth = currentWidgetHealth()
            }
        }
    }

    /// The home's name, when Home Assistant was last heard from, since when sign-in has been needed,
    /// whether notifications can reach the person, and the other widgets' pictures.
    private func loadHomeDetails(now: Date) async {
        let status = haConnectionStatus(config)
        pausedSince = HaContactStore.syncPaused(status, now: now)
        if status == .connected {
            do {
                let json = try await HaClient(config).configJson()
                HaContactStore.saveHomeName(haLocationName(configJson: json) ?? homeName)
                haOffline = false
            } catch {
                // Unreachable is said on the row (Offline); any other failure keeps the name known.
                NSLog("[Home] Home Assistant check failed: \(error)")
                haOffline = haUnreachable(error)
            }
        }
        homeName = HaContactStore.homeName()
        lastContact = HaContactStore.lastContact()
        notificationsAllowed = await GoodnightNotificationsLine.areAllowed()
        let kinds = configuredWidgets(config: config, chargePointSignedIn: chargePointSignedIn)
        for kind in kinds where ![.car, .alarm, .chargePoint, .thermostat].contains(kind) {
            await preview.load(kind, config: config)
        }
    }

    private static func cpCheckNeeded() -> Bool {
        #if DEBUG
        // The DEBUG harnesses' Home Assistant is made up: nothing to ask (as `CpLiveSnapshot`).
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return false
        }
        #endif
        return CpHomeCheck.needed(haConfigured: HaConfigStore.context()?.config != nil, verdict: CpBrainModeCache.current())
    }

    private func detectSignInTransition(newConfig: HaConfig) {
        let newAuthState = authState(from: newConfig)
        defer { previousAuthState = newAuthState }

        // Only fire toast on signed-out/expired → signed-in transition
        guard let previous = previousAuthState,
              (previous == .signedOut || previous == .expired),
              newAuthState == .signedIn else { return }

        // Snapshot current widget health after sign-in
        let currentHealth = currentWidgetHealth()
        let recoveredCount = countRecoveredWidgets(previousHealth: previousWidgetHealth, currentHealth: currentHealth)

        if let message = signedInToastMessage(recoveredCount: recoveredCount) {
            toastMessage = message
            Task {
                try? await Task.sleep(for: .seconds(4))
                if toastMessage == message { toastMessage = nil }
            }
        }
    }

    private func authState(from config: HaConfig) -> AuthState {
        if config.isSignedIn {
            return .signedIn
        } else if config.hasAuth {
            return .expired
        } else {
            return .signedOut
        }
    }

    private func currentWidgetHealth() -> [HomeWidgetKind: WidgetHealth] {
        let items = builtItems()
        var health: [HomeWidgetKind: WidgetHealth] = [:]
        for item in items {
            health[item.kind] = item.health
        }
        return health
    }

    private enum CardResult: Sendable {
        case car(CarSnapshot), alarm(AlarmSnapshot?), chargePoint(CpSnapshot)
    }
}

// MARK: - Previews

private extension HaConfig {
    static var populated: HaConfig {
        HaConfig(
            baseUrl: "https://home.example.com",
            token: "mock-token",
            entityId: "alarm_control_panel.home",
            refreshToken: "mock-refresh-token",
            lockId: "lock.front_door",
            climateId: "climate.thermostat",
            sensorsJson: "[\"sensor.temp\"]"
        )
    }
}

#Preview("Populated — Light") {
    HomeView(
        config: .populated,
        onRoute: { _ in }
    )
    .preferredColorScheme(.light)
}

#Preview("Populated — Dark") {
    HomeView(
        config: .populated,
        onRoute: { _ in }
    )
    .preferredColorScheme(.dark)
}

#Preview("First-run — Light") {
    HomeView(
        config: HaConfig(baseUrl: "", token: "", entityId: ""),
        onRoute: { _ in }
    )
    .preferredColorScheme(.light)
}

#Preview("First-run — Dark") {
    HomeView(
        config: HaConfig(baseUrl: "", token: "", entityId: ""),
        onRoute: { _ in }
    )
    .preferredColorScheme(.dark)
}

#Preview("Needs sign-in — Light") {
    HomeView(
        config: HaConfig(
            baseUrl: "https://home.example.com",
            token: "",
            entityId: "alarm_control_panel.home"
        ),
        onRoute: { _ in }
    )
    .preferredColorScheme(.light)
}

#Preview("Needs sign-in — Dark") {
    HomeView(
        config: HaConfig(
            baseUrl: "https://home.example.com",
            token: "",
            entityId: "alarm_control_panel.home"
        ),
        onRoute: { _ in }
    )
    .preferredColorScheme(.dark)
}

#Preview("Large text — Light") {
    HomeView(
        config: .populated,
        onRoute: { _ in }
    )
    .environment(\.sizeCategory, .accessibilityExtraLarge)
    .preferredColorScheme(.light)
}

/// The last kinds iOS said were on the Home Screen, so "Your widgets" opens in the same order it
/// last had instead of reshuffling while iOS is asked again.
enum PlacedWidgetKindsCache {
    private static let key = "home.placedWidgetKinds"

    static func load(_ defaults: UserDefaults = .standard) -> [HomeWidgetKind] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(HomeWidgetKind.init(rawValue:))
    }

    static func save(_ kinds: [HomeWidgetKind], _ defaults: UserDefaults = .standard) {
        defaults.set(kinds.map(\.rawValue), forKey: key)
    }
}
