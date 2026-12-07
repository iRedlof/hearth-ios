import SwiftUI
import os
import HearthKit

/// The devices the confirm after sign-in left for later (Get started shows them until chosen).
enum FirstRunStore {
    private static let devicesKey = "firstRun.devicesToChoose"

    static var devicesToChoose: [HaPickSlot] {
        get { (UserDefaults.standard.stringArray(forKey: devicesKey) ?? []).compactMap(HaPickSlot.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue.map(\.rawValue), forKey: devicesKey) }
    }
}

/// Right after sign-in: what Hearth could pick by itself is saved at once, and this says so; where
/// Home Assistant has several, a short confirm with the best guess already ticked. Skipping keeps
/// the sure picks and leaves the rest on the Get started card. Nothing here shows an entity id.
@MainActor
final class DevicePicksModel: ObservableObject {
    enum Phase: Equatable { case loading, ready, nothingFound, failed }

    struct Picked: Identifiable, Equatable {
        let slot: HaPickSlot
        let names: String
        var id: HaPickSlot { slot }
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var picked: [Picked] = []
    @Published private(set) var toConfirm: [HaPickProposal] = []
    @Published var selection: [HaPickSlot: [String]] = [:]

    private let runtime: any SettingsRuntime
    private var scope: String?
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "DevicePicks")
    private static let widgetKinds: Set<String> = [HomeWidgetKind.alarm.widgetKitKind, HomeWidgetKind.thermostat.widgetKitKind]

    init(runtime: any SettingsRuntime) { self.runtime = runtime }

    func load() async {
        phase = .loading
        guard let snapshot = runtime.loadHa(), let config = snapshot.config, config.hasAuth else {
            phase = .failed; return
        }
        scope = snapshot.scope
        do {
            let discovery = try await runtime.discoverHa(config: config, scope: snapshot.scope, purpose: .names)
            let found = HaAutoPick.proposals(config: config, statesJSON: discovery.statesJSON)
            let sure = found.filter(\.isSure)
            if !sure.isEmpty, !save(HaAutoPick.surePicks(sure), names: Self.names(sure)) {
                phase = .failed; return
            }
            picked = sure.map { Picked(slot: $0.slot, names: $0.names(of: $0.guess)) }
            toConfirm = found.filter { !$0.isSure }
            selection = Dictionary(uniqueKeysWithValues: toConfirm.map { ($0.slot, $0.guess) })
            FirstRunStore.devicesToChoose = toConfirm.map(\.slot)
            phase = found.isEmpty ? .nothingFound : .ready
        } catch {
            Self.logger.error("Device discovery after sign-in failed: \(friendlyError(error), privacy: .public)")
            phase = .failed
        }
    }

    /// Saves the confirmed choices. False when the save failed (said on the sheet).
    func confirm() -> Bool {
        guard !toConfirm.isEmpty else { return true }
        guard save(selection, names: Self.names(toConfirm)) else { return false }
        FirstRunStore.devicesToChoose = []
        return true
    }

    func isSelected(_ slot: HaPickSlot, _ id: String) -> Bool { selection[slot]?.contains(id) == true }

    func toggle(_ slot: HaPickSlot, _ id: String) {
        var ids = selection[slot] ?? []
        if !slot.isMultiple {
            ids = [id].filter { !$0.isEmpty }
        } else if let index = ids.firstIndex(of: id) {
            ids.remove(at: index)
        } else if ids.count < HaAutoPick.sensorLimit {
            ids.append(id)
        }
        selection[slot] = ids
    }

    private func save(_ picks: [HaPickSlot: [String]], names: [String: String]) -> Bool {
        do {
            _ = try runtime.saveHaEdit(expectedScope: scope, edit: .fields { stored in
                stored = HaAutoPick.applying(picks, to: stored, names: names)
            })
            runtime.refreshWidgets(kinds: Self.widgetKinds)
            return true
        } catch {
            Self.logger.error("Saving picked devices failed: \(friendlyError(error), privacy: .public)")
            return false
        }
    }

    private static func names(_ proposals: [HaPickProposal]) -> [String: String] {
        var out: [String: String] = [:]
        for entity in proposals.flatMap(\.candidates) { out[entity.id] = entity.name }
        return out
    }
}

