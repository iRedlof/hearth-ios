import AppIntents
import HearthKit

/// Setpoint and Resume remain bound to the account and device displayed by the widget.
struct ClimateSetpointIntent: AppIntent {
    static var title: LocalizedStringResource { "Adjust thermostat" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Thermostat") var entityID: String
    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Resume button") var resumeID: String
    @Parameter(title: "Control revision") var revision: String
    @Parameter(title: "Selection revision") var selectionRevision: String
    @Parameter(title: "Observed mode") var expectedMode: String
    init() { action = ""; entityID = ""; scope = ""; resumeID = ""; revision = ""; selectionRevision = ""; expectedMode = "" }
    init(_ action: String, entityID: String, scope: String, revision: String, resumeID: String = "",
         selectionRevision: String = "", expectedMode: String = "") {
        self.action = action; self.entityID = entityID; self.scope = scope; self.resumeID = resumeID
        self.revision = revision
        self.selectionRevision = selectionRevision; self.expectedMode = expectedMode
    }
    /// A − / + key bound to the drawn snapshot ("heatUp", "rangeDown", … from `CompactThermostatModel`).
    init(action: String, snapshot: ThermostatSnapshot) {
        self.init(action, entityID: snapshot.entityID, scope: snapshot.requestScope, revision: snapshot.climateRevision,
            selectionRevision: snapshot.intentSelectionRevision, expectedMode: snapshot.intentObservedMode)
    }
    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: "com.rohit.hearth.thermostat") { try await change() }
    }

    private func change() async throws -> some IntentResult {
        // The key's action word ("heatUp", "resume"), never the thermostat's name.
        try await CpPhoneLog.timed("thermostat \(action)", surface: CpPhoneLog.here) {
            try await ClimateActionRuntime.perform(scope: scope, entityID: entityID, revision: revision,
                resumeID: resumeID, action: action, selectionRevision: selectionRevision,
                expectedMode: expectedMode.isEmpty ? nil : expectedMode)
        }
        return .result()
    }
}

/// Try again after a temperature change that wasn't done (QA-469): the same temperature once more, and nothing when
/// the thermostat already has it or was changed since. The drawn revision makes a second tap on the same card send nothing.
struct ClimateRetryIntent: AppIntent {
    static var title: LocalizedStringResource { "Try the temperature again" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    @Parameter(title: "Failed change") var operationID: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Thermostat") var entityID: String
    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Control revision") var revision: String
    @Parameter(title: "Selection revision") var selectionRevision: String
    @Parameter(title: "Observed mode") var expectedMode: String
    init() { operationID = ""; action = ""; entityID = ""; scope = ""; revision = ""; selectionRevision = ""; expectedMode = "" }
    init(operationID: String, action: String, snapshot: ThermostatSnapshot) {
        self.operationID = operationID; self.action = action
        entityID = snapshot.entityID; scope = snapshot.requestScope; revision = snapshot.climateRevision
        selectionRevision = snapshot.intentSelectionRevision; expectedMode = snapshot.intentObservedMode
    }
    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: "com.rohit.hearth.thermostat") { try await change() }
    }

    private func change() async throws -> some IntentResult {
        // Before anything else, also when this tap sends nothing: Fan or Mode comes back in this place, and the next
        // quick tap would open it. A double tap ends here.
        guard !operationID.isEmpty, try HaConfigStore.store?.climateKeyTapped(expectedScope: scope) == true else { return .result() }
        try await CpPhoneLog.timed("thermostat retry \(action)", surface: CpPhoneLog.here) {
            try await ClimateActionRuntime.perform(scope: scope, entityID: entityID, revision: revision,
                resumeID: "", action: action, retryOf: operationID, selectionRevision: selectionRevision,
                expectedMode: expectedMode.isEmpty ? nil : expectedMode)
        }
        return .result()
    }
}

