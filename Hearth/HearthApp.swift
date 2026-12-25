import UIKit
import SwiftUI
import WidgetKit
import HearthKit

@main
struct HearthApp: App {
    /// The push token and what a Hearth Brain alert does (`CpPushCenter`).
    @UIApplicationDelegateAdaptor(HearthAppDelegate.self) private var appDelegate
    #if DEBUG
    private let probeSelection: CarRouteProbeSelection
    #endif
    init() {
        HearthFontRegistration.registerIfNeeded()
        CpBackgroundRefresh.register()
        #if DEBUG
        if CpSessionStore.fixtureActive {
            probeSelection = .inactive
            return
        }
        // Render harness (docs/RENDER-HARNESS.md). Inert unless `-demoHouse` is, or was last, passed.
        DemoHouse.prepareLaunch()
        // The tap matrix's loopback stub (`-tapMatrixStub https://127.0.0.1:<port>`), after the demo
        // house so a demo sign-out never clears it.
        TapMatrixSeams.applyLaunchArguments()
        GarageRunSeam.apply()
        IosEndsSeam.apply()
        NoticeSlowSeam.apply()
        NoticeOrderSeam.apply()
        probeSelection = CarRouteProbe.resolveLaunch(arguments: ProcessInfo.processInfo.arguments)
        if case .inactive = probeSelection,
           Self.settingsFixture() == nil,
           ProcessInfo.processInfo.arguments.contains("-parityLive") { ParityCatalog.deactivateWidget() }
        #endif
        // After the DEBUG harnesses are decided: they never collect a push token.
        CpPushCenter.install()
        CpPhoneLog.app("launch")
    }
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            Group {
            if CpSessionStore.fixtureActive {
                CpOwnedNativeHost()
            } else {
            switch probeSelection {
            case .armed(let run): CarReadingsProbeHost(run: run)
            case .blocked(let reason): CarReadingsProbeBlockedHost(reason: reason)
            case .inactive:
                if TapMatrixSeams.exportRequested { TapMatrixExportScreen() }
                else if let stage = CpCardStageLiveScreen.launch() { CpCardStageLiveScreen(stageID: stage) }
                else if let stage = CpCardStageWidgetScreen.launch() { CpCardStageWidgetScreen(stageID: stage) }
                else if WidgetTapProofScreen.requested() { WidgetTapProofScreen() }
                else if let live = CpLiveFixture.launch() { CpLiveActivityFixtureScreen(fixture: live) }
                else if let state = Self.carReadingsFixture() { CarReadingsFixtureHost(state: state) }
                else if let concept = Self.accessibleFixture() { AccessibleBeaconFixtureScreen(concept: concept) }
                else if let fixture = Self.settingsFixture() { SettingsFixtureScreen(fixture: fixture) }
                else if let lights = HiddenLightsFixture.launch() { HiddenLightsFixtureScreen(fixture: lights) }
                else if let allLights = AllLightsFixture.launch() { AllLightsFixtureScreen(fixture: allLights) }
                else if Self.designGallery() { DesignSystemGallery() }
                else if let preview = Self.homePreview() { HomePreviewFixture(previewCase: preview) }
                else if let page = Self.phase3Page() { Phase3PageFixture(pageCase: page) }
                else if ParityCatalog.launchListsRenderIDs() { ParityRenderIndexScreen() }
                else if let board = AvoidSharedBoard.launch() { AvoidSharedBoardScreen(board: board) }
                else if CompactThermostatRenderLaunch.requested() { CompactThermostatRenderScreen() }
                else if ThermostatMediumRenderLaunch.requested() { ThermostatMediumRenderScreen() }
                else if CpCardFitAuditScreen.requested() { CpCardFitAuditScreen() }
                else if CpFitAuditScreen.requested() { CpFitAuditScreen() }
                else if let budget = ParityBudgetScreen.launch() {
                    ParityBudgetScreen(id: budget.id, slot: budget.slot, extra: CpCardStageFixtures.view)
                }
                else if let id = Self.parityState() { ParityStateScreen(id: id) }
                else { ContentView() }
            }
            }
            }
            // Render harness: `-renderColorScheme light|dark` draws the app in that appearance.
            // Without the argument nothing is applied.
            .modifier(RenderColorSchemeOverride())
            #else
            if let id = Self.parityState() { ParityStateScreen(id: id) }
            else { ContentView() }
            #endif
        }
    }

    #if DEBUG
    private static func carReadingsFixture() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-carRouteFixture"), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private static func accessibleFixture() -> AccessibleBeaconConcept? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-accessibleFixture"), index + 1 < args.count else { return nil }
        return AccessibleBeaconConceptCatalog.concept(args[index + 1])
    }

    private static func settingsFixture() -> SettingsFixtureCase? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-settingsFixture") else { return nil }
        guard i + 1 < args.count else { return .fresh }
        // An invalid debug selector still stays on the inert branch.
        return SettingsFixtureCase(rawValue: args[i + 1]) ?? .fresh
    }

    private static func designGallery() -> Bool {
        return ProcessInfo.processInfo.arguments.contains("-designGallery")
    }

    private static func homePreview() -> HomePreviewCase? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-homePreviewFirstRun") { return .firstRun }
        if args.contains("-homePreview") { return .populated }
        return nil
    }

    private static func phase3Page() -> Phase3PageCase? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-haPage") { return .haConnected }
        if args.contains("-haPageNeedsSignIn") { return .haNeedsSignIn }
        if args.contains("-cpPage") { return .cpConnected }
        if args.contains("-cpPageNotSetUp") { return .cpNotSetUp }
        if args.contains("-cpAlerts") { return .cpAlerts }
        // `-cpPageBrain <on|rejected|unreachable|notAllowed>`: the page while Hearth Brain runs ChargePoint.
        if let i = args.firstIndex(of: "-cpPageBrain"), i + 1 < args.count { return .cpBrain(args[i + 1]) }
        // `-cpPageBrainLate <afterProbe|afterRead|checking|hungProbe>`: the page opened on its sign-in
        // route while the brain probe decides (MockCpBrainLateRuntime).
        if let i = args.firstIndex(of: "-cpPageBrainLate"), i + 1 < args.count { return .cpBrainLate(args[i + 1]) }
        // `-connectionsBrain`: Home's Connections row in each brain state, stacked.
        if args.contains("-connectionsBrain") { return .connectionsBrain }
        return nil
    }
    #endif

    /// `-parityState <id>` renders a single Beacon state full-screen for the parity-gallery
    /// screenshot script (docs/parity-comparison). No effect in normal use.
    private static func parityState() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-parityState"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}

