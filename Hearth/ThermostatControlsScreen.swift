import SwiftUI
import HearthKit

/// Full controls are bound to the immutable opening, with fresh journal authority for each action.
struct ThermostatControlsScreen: View {
    @ObservedObject var model: ThermostatControlsModel
    let onClose: () -> Void
    let onSettings: () -> Void
    let onReconnect: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var signal = RefreshSignal.shared

    var body: some View {
        NavigationStack {
            // The widget's name, and one "Last check" line, as Android's readings page.
            HearthPage(widgetDisplayName(custom: WidgetNameStore.name(for: .thermostat), kindDefault: "Thermostat"),
                       subtitle: model.session.map(savedReading)) {
                if let session = model.session {
                    if let message = recovery(session) {
                        HearthBanner(icon: "info.circle.fill", title: message)
                    }
                    if let error = model.error {
                        HearthGroup { HearthTextRow(error) }
                    }
                    targets(session.shownEnvelope, origin: session.controlOrigin)
                    if let origin = session.controlOrigin { controls(session.shownEnvelope, origin: origin) }
                    if session.status == .current {
                        VStack(spacing: HearthMetrics.labelSpacing) {
                            Button { model.refresh() } label: {
                                Label(model.checking ? "Checking Home Assistant…" : "Refresh", systemImage: "arrow.clockwise")
                                    .frame(maxWidth: .infinity)
                            }
                            .hearthInk()
                            .disabled(model.checking || session.shownEnvelope.evidence.operation?.pending == true)
                            .padding(.horizontal, HearthMetrics.groupInset)
                            HearthFootnote("Refresh checks Home Assistant. Opening this screen uses saved readings.")
                        }
                    }
                    if session.shownEnvelope.presentation.recovery == .authentication {
                        Button("Sign in again", action: onReconnect).hearthInk()
                    }
                    readings(session.shownEnvelope.presentation)
                } else {
                    HearthGroup { HearthTextRow(model.explanation ?? "Opening saved readings…") }
                }
                Button("Open Settings", action: onSettings)
                    .hearthInk()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, HearthMetrics.groupInset)
            }
            .hearthCloseButton(action: onClose)
            .confirmationDialog(model.picker?.title ?? "", isPresented: Binding(
                get: { model.picker != nil }, set: { if !$0 { model.dismissPicker() } }
            ), titleVisibility: .visible, presenting: model.picker) { pick in
                ForEach(pick.options, id: \.self) { option in
                    Button(option.replacingOccurrences(of: "_", with: " ").capitalized) { model.select(pick, option: option) }
                        .frame(minHeight: 44)
                }
                Button("Cancel", role: .cancel) { model.dismissPicker() }.frame(minHeight: 44)
            }
        }
        .task { model.open() }
        .onChange(of: scenePhase) { if scenePhase == .active { model.revalidate() } }
        .onChange(of: signal.tick) { model.revalidate() }
        .onDisappear { model.close() }
    }

    /// Under the title: when the readings on this page were saved.
    private func savedReading(_ session: ThermostatRouteSession) -> String {
        guard let date = thermostatSavedObservation(session.shownEnvelope.presentation) else { return "No saved reading" }
        return readingsLastCheckLine(date)
    }

    private func recovery(_ session: ThermostatRouteSession) -> String? {
        switch session.status {
        case .expired: return "These saved readings have expired. Open Live and use Refresh."
        case .selectionChanged: return "The selected thermostat or sensors changed. These readings remain read-only."
        case .sharedStoreUnavailable: return "Shared storage is unavailable. These are the saved readings; controls are unavailable."
        case .unavailable: return "These saved readings are unavailable."
        case .current: break
        }
        switch session.shownEnvelope.presentation.recovery {
        case .setup: return "Choose a thermostat in Settings."
        case .authentication: return "Sign in again to check this thermostat."
        case .readFailed: return session.shownEnvelope.snapshot.error ?? "Couldn't check Home Assistant."
        case .readingsNotSaved: return "Couldn't save these readings. Refresh to retry."
        case .operationNotSaved: return "Couldn't save the update. Refresh to check your thermostat."
        case .sharedStoreUnavailable: return "Shared storage is unavailable."
        case .selectionChanged: return "Details changed. These readings are read-only."
        case .none: break
        }
        if case .pending = session.shownEnvelope.presentation.operation { return "Update pending. Refresh is unavailable while the update is pending." }
        if case .failed(let operation) = session.shownEnvelope.presentation.operation { return operation.error }
        return nil
    }
    @ViewBuilder private func targets(_ envelope: ThermostatLiveEnvelope, origin: ClimateControlOrigin?) -> some View {
        let facts = thermostatTargetFacts(envelope.presentation)
        let snap = envelope.snapshot
        if !facts.isEmpty {
            HearthGroup("Set to", dividerInset: HearthMetrics.rowSidePadding) {
                ForEach(facts, id: \.kind) { fact in
                    target(fact, origin: origin,
                        canDown: fact.kind == .heat ? snap.canAdjustHeatDown : fact.kind == .cool ? snap.canAdjustCoolDown : false,
                        canUp: fact.kind == .heat ? snap.canAdjustHeatUp : fact.kind == .cool ? snap.canAdjustCoolUp : false)
                }
            }
        }
    }
    @ViewBuilder private func controls(_ envelope: ThermostatLiveEnvelope, origin: ClimateControlOrigin) -> some View {
        let snap = envelope.snapshot
        if snap.canPickMode || snap.canPickFan || snap.canResume {
            HearthGroup("Controls") {
                if snap.canPickMode {
                    Button { model.choose(kind: "mode") } label: {
                        HearthRow(icon: "thermometer.medium", hue: .orange, title: "Mode",
                                  subtitle: (envelope.presentation.state?.mode ?? snap.mode).capitalized) { HearthChevron() }
                    }.buttonStyle(.plain)
                }
                if snap.canPickFan {
                    Button { model.choose(kind: "fan") } label: {
                        HearthRow(icon: "fan", hue: .blue, title: "Fan",
                                  subtitle: (envelope.presentation.state?.fanMode ?? "Choose").capitalized) { HearthChevron() }
                    }.buttonStyle(.plain)
                }
                if snap.canResume {
                    Button { model.act("resume", origin: origin) } label: {
                        HearthRow(icon: "play", hue: .green, title: "Resume")
                    }.buttonStyle(.plain)
                }
            }.disabled(model.checking)
        }
    }
    private func target(_ fact: ThermostatTargetFact, origin: ClimateControlOrigin?,
                        canDown: Bool, canUp: Bool) -> some View {
        HStack(spacing: HearthMetrics.smallPadding) {
            targetValue(fact)
            if let origin, canDown || canUp {
                Button("Lower") { model.act(fact.kind == .heat ? "heatDown" : "coolDown", origin: origin) }
                    .disabled(!canDown)
                Button("Raise") { model.act(fact.kind == .heat ? "heatUp" : "coolUp", origin: origin) }
                    .disabled(!canUp)
            }
        }
        .hearthInline()
        .disabled(model.checking)
        .padding(.trailing, HearthMetrics.rowSidePadding)
    }
    private func targetValue(_ fact: ThermostatTargetFact) -> some View {
        HearthValueRow(fact.kind.title, value: fact.valueText(),
                       note: fact.reportedUnit == nil ? "Unit not reported" : nil)
    }
    @ViewBuilder private func readings(_ presentation: ThermostatPresentation) -> some View {
        let otherTargets = thermostatOtherReportedTargets(presentation)
        HearthGroup("Readings", dividerInset: HearthMetrics.rowSidePadding) {
            facet(presentation.room, pageCheck: thermostatSavedObservation(presentation))
            if let humidity = presentation.humidity {
                HearthValueRow("Humidity", value: "\(humidity.formatted())%")
            }
            if let state = presentation.state {
                HearthValueRow("Mode", value: state.mode.capitalized)
                HearthValueRow("Now", value: (state.action ?? "Not reported").capitalized)
                if let fan = state.fanMode { HearthValueRow("Fan", value: fan.capitalized) }
            }
            ForEach(presentation.sensors, id: \.entityID) { facet($0, pageCheck: thermostatSavedObservation(presentation)) }
        }
        if !otherTargets.isEmpty {
            VStack(spacing: HearthMetrics.labelSpacing) {
                HearthGroup("Other reported targets", dividerInset: HearthMetrics.rowSidePadding) {
                    ForEach(otherTargets, id: \.kind) { targetValue($0) }
                }
                HearthFootnote("Read only")
            }
        }
        if !presentation.unfetchedSensorIDs.isEmpty {
            HearthFootnote("Not fetched · \(presentation.unfetchedSensorIDs.joined(separator: ", ")). Only the first three selected sensors are checked.")
        }
    }
    /// Label and value on one line; Last known / checked / changed folded into one dim line, the
    /// check time left out when it is the page's own "Last check" (Android's readings page).
    private func facet(_ reading: ThermostatReadingFacet, pageCheck: Date?) -> some View {
        let note = readingNoteLine(state: availability(reading.availability),
                                   unitMissing: reading.reportedUnit == nil,
                                   checkedAt: reading.failure?.checkedAt ?? reading.checkedAt,
                                   changedAt: reading.lastChanged, pageCheck: pageCheck,
                                   failure: reading.failure?.message, now: Date())
        return HearthValueRow(reading.name, value: value(reading), note: note)
    }
    private func value(_ reading: ThermostatReadingFacet) -> String {
        switch reading.value {
        case .number(let number): number.formatted() + (reading.reportedUnit.map { " \($0)" } ?? "")
        case .text(let text): text + (reading.reportedUnit.map { " \($0)" } ?? "")
        case nil: "—"
        }
    }
    /// Nothing for a current reading (the page's Last check says when).
    private func availability(_ availability: ThermostatReadingAvailability) -> String? {
        switch availability {
        case .current: nil
        case .lastKnown: "Last known"
        case .unavailable: "Unavailable"
        case .noReading: "No reading"
        }
    }
}