/// A compact widget mode key: one tap sets that `hvac_mode` directly, through the same journal,
/// live read and capability check as the picker. No optimistic flip; the widget redraws from HA.
struct ClimateModeIntent: AppIntent {
    static var title: LocalizedStringResource { "Set thermostat mode" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    @Parameter(title: "Thermostat") var entityID: String
    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Control revision") var revision: String
    @Parameter(title: "Selection revision") var selectionRevision: String
    @Parameter(title: "Observed mode") var expectedMode: String
    @Parameter(title: "Mode") var hvacMode: String
    init() { entityID = ""; scope = ""; revision = ""; selectionRevision = ""; expectedMode = ""; hvacMode = "" }
    init(snapshot: ThermostatSnapshot, hvacMode: String) {
        entityID = snapshot.entityID; scope = snapshot.requestScope; revision = snapshot.climateRevision
        selectionRevision = snapshot.intentSelectionRevision; expectedMode = snapshot.intentObservedMode
        self.hvacMode = hvacMode
    }
    func perform() async throws -> some IntentResult {
        try await WidgetChange.perform(kind: "com.rohit.hearth.thermostat") { try await change() }
    }

    private func change() async throws -> some IntentResult {
        // Only the widget's keys (Heat · Cool · Auto · Off); HA's schedule `auto` never gets one.
        guard CLIMATE_MODES.contains(where: { $0.mode == hvacMode }) else { return .result() }
        try await CpPhoneLog.timed("thermostat mode \(hvacMode)", surface: CpPhoneLog.here) {
            try await ClimateActionRuntime.perform(scope: scope, entityID: entityID, revision: revision,
                resumeID: "", action: "mode", option: hvacMode, selectionRevision: selectionRevision,
                expectedMode: expectedMode.isEmpty ? nil : expectedMode)
        }
        return .result()
    }
}

/// Mode/Fan opens actual choices instead of changing mode on the initial tap.
struct ClimatePickerIntent: AppIntent {
    static var title: LocalizedStringResource { "Choose thermostat option" }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "Kind") var kind: String
    @Parameter(title: "Thermostat") var entityID: String
    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Control revision") var revision: String
    @Parameter(title: "Selection revision") var selectionRevision: String
    @Parameter(title: "Observed mode") var expectedMode: String
    init() { kind = ""; entityID = ""; scope = ""; revision = ""; selectionRevision = ""; expectedMode = "" }
    init(_ kind: String, entityID: String, scope: String, revision: String,
         selectionRevision: String = "", expectedMode: String = "") {
        self.kind = kind; self.entityID = entityID; self.scope = scope; self.revision = revision
        self.selectionRevision = selectionRevision; self.expectedMode = expectedMode
    }
    @MainActor func perform() async throws -> some IntentResult {
        guard !revision.isEmpty, ["mode", "fan"].contains(kind), let context = HaConfigStore.context(),
              let config = context.config, let selection = ThermostatSelectionOrigin(context),
              selectionRevision.isEmpty || selectionRevision == selection.selectionRevision else { return .result() }
        let presentation = ClimateGate.shared.reservePresentation()
        let authorized: @Sendable () -> Bool = {
            presentation.lifetime.isActive() && ClimateActionRuntime.current(scope: scope, entityID: entityID, revision: revision,
                config: config, selectionRevision: selection.selectionRevision)
        }
        guard authorized(), let state = try await ClimateActionRuntime.read(config, isAuthorized: authorized),
              authorized(), ClimateGate.shared.presentationCurrent(presentation.id) else { return .result() }
        let options = climateOptions(state, kind: kind)
        let current = kind == "fan" ? state.fanMode : state.mode
        guard options.contains(where: { $0 != current }) else { return .result() }
        ClimateGate.shared.present(kind: kind, options: options, current: current,
            scope: scope, entityID: entityID, revision: revision,
            selectionRevision: selection.selectionRevision,
            expectedMode: expectedMode.isEmpty ? state.mode : expectedMode, presentationID: presentation.id)
        return .result()
    }
}