/// Single-page Home dashboard: reads the signed-in `HaConfig` (shared with the widget via the App Group)
/// and shows the real Home dashboard — or the Home Assistant sign-in when not yet connected.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var config: HaConfig?
    @ObservedObject private var climateGate = ClimateGate.shared
    @ObservedObject private var garageGate = GarageGate.shared
    @ObservedObject private var cpSetup = CpSetupGate.shared
    @ObservedObject private var cpDetails = CpDetailsRequest.shared
    @ObservedObject private var alarmPage = AlarmPageRequest.shared
    @ObservedObject private var haSetup = HaSetupGate.shared
    @ObservedObject private var carReadings = CarReadingsGate.shared
    @State private var presentedSheet: HearthSheet?
    /// The legacy confirm sheet's send failed: its line, shown once (QA-101 DL-CONFIRM).
    @State private var cpConfirmFailure: String?
    /// The widget page opens scrolled to its Uses (opened from a widget's Choose key).
    @State private var widgetPageFocusesUses = false
    @State private var thermostatAdmission = ThermostatRouteAdmission()
    @State private var thermostatModel: ThermostatControlsModel?
    #if DEBUG
    /// Render harness: the picker `-demoPicker <name>` opens over the demo Home.
    @State private var demoPicker: DemoHousePicker?
    #endif
    private let carReadingsRuntime: CarReadingsRuntime
    private let inertTabs: Bool
    /// Leave-by times and Travel days open as bottom sheets of the same height.
    private static let featureSheetHeight: CGFloat = 520
    private static let safetySheetHeight: CGFloat = 440

    init(carReadingsRuntime: CarReadingsRuntime? = nil, inertTabs: Bool = false) {
        self.carReadingsRuntime = carReadingsRuntime
            ?? (inertTabs ? CarReadingsRuntime(tickets: nil, state: nil) : .live)
        self.inertTabs = inertTabs
        _config = State(initialValue: inertTabs ? nil : HaConfigStore.load())
    }

    /// Home with its dialogs and the pages a tap elsewhere asks for. Apart from `body`: as one expression
    /// the two are too much for the compiler.
    private var requestsView: some View {
        rootView
        .confirmationDialog(climateGate.pick?.title ?? "", isPresented: Binding(
            get: { !inertTabs && climateGate.pick != nil },
            set: { if !inertTabs && !$0 { climateGate.dismiss() } }
        ), titleVisibility: .visible, presenting: climateGate.pick) { pick in
            ForEach(pick.options, id: \.self) { opt in
                Button(opt.capitalized) { if !inertTabs { climateGate.choose(pick, opt) } }
            }
            Button("Cancel", role: .cancel) { if !inertTabs { climateGate.dismiss() } }
        }
        .alert("Couldn't update thermostat", isPresented: Binding(
            get: { !inertTabs && climateGate.error != nil }, set: { if !inertTabs && !$0 { climateGate.error = nil } }
        )) {
            Button("OK") { if !inertTabs { climateGate.error = nil } }
        } message: { Text(climateGate.error ?? "") }
        .alert("Open the garage?", isPresented: Binding(
            get: { !inertTabs && garageGate.confirming != nil },
            set: { if !inertTabs && !$0 { garageGate.cancel() } }
        ), presenting: garageGate.confirming) { id in
            Button("Open", role: .destructive) { if !inertTabs { garageGate.confirm(id) } }
            Button("Cancel", role: .cancel) { if !inertTabs { garageGate.cancel() } }
        }
        .onChange(of: cpSetup.route, initial: true) {
            guard let route = cpSetup.route else { return }
            cpSetup.route = nil
            retireThermostat()
            presentedSheet = .chargePointPage(route, UUID())
        }
        .onChange(of: alarmPage.request, initial: true) {
            // A tap on Goodnight's notification (QA-206).
            guard alarmPage.request != nil else { return }
            alarmPage.request = nil
            guard !inertTabs else { return }
            retireThermostat()
            widgetPageFocusesUses = false
            presentedSheet = .widgetPage(.alarm, UUID())
        }
        .onChange(of: cpDetails.request, initial: true) {
            // A tap on a ChargePoint notification, Hearth Brain's or the phone's own: the
            // ChargePoint details sheet (F-104, F-107, QA-106).
            guard cpDetails.request != nil else { return }
            cpDetails.request = nil
            guard !inertTabs else { return }
            retireThermostat()
            presentedSheet = .chargePointDetails(UUID())
        }
        .onChange(of: carReadings.request, initial: true) {
            guard let request = carReadings.request else { return }
            carReadings.request = nil
            presentCarReadings(request)
        }
    }

    var body: some View {
        requestsView
        .onOpenURL { handleOpenURL($0) }
        .onChange(of: haSetup.request, initial: true) {
            guard haSetup.request != nil else { return }
            haSetup.request = nil
            retireThermostat()
            if !inertTabs { config = HaConfigStore.load() }
            // A widget's key: that widget's page, at its Uses, once Home Assistant is connected
            // (Android opens the widget's own Settings scope); otherwise connection settings.
            let destination = widgetSetupDestination(kindID: haSetup.kind, haConnected: config?.carReady == true,
                                                     reconnect: haSetup.reconnect)
            haSetup.kind = nil
            switch destination {
            case .widgetPage(let kind):
                widgetPageFocusesUses = true
                presentedSheet = .widgetPage(kind, UUID())
            case .homeAssistant:
                presentedSheet = .homeAssistantPage(UUID())
            case .signIn:
                // "Sign in" signs in: the reconnect sheet, never the settings page (QA-96).
                presentedSheet = .reconnect(UUID(), returningTo: nil)
            }
        }
        .onChange(of: presentedSheet?.id) {
            if let sheet = presentedSheet, case .thermostat = sheet { return }
            thermostatModel?.close(); thermostatModel = nil; thermostatAdmission.close()
        }
        // `initial`: a cold launch already active runs this once on appear; one still inactive runs
        // it when it turns active. Either way once per launch (QA M2: no second appear-time ask).
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            guard !inertTabs else { return }
            // Leaving the app: ask iOS to bring ChargePoint back at auto-run's next action time.
            if newPhase == .background { CpBackgroundRefresh.schedule() }
            guard newPhase == .active else { return }
            // The ChargePoint widget redraws whenever Hearth is opened: a reload from the app in
            // the foreground is not rationed, so a step a dropped push left loading closes at once
            // (owner bug, TestFlight 86).
            CpWidgetOperation.reload(.foreground)
            // The phone's diagnostics: this foreground, then the ring uploaded (brain mode only).
            CpPhoneLog.app("foreground")
            CpPushCenter.recordLiveAuthorization()
            CpDiagnosticsForegroundUpload.start()
            // First: the Live Activity from the freshest stored state, so opening Hearth fixes a
            // stale one at once (the widget extension may have read since the app last ran).
            Task { await CpLiveActivityController.syncFromStore() }
            // Whether Hearth Brain runs ChargePoint here: re-asked on every return to the app; then,
            // in brain mode, the plug counts when missing or older than 2 minutes, and always one
            // brain read that redraws Home and the Live Activity (QA F13).
            Task {
                await CpBrainModeCache.refresh()
                // Brain mode: Hearth Brain is told where to push, when anything changed.
                CpPushCenter.refresh()
                await CpBrainPlugRefresh.foreground()
            }
            HouseScheduler.refreshScheduleIfNeeded()
            // Hidden lights: suggestions for lights not yet decided, at most every 6 hours.
            Task { await HiddenLightsRefresher.refreshIfDue() }
        }
        #if DEBUG
        .onAppear { handleDebugLaunchArgs() }
        .sheet(item: $demoPicker) { picker in
            if let config { DemoHousePickerHost(picker: picker, config: config) }
        }
        #endif
        .alert(cpConfirmFailure ?? "", isPresented: Binding(
            get: { cpConfirmFailure != nil }, set: { if !$0 { cpConfirmFailure = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .sheet(item: $presentedSheet) { sheet in
            Group {
            switch sheet {
            case .reconnect(_, let original):
                NavigationStack {
                    if inertTabs {
                        ControlledSetupScreen(title: "Controlled Home Assistant reconnect",
                            onCancel: { finishReconnect(sheet, completed: false) },
                            onComplete: { finishReconnect(sheet, completed: true) })
                    } else {
                        SignInView(initialURL: config?.baseUrl) {
                            finishReconnect(sheet, completed: true)
                        }
                        .hearthCloseButton("Cancel") { finishReconnect(sheet, completed: false) }
                    }
                }
                .id(sheet.id)
                .interactiveDismissDisabled(original != nil)
            case .thermostat(let request):
                if let model = thermostatModel, model.request.eventID == request.eventID {
                    ThermostatControlsScreen(model: model,
                        onClose: {
                            guard presentedSheet?.id == sheet.id else { return }
                            retireThermostat(); presentedSheet = nil
                        }, onSettings: {
                            guard presentedSheet?.id == sheet.id else { return }
                            // The Thermostat widget's own page, never just back to Home (QA-102).
                            handleHomeRoute(thermostatReadingsSettingsRoute)
                        }, onReconnect: {
                            guard presentedSheet?.id == sheet.id else { return }
                            let returning = ThermostatRecoveryReturn(original: request)
                            thermostatModel?.close(); thermostatAdmission.close()
                            presentedSheet = .thermostatReconnect(returning)
                        })
                        .id(request.eventID)
                }
            case .thermostatReconnect(let returning):
                NavigationStack {
                    if inertTabs {
                        ControlledSetupScreen(title: "Controlled Home Assistant reconnect",
                            onCancel: { finishThermostatReconnect(sheet, completed: false) },
                            onComplete: { finishThermostatReconnect(sheet, completed: true) })
                    } else {
                        SignInView(initialURL: config?.baseUrl) { finishThermostatReconnect(sheet, completed: true) }
                            .hearthCloseButton("Cancel") { finishThermostatReconnect(sheet, completed: false) }
                    }
                }.id(returning.transitionID).interactiveDismissDisabled()
            case .car(let request):
                CarReadingsScreen(request: request, runtime: carReadingsRuntime,
                    onClose: {
                        guard presentedSheet?.id == sheet.id else { return }
                        presentedSheet = nil
                    },
                    onSettings: {
                        guard presentedSheet?.id == sheet.id else { return }
                        if !inertTabs { config = HaConfigStore.load() }
                        #if DEBUG
                        recordCarTransition("settingsStarted", original: request, transitionID: sheet.id)
                        #endif
                        // "Widget settings": the Car widget's own page.
                        widgetPageFocusesUses = false
                        presentedSheet = inertTabs ? nil : .widgetPage(.car, UUID())
                    },
                    onReconnect: {
                        guard presentedSheet?.id == sheet.id else { return }
                        if !inertTabs { config = HaConfigStore.load() }
                        let reconnect = HearthSheet.reconnect(UUID(), returningTo: request)
                        #if DEBUG
                        recordCarTransition("reconnectStarted", original: request, transitionID: reconnect.id)
                        #endif
                        presentedSheet = reconnect
                    })
                .id(request.id)
            case .homeAssistantPage(_):
                NavigationStack {
                    HomeAssistantPage(config: config, runtime: LiveSettingsRuntime.shared) {
                        config = $0
                    }
                    .hearthCloseButton {
                        guard presentedSheet?.id == sheet.id else { return }
                        if !inertTabs { config = HaConfigStore.load() }
                        presentedSheet = nil
                    }
                }
                .id(sheet.id)
            case .chargePointPage(let initialRoute, _):
                NavigationStack {
                    ChargePointPage(initialRoute: initialRoute, runtime: LiveSettingsRuntime.shared,
                                    onRoute: handleHomeRoute)
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .id(sheet.id)
            case .chargePointConfirm(let request, let content, _):
                CpConfirmSheet(content: content) { step in
                    guard presentedSheet?.id == sheet.id else { return }
                    presentedSheet = nil
                    guard let step, !inertTabs else { return }
                    // Every charger excluded: the step's one answer opens the page that fixes it.
                    if step == .openExcludedChargers {
                        presentedSheet = .chargePointPage(.excludedChargers, UUID())
                        return
                    }
                    Task {
                        // A refused or failed send says why, never vanishes (QA-101 DL-CONFIRM).
                        let result = await CpCardSource.send(step, origin: request.origin, via: .widget)
                        if let line = cpConfirmSheetFailureLine(result) { cpConfirmFailure = line }
                    }
                }
                .id(sheet.id)
            case .chargePointDetails(_):
                NavigationStack {
                    CpLiveDetailsSheet(inert: inertTabs) {
                        guard presentedSheet?.id == sheet.id else { return }
                        presentedSheet = .chargePointPage(nil, UUID())
                    }
                    .hearthCloseButton {
                        guard presentedSheet?.id == sheet.id else { return }
                        presentedSheet = nil
                    }
                }
                .id(sheet.id)
            case .widgetPage(let kind, _):
                NavigationStack {
                    WidgetPage(kind: kind, config: config, focusesUses: widgetPageFocusesUses,
                               onRoute: handleHomeRoute) { next in
                        config = next
                    }
                    .hearthCloseButton {
                        guard presentedSheet?.id == sheet.id else { return }
                        if !inertTabs { config = HaConfigStore.load() }
                        presentedSheet = nil
                    }
                }
                .id(sheet.id)
            case .addWidgetGallery(_):
                NavigationStack {
                    AddWidgetGallery(
                        config: config,
                        cpSignedIn: (try? CpSessionStore.context().session.isSignedIn) == true,
                        onPick: { kind in
                            widgetPageFocusesUses = false
                            presentedSheet = .widgetPage(kind, UUID())
                        },
                        onConnectHA: {
                            presentedSheet = .homeAssistantPage(UUID())
                        }
                    )
                    .hearthCloseButton {
                        guard presentedSheet?.id == sheet.id else { return }
                        presentedSheet = nil
                    }
                }
                .id(sheet.id)
            case .cardStylePage(let kind, _):
                NavigationStack {
                    CardStylePage(kind: kind, config: config,
                                  cpSignedIn: (try? CpSessionStore.context().session.isSignedIn) == true)
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .id(sheet.id)
            case .morningCommute(_):
                NavigationStack {
                    MorningCommutePage()
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .id(sheet.id)
            case .leaveBy(_):
                NavigationStack {
                    LeaveByPage()
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .presentationDetents([.height(Self.featureSheetHeight), .medium])
                .presentationDragIndicator(.visible)
                .id(sheet.id)
            case .travelDays(_):
                NavigationStack {
                    TravelDaysPage()
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .presentationDetents([.height(Self.featureSheetHeight), .medium])
                .presentationDragIndicator(.visible)
                .id(sheet.id)
            case .safetyAlerts(_):
                NavigationStack {
                    SafetyAlertsPage()
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                // Sized to its content, Home showing above it (as Android's short sheet).
                .presentationDetents([.height(Self.safetySheetHeight), .large])
                .presentationDragIndicator(.visible)
                .id(sheet.id)
            case .goodnight(_):
                NavigationStack {
                    GoodnightPage(onAddAlarm: { destination in
                        guard presentedSheet?.id == sheet.id else { return }
                        switch destination {
                        case .widgetPage(let kind):
                            widgetPageFocusesUses = true
                            presentedSheet = .widgetPage(kind, UUID())
                        case .homeAssistant, .signIn:
                            presentedSheet = .homeAssistantPage(UUID())
                        }
                    })
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .id(sheet.id)
            case .routines(_):
                NavigationStack {
                    RoutinesPage()
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .id(sheet.id)
            case .allLights(_):
                NavigationStack {
                    AllLightsScreen(service: AllLightsLive.service)
                        .hearthCloseButton {
                            guard presentedSheet?.id == sheet.id else { return }
                            presentedSheet = nil
                        }
                }
                .id(sheet.id)
            case .devicePicks(_):
                DevicePicksSheet(runtime: LiveSettingsRuntime.shared) {
                    guard presentedSheet?.id == sheet.id else { return }
                    if !inertTabs { config = HaConfigStore.load() }
                    presentedSheet = nil
                }
                .id(sheet.id)
                .interactiveDismissDisabled()
            }
            }
            // The tap matrix asserts where an allowed app-open lands (never spoken by VoiceOver).
            .accessibilityIdentifier("screen.\(sheet.screenID)")
        }
    }

    /// A widget key's sheet, in Android's words for the card as it stands now.
    private func presentChargePointConfirm(_ request: CpConfirmRequest) {
        let card = inertTabs ? nil : CpCardSource.current()
        let content = cpConfirmContent(request, context: CpCardSource.confirmContext(card), now: Date())
        retireThermostat()
        presentedSheet = .chargePointConfirm(request, content, UUID())
    }

    /// URL delivery remains local to this scene; compatible intent delivery shares this sink.
    private func presentCarReadings(_ request: CarReadingsRequest) {
        guard request.destination != .inert else { return }
        retireThermostat()
        presentedSheet = .car(request)
    }

    private func retireThermostat() {
        thermostatModel?.close(); thermostatModel = nil; thermostatAdmission.close()
        if !inertTabs { ClimateGate.shared.retire() }
    }
    private func presentThermostat(_ destination: ThermostatDestination) {
        guard let request = thermostatAdmission.admit(destination) else { return }
        if thermostatModel?.request.eventID == request.eventID {
            thermostatModel?.revalidate()
            return
        }
        thermostatModel?.close()
        if !inertTabs { ClimateGate.shared.retire() }
        thermostatModel = ThermostatControlsModel(request: request,
            runtime: inertTabs ? ThermostatReadingsRuntime(tickets: nil, state: nil) : .live)
        presentedSheet = .thermostat(request)
    }
    private func finishThermostatReconnect(_ sheet: HearthSheet, completed: Bool) {
        guard presentedSheet?.id == sheet.id,
              case .thermostatReconnect(let returning) = sheet else { return }
        if completed, !inertTabs { config = HaConfigStore.load() }
        thermostatAdmission.close()
        presentThermostat(returning.original.destination)
    }

    private func finishReconnect(_ sheet: HearthSheet, completed: Bool) {
        guard presentedSheet?.id == sheet.id,
              case .reconnect(_, let original) = sheet else { return }
        if completed, !inertTabs { config = HaConfigStore.load() }
        if let original {
            let reopened = original.reopened()
            #if DEBUG
            recordCarTransition(completed ? "reconnectReturned" : "reconnectCancelled",
                original: original, reopened: reopened, transitionID: sheet.id)
            #endif
            presentCarReadings(reopened)
        } else {
            presentedSheet = nil
        }
    }

    #if DEBUG
    /// Observes existing ownership decisions; it never chooses a destination or reads a store.
    private func recordCarTransition(_ phase: String, original: CarReadingsRequest,
                                     reopened: CarReadingsRequest? = nil, transitionID: String) {
        var fields = ["requestID": original.id.uuidString, "transitionID": transitionID,
                      "ticketID": original.ticketID?.uuidString ?? "unavailable"]
        if let reopened { fields["requestEventID"] = reopened.id.uuidString }
        carReadingsRuntime.probeReceipts?.record(phase: phase, fields: fields)
    }
    #endif

    @ViewBuilder private var rootView: some View {
        if inertTabs {
            Text("Controlled Car route fixture · Single-page root")
        } else if let config, config.carReady {
            HomeView(config: config, onRoute: handleHomeRoute, onRefresh: refreshFromHome)
                .accessibilityIdentifier("screen.home")
        } else {
            SignInView(onSignedIn: {
                config = HaConfigStore.load()
                // First sign-in: pick the devices Home Assistant makes clear, confirm the rest.
                Task { await offerDevicePicksIfNeeded() }
            })
            .accessibilityIdentifier("screen.sign-in")
        }
    }

    /// "Your home" opens only when sign-in left an empty slot Home Assistant has something for
    /// (`HaAutoPick.offersPicks`): never for an account whose devices are all chosen, and never
    /// just to say nothing was found. A failed look says nothing; the widget pages still pick.
    private func offerDevicePicksIfNeeded() async {
        let runtime = LiveSettingsRuntime.shared
        guard !inertTabs, let snapshot = runtime.loadHa(), let signedIn = snapshot.config, signedIn.carReady,
              HaAutoPick.hasOpenSlot(signedIn) else { return }
        do {
            let discovery = try await runtime.discoverHa(config: signedIn, scope: snapshot.scope, purpose: .names)
            guard HaAutoPick.offersPicks(config: signedIn, statesJSON: discovery.statesJSON),
                  presentedSheet == nil else { return }
            presentedSheet = .devicePicks(UUID())
        } catch {
            NSLog("[FirstRun] device look after sign-in failed: \(friendlyError(error))")
        }
    }

    /// A link Hearth was opened with: a widget's or Live Activity's key, a deep link (kept out of
    /// `body`'s modifier chain so the type checker keeps up).
    private func handleOpenURL(_ url: URL) {
        #if DEBUG
        TapMatrixSeams.noteOpened(url, via: "onOpenURL")
        #endif
        // "Open app" on a ChargePoint widget or Live Activity: hand it on to ChargePoint.
        if let targets = cpExternalOpenTargets(for: url) {
            openFirst(targets)
            return
        }
        // A ChargePoint widget key Android confirms: its confirm or picker sheet.
        if let request = CpConfirmRequest(url: url) {
            presentChargePointConfirm(request)
            return
        }
        // "Lights ›" on the Lights widget: All lights.
        if LightsLink.matches(url) {
            retireThermostat()
            presentedSheet = .allLights(UUID())
            return
        }
        // The ChargePoint card's own tap: its details sheet.
        if cpIsDetailsLink(url) {
            retireThermostat()
            presentedSheet = .chargePointDetails(UUID())
            return
        }
        // Every charger excluded (brain 0.3.9): the card's key opens Settings › ChargePoint › Excluded chargers.
        if cpIsExcludedChargersLink(url) {
            guard !inertTabs else { return }
            retireThermostat()
            presentedSheet = .chargePointPage(.excludedChargers, UUID())
            return
        }
        // "Update Hearth" on a ChargePoint card: TestFlight, else Hearth's TestFlight link (QA-105).
        if cpIsUpdateHearthLink(url) {
            openFirst(hearthUpdateTargets(hearthUpdateSource(
                receiptName: Bundle.main.appStoreReceiptURL?.lastPathComponent,
                hasEmbeddedProfile: Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") != nil)))
            return
        }
        // "Open Hearth Brain" on a ChargePoint card: Home Assistant's Hearth Brain page; with no
        // Home Assistant address yet, Settings › Home Assistant (QA-101 DL-BRAIN).
        if cpIsBrainPageLink(url) {
            land(cpBrainPageLanding(baseUrl: HaConfigStore.load()?.baseUrl, homeShown: config?.carReady == true))
            return
        }
        // "Open Hearth" on a ChargePoint card: Home Assistant's sign-in, or with it signed in the
        // ChargePoint page, where Hearth Brain's account is set up (QA-101 DL-HOME).
        if cpIsHearthHomeLink(url) {
            land(cpHearthHomeLanding(homeShown: config?.carReady == true,
                                     ha: HaConfigStore.load().map(haConnectionStatus),
                                     signInRefused: CpBrainModeCache.status()?.verdict.haSignInNeeded == true))
            return
        }
        if let destination = thermostatDestination(from: url) {
            presentThermostat(destination)
            return
        }
        guard let destination = carReadingsDestination(from: url) else { return }
        let request = CarReadingsRequest(destination: destination)
        #if DEBUG
        var fields = ["requestID": request.id.uuidString, "destination": "unavailable"]
        if case .ticket(let id) = destination {
            fields["destination"] = "ticket"
            fields["ticketID"] = id.uuidString
        }
        carReadingsRuntime.probeReceipts?.record(phase: "sceneReceived", fields: fields)
        #endif
        presentCarReadings(request)
    }

    /// Lands a ChargePoint card's Hearth link where `cpBrainPageLanding` / `cpHearthHomeLanding`
    /// say (QA-101).
    private func land(_ landing: CpLinkLanding) {
        switch landing {
        case .open(let url): openFirst([url])
        case .homeAssistantPage:
            guard !inertTabs else { return }
            retireThermostat()
            presentedSheet = .homeAssistantPage(UUID())
        case .homeAssistantSignIn:
            guard !inertTabs else { return }
            retireThermostat()
            presentedSheet = .reconnect(UUID(), returningTo: nil)
        case .chargePointPage:
            guard !inertTabs else { return }
            retireThermostat()
            presentedSheet = .chargePointPage(nil, UUID())
        case .stay: break   // the first screen is already Home Assistant's sign-in
        }
    }

    private func handleHomeRoute(_ route: HomeRoute) {
        switch route {
        case .homeAssistant:
            retireThermostat()
            presentedSheet = .homeAssistantPage(UUID())
        case .signIn:
            retireThermostat()
            presentedSheet = .reconnect(UUID(), returningTo: nil)
        case .chargePoint:
            retireThermostat()
            presentedSheet = .chargePointPage(nil, UUID())
        case .widget(let kind):
            retireThermostat()
            widgetPageFocusesUses = false
            presentedSheet = .widgetPage(kind, UUID())
        case .addWidget:
            retireThermostat()
            presentedSheet = .addWidgetGallery(UUID())
        case .cardStyle(let kind):
            retireThermostat()
            presentedSheet = .cardStylePage(kind, UUID())
        case .settings:
            // No-op: Settings tab removed in single-page refactor
            break
        case .leaveBy:
            retireThermostat()
            presentedSheet = .leaveBy(UUID())
        case .travelDays:
            retireThermostat()
            presentedSheet = .travelDays(UUID())
        case .safetyAlerts:
            retireThermostat()
            presentedSheet = .safetyAlerts(UUID())
        case .goodnight:
            retireThermostat()
            presentedSheet = .goodnight(UUID())
        case .routines:
            retireThermostat()
            presentedSheet = .routines(UUID())
        case .chooseDevices:
            retireThermostat()
            presentedSheet = .devicePicks(UUID())
        }
    }

    private func refreshFromHome() {
        RefreshSignal.shared.bump()
        if let context = HaConfigStore.context(), let selection = ThermostatSelectionOrigin(context) {
            RefreshSignal.shared.requestThermostatRefresh(ThermostatRefreshRequest(selection: selection))
        }
    }

    #if DEBUG
    /// Phase 4 widget DEBUG launch hooks (applied after initial tab/fixture setup)
    private func handleDebugLaunchArgs() {
        guard !inertTabs, presentedSheet == nil else { return }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-addGallery") {
            presentedSheet = .addWidgetGallery(UUID())
        } else if let index = args.firstIndex(of: "-widgetPage"), index + 1 < args.count,
                  let kind = HomeWidgetKind(rawValue: args[index + 1]) {
            widgetPageFocusesUses = false
            presentedSheet = .widgetPage(kind, UUID())
        } else if let index = args.firstIndex(of: "-cardStyle") {
            // `-cardStyle` is All cards; `-cardStyle <kind>` is that widget's own page.
            let kind = index + 1 < args.count ? HomeWidgetKind(rawValue: args[index + 1]) : nil
            presentedSheet = .cardStylePage(kind, UUID())
        } else if args.contains("-morningCommute") {
            presentedSheet = .morningCommute(UUID())
        } else if args.contains("-leaveBy") {
            presentedSheet = .leaveBy(UUID())
        } else if args.contains("-travelDays") {
            presentedSheet = .travelDays(UUID())
        } else if args.contains("-safetyAlerts") {
            presentedSheet = .safetyAlerts(UUID())
        } else if args.contains("-goodnight") {
            presentedSheet = .goodnight(UUID())
        } else if args.contains("-routines") {
            presentedSheet = .routines(UUID())
        } else if let index = args.firstIndex(of: "-cpConfirm"), index + 1 < args.count {
            // Render harness: `-cpConfirm <kind>[:<auto mode>]`, a widget key's sheet over a fixed
            // site; its answer sends nothing (the fixture origin matches no card).
            let parts = args[index + 1].split(separator: ":").map(String.init)
            if let kind = CpConfirmKind(rawValue: parts[0]),
               let request = CpConfirmRequest(kind: kind, origin: "render-fixture",
                                              autoMode: parts.count > 1 ? CpDesiredAutoAction(rawValue: parts[1]) : nil) {
                let context = CpConfirmContext(site: "Amazon Day 1", address: "2121 7th Ave, Seattle, WA",
                                               chargers: 43, snoozesLeft: 1, autoArmed: false, charger: "SEA41-29")
                presentedSheet = .chargePointConfirm(request, cpConfirmContent(request, context: context, now: Date()), UUID())
            }
        } else if let index = args.firstIndex(of: "-cpWidgetStep"), index + 1 < args.count {
            // Render harness: `-cpWidgetStep <kind>[:<auto mode>]` opens that key's step on the
            // home-screen widget, as its first tap would, for states the sandbox can't safely reach;
            // its answer sends nothing (the fixture origin matches no card).
            let parts = args[index + 1].split(separator: ":").map(String.init)
            if let request = cpConfirmIntentRequest(kind: parts[0], origin: "render-fixture",
                                                    autoMode: parts.count > 1 ? parts[1] : ""),
               CpPendingConfirmStore.open(request, on: .widget) != nil {
                CpPendingConfirmStore.reloadWidget(.app)
            }
        } else if args.contains("-devicePicks") {
            presentedSheet = .devicePicks(UUID())
        } else if DemoHouse.isActive {
            handleDemoHouseLaunchArgs(args)
        }
    }

    /// Render harness: the screens the hooks above do not reach, over the demo house only.
    private func handleDemoHouseLaunchArgs(_ args: [String]) {
        if args.contains("-demoChargePoint") {
            presentedSheet = .chargePointPage(nil, UUID())
        } else if args.contains("-demoHomeAssistant") {
            presentedSheet = .homeAssistantPage(UUID())
        } else if args.contains("-demoThermostatDetail"),
                  let destination = DemoHouseThermostat.makeDetailDestination() {
            presentThermostat(destination)
        } else if let picker = DemoHousePicker.requested(in: args) {
            demoPicker = picker
        }
    }
    #endif
}

private struct ThermostatRecoveryReturn {
    let original: ThermostatRouteRequest
    let transitionID = UUID()
}
private enum HearthSheet: Identifiable {
    case reconnect(UUID, returningTo: CarReadingsRequest?)
    case car(CarReadingsRequest)
    case thermostat(ThermostatRouteRequest)
    case thermostatReconnect(ThermostatRecoveryReturn)
    case homeAssistantPage(UUID)
    case chargePointPage(CpSetupRoute?, UUID)
    case chargePointConfirm(CpConfirmRequest, CpConfirmContent, UUID)
    case chargePointDetails(UUID)
    case widgetPage(HomeWidgetKind, UUID)
    case addWidgetGallery(UUID)
    case cardStylePage(HomeWidgetKind?, UUID)
    case morningCommute(UUID)
    case routines(UUID)
    case leaveBy(UUID)
    case travelDays(UUID)
    case safetyAlerts(UUID)
    case goodnight(UUID)
    case devicePicks(UUID)
    case allLights(UUID)
    /// The sheet's kind, for the tap matrix's landing check (`screen.<kind>`).
    var screenID: String { String(id.prefix { $0 != ":" }) }

    var id: String {
        switch self {
        case .reconnect(let id, _): "reconnect:\(id)"
        case .car(let request): "car:\(request.id)"
        case .thermostat(let request): "thermostat:\(request.eventID)"
        case .thermostatReconnect(let returning): "thermostatReconnect:\(returning.transitionID)"
        case .homeAssistantPage(let id): "homeAssistantPage:\(id)"
        case .chargePointPage(_, let id): "chargePointPage:\(id)"
        case .chargePointConfirm(let request, _, let id): "chargePointConfirm:\(request.kind.rawValue):\(id)"
        case .chargePointDetails(let id): "chargePointDetails:\(id)"
        case .widgetPage(let kind, let id): "widgetPage:\(kind.rawValue):\(id)"
        case .addWidgetGallery(let id): "addWidgetGallery:\(id)"
        case .cardStylePage(let kind, let id): "cardStylePage:\(kind?.rawValue ?? "global"):\(id)"
        case .morningCommute(let id): "morningCommute:\(id)"
        case .routines(let id): "routines:\(id)"
        case .leaveBy(let id): "leaveBy:\(id)"
        case .travelDays(let id): "travelDays:\(id)"
        case .safetyAlerts(let id): "safetyAlerts:\(id)"
        case .goodnight(let id): "goodnight:\(id)"
        case .devicePicks(let id): "devicePicks:\(id)"
        case .allLights(let id): "allLights:\(id)"
        }
    }
}

/// Controlled setup transitions never create an authentication coordinator or touch real config.
private struct ControlledSetupScreen: View {
    let title: String
    let onCancel: () -> Void
    let onComplete: () -> Void

    var body: some View {
        Form {
            Section {
                Text(title).font(.headline)
                Text("Controlled data only. This screen does not sign in or change Home Assistant or ChargePoint settings.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button("Complete controlled return", action: onComplete)
                    .frame(minHeight: 44)
            }
        }
        .navigationTitle("Controlled setup")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onCancel).frame(minHeight: 44)
            }
        }
    }
}

#if DEBUG
/// Render harness: `-renderColorScheme light|dark` draws the whole app in that appearance, so the
/// walker captures both without depending on the simulator's system appearance. Without the
/// argument the content is returned untouched, so a screen's own preferred scheme still applies.
private struct RenderColorSchemeOverride: ViewModifier {
    func body(content: Content) -> some View {
        if let scheme = ParityStateScreen.renderColorScheme() {
            content.preferredColorScheme(scheme)
        } else {
            content
        }
    }
}

private enum HomePreviewCase {
    case populated, firstRun
}

private enum Phase3PageCase {
    case haConnected, haNeedsSignIn, cpConnected, cpNotSetUp, cpAlerts
    case cpBrain(String)
    case cpBrainLate(String)
    case connectionsBrain
}

/// DEBUG-only fixture for rendering HomeView states without signing in.
private struct HomePreviewFixture: View {
    let previewCase: HomePreviewCase

    var body: some View {
        HomeView(
            config: fixtureConfig,
            onRoute: { _ in }
        )
    }

    private var fixtureConfig: HaConfig {
        switch previewCase {
        case .populated:
            return HaConfig(
                baseUrl: "https://home.example.com",
                token: "mock-token",
                entityId: "alarm_control_panel.home",
                refreshToken: "mock-refresh-token",
                lockId: "lock.front_door",
                climateId: "climate.thermostat",
                sensorsJson: "[\"sensor.temp\"]"
            )
        case .firstRun:
            return HaConfig(baseUrl: "", token: "", entityId: "")
        }
    }
}

/// DEBUG-only fixture for rendering Phase 3 settings pages with mock data.
private struct Phase3PageFixture: View {
    let pageCase: Phase3PageCase

    var body: some View {
        NavigationStack {
            switch pageCase {
            case .haConnected:
                HomeAssistantPage(config: mockHaConfig, runtime: MockPhase3Runtime()) { _ in }
            case .haNeedsSignIn:
                HomeAssistantPage(config: nil, runtime: MockPhase3Runtime()) { _ in }
            case .cpConnected:
                ChargePointPage(initialRoute: nil, runtime: MockPhase3Runtime())
            case .cpNotSetUp:
                ChargePointPage(initialRoute: nil, runtime: MockPhase3RuntimeNotSetUp())
            case .cpAlerts:
                ChargePointAlertsPage(runtime: MockPhase3Runtime())
            case .cpBrain(let state):
                ChargePointPage(initialRoute: nil, runtime: MockCpBrainRuntime(state: state))
            case .cpBrainLate(let when):
                ChargePointPage(initialRoute: .signin, runtime: MockCpBrainLateRuntime(mode: .init(rawValue: when) ?? .afterProbe))
            case .connectionsBrain:
                CpBrainConnectionsFixture()
            }
        }
    }

    private var mockHaConfig: HaConfig {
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

@MainActor
private final class MockPhase3Runtime: SettingsRuntime {
    func loadHa() -> HaStoreSnapshot? {
        HaStoreSnapshot(
            config: HaConfig(
                baseUrl: "https://home.example.com",
                token: "mock-token",
                entityId: "alarm_control_panel.home",
                refreshToken: "mock-refresh-token",
                lockId: "lock.front_door",
                climateId: "climate.thermostat",
                sensorsJson: "[\"sensor.temp\"]"
            ),
            scope: "mock-scope"
        )
    }

    func saveHaEdit(expectedScope: String?, edit: SettingsHaEdit) throws -> HaConfig? {
        nil
    }

    func discoverHa(config: HaConfig, scope: String?, purpose: SettingsDiscoveryPurpose) async throws -> SettingsDiscovery {
        throw HaError("Mock discovery")
    }

    func loadCp() -> SettingsCpState {
        SettingsCpState(
            session: CpSession(token: "mock-token", userId: 1, email: "user@example.com"),
            location: CpLocation(
                name: "Office Building",
                address: "123 Main St",
                deviceIds: [1, 2],
                bounds: cpBounds(lat: 37.7749, lon: -122.4194),
                label: "Office"
            ),
            auto: true,
            alerts: CpAlertPrefs(offer: true, accepted: true, snoozed: false, second: true)
        )
    }

    func performCpEdit(_ edit: SettingsCpEdit, expected: CpSettingsOrigin?) async throws -> SettingsCpState {
        loadCp()
    }

    func openSetupRoute(_ route: SettingsSetupRoute) -> SettingsSetupDestination {
        .fixture
    }

    func refreshWidgets(kinds: Set<String>) {}
}

@MainActor
private final class MockPhase3RuntimeNotSetUp: SettingsRuntime {
    func loadHa() -> HaStoreSnapshot? { nil }

    func saveHaEdit(expectedScope: String?, edit: SettingsHaEdit) throws -> HaConfig? {
        nil
    }

    func discoverHa(config: HaConfig, scope: String?, purpose: SettingsDiscoveryPurpose) async throws -> SettingsDiscovery {
        throw HaError("Mock discovery")
    }

    func loadCp() -> SettingsCpState {
        SettingsCpState(
            session: CpSession(token: "", userId: 0, email: ""),
            location: nil,
            auto: false,
            alerts: CpAlertPrefs()
        )
    }

    func performCpEdit(_ edit: SettingsCpEdit, expected: CpSettingsOrigin?) async throws -> SettingsCpState {
        loadCp()
    }

    func openSetupRoute(_ route: SettingsSetupRoute) -> SettingsSetupDestination {
        .fixture
    }

    func refreshWidgets(kinds: Set<String>) {}
}
#endif

/// Opens the first link another app accepts: ChargePoint's app, else its App Store page.
@MainActor
func openFirst(_ urls: [URL]) {
    guard let url = urls.first else { return }
    #if DEBUG
    TapMatrixSeams.noteOpened(url, via: "openFirst")
    #endif
    UIApplication.shared.open(url, options: [:]) { opened in
        if !opened { Task { @MainActor in openFirst(Array(urls.dropFirst())) } }
    }
}