struct DevicePicksSheet: View {
    @StateObject private var model: DevicePicksModel
    let onDone: () -> Void
    @State private var saveFailed = false

    init(runtime: any SettingsRuntime, onDone: @escaping () -> Void) {
        _model = StateObject(wrappedValue: DevicePicksModel(runtime: runtime))
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            HearthPage(title, subtitle: subtitle) {
                content
            }
            .hearthCloseButton(model.toConfirm.isEmpty ? "Done" : "Skip") { onDone() }
        }
        .task { await model.load() }
    }

    private var title: String {
        switch model.phase {
        case .loading, .ready: "Your home"
        case .nothingFound: "Nothing to pick"
        case .failed: "Couldn't look just now"
        }
    }

    private var subtitle: String? {
        switch model.phase {
        case .loading: "Looking at what's in Home Assistant…"
        case .ready: model.toConfirm.isEmpty ? "Hearth set these up from Home Assistant"
            : "Hearth set up what it could. Check the rest"
        case .nothingFound: "Home Assistant has no alarm, lock, garage door or thermostat yet"
        case .failed: "Your devices can still be picked on each widget's page"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            HearthLoadingGroup("Looking…")
        case .ready:
            if !model.picked.isEmpty { pickedGroup }
            ForEach(model.toConfirm) { proposal in confirmGroup(proposal) }
            HearthFootnote(changeLater, icon: "info.circle")
            if saveFailed { HearthGroup { HearthTextRow("Couldn't save that. Try again.", tone: .critical) } }
            Button(model.toConfirm.isEmpty ? "Done" : "Use these") {
                if model.confirm() { onDone() } else { saveFailed = true }
            }
            .hearthInk()
        case .nothingFound:
            HearthFootnote("When you add one in Home Assistant, pick it on the Alarm or Thermostat widget's page. "
                           + "Your car and lights show up by themselves.", icon: "info.circle")
            Button("Done") { onDone() }.hearthInk()
        case .failed:
            HearthFootnote("Check this phone is online, then try again.", icon: "wifi.exclamationmark")
            Button("Try again") { Task { await model.load() } }.hearthInk()
        }
    }

    private var pickedGroup: some View {
        HearthGroup("Picked for you") {
            ForEach(model.picked) { item in
                HearthRow(icon: Self.icon(item.slot), hue: Self.hue(item.slot), title: item.slot.title,
                          subtitle: item.names) {
                    Image(systemName: "checkmark")
                        .font(HearthFont.callout.font.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityLabel("Picked")
                }
            }
        }
    }

    private func confirmGroup(_ proposal: HaPickProposal) -> some View {
        let slot = proposal.slot
        let label = slot.isMultiple ? "\(slot.title) · up to \(HaAutoPick.sensorLimit)"
            : "\(slot.title) · \(proposal.candidates.count) found"
        return HearthGroup(label) {
            ForEach(proposal.candidates) { entity in
                Button { model.toggle(slot, entity.id) } label: {
                    HearthChoiceRow(entity.name, selected: model.isSelected(slot, entity.id))
                }
                .buttonStyle(.plain)
            }
            if slot.allowsNone {
                Button { model.toggle(slot, "") } label: {
                    HearthChoiceRow("None", selected: model.selection[slot]?.isEmpty ?? true)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var changeLater: String {
        let slots = model.picked.map(\.slot) + model.toConfirm.map(\.slot)
        var widgets: [String] = []
        for slot in slots where !widgets.contains(slot.widgetName) { widgets.append(slot.widgetName) }
        return "Change any of these later: Home → Your widgets → \(widgets.joined(separator: " or "))."
    }

    private static func icon(_ slot: HaPickSlot) -> String {
        switch slot {
        case .alarm: "shield.fill"
        case .frontDoor: "door.left.hand.closed"
        case .garage: "door.garage.closed"
        case .thermostat: "thermometer"
        case .roomSensors: "thermometer.medium"
        }
    }

    private static func hue(_ slot: HaPickSlot) -> TileHue {
        switch slot {
        case .alarm: .blue
        case .frontDoor: .green
        case .garage: .neutral
        case .thermostat, .roomSensors: .orange
        }
    }
}
