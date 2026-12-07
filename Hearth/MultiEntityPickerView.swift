import SwiftUI
import HearthKit

/// Multi-select entity picker. Saved order and missing IDs survive another toggle.
@MainActor
struct MultiEntityPickerView: View {
    let config: HaConfig
    let domains: [String]
    let title: String
    let runtime: any SettingsRuntime
    let onChange: ([String]) throws -> Void
    let doorsOnly: Bool
    let limit: Int?
    private let requestScope: String?

    @State private var selected: Set<String>
    @State private var selectedOrder: [String]
    @State private var entities: [HaEntity] = []
    @State private var phase: Phase = .loading
    @State private var limitBlocked = false
    @State private var saveError: String?
    #if DEBUG
    /// Render harness: `-demoPickerSearch <text>` opens the picker with a search already typed.
    @State private var search = DemoHouse.pickerSearchSeed
    #else
    @State private var search = ""
    #endif

    private enum Phase: Equatable { case loading, loaded, failed(String) }

    init(config: HaConfig, domains: [String], title: String, selected: [String],
         doorsOnly: Bool = false, limit: Int? = nil,
         runtime: any SettingsRuntime = LiveSettingsRuntime.shared,
         onChange: @escaping ([String]) throws -> Void) {
        self.config = config; self.domains = domains; self.title = title; self.onChange = onChange
        self.doorsOnly = doorsOnly
        self.limit = limit
        self.runtime = runtime
        let current = runtime.loadHa()
        requestScope = haSameConnection(current?.config, config) ? current?.scope : nil
        _selected = State(initialValue: Set(selected))
        _selectedOrder = State(initialValue: preserveSelectionOrder(selected, selected: Set(selected), available: []))
    }

    var body: some View {
        HearthPage(title) {
            HearthSearchField(text: $search)
            VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
                HearthSectionLabel(selectionCount)
                    .accessibilityIdentifier("settings.picker.count")
                if let limit, selected.count >= limit {
                    HearthFootnote("Remove a selected item before adding another. Existing selections stay until you remove them.")
                } else if limitBlocked {
                    HearthFootnote("Remove a selected item before adding another.")
                }
                switch phase {
                case .loading:
                    HearthLoadingGroup()
                case .failed(let message):
                    HearthFailureGroup(message) { Task { await load() } }
                case .loaded:
                    let shown = entitiesMatching(entities, query: search)
                    if entities.isEmpty {
                        HearthGroup { HearthTextRow("Nothing to pick from in Home Assistant") }
                    } else if shown.isEmpty {
                        HearthGroup { HearthTextRow("Nothing matches “\(search)”") }
                    } else if doorsOnly {
                        doorGroups(shown)
                    } else {
                        // Names two offered entities share: those rows show the id to tell them apart.
                        let ambiguous = ambiguousEntityNames(entities)
                        HearthLazyGroup(shown, id: \.id) { row($0, ambiguous: ambiguous) }
                    }
                }
            }
            if !missingSelections.isEmpty {
                HearthLazyGroup(missingSelections, id: \.self,
                                label: phase == .loaded ? "Not currently found" : "Saved selections") { id in
                    // Never the raw id: the name last seen, else one read from the id.
                    row(HaEntity(id: id, name: PickerNameCache.displayName(id)),
                        subtitle: phase == .loaded ? PickerText.notFound : nil)
                }
            }
        }
        .task { await load() }
        .alert("Couldn't save settings", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "") }
    }

    /// Doors: the picked ones first (in saved order) under the count, then "Add more".
    @ViewBuilder
    private func doorGroups(_ shown: [HaEntity]) -> some View {
        let ambiguous = ambiguousEntityNames(entities)
        let picked = selectedOrder.compactMap { id in shown.first { $0.id == id } }
        let rest = shown.filter { !selected.contains($0.id) }
        if !picked.isEmpty {
            HearthLazyGroup(picked, id: \.id) { row($0, ambiguous: ambiguous) }
        }
        if !rest.isEmpty {
            HearthLazyGroup(rest, id: \.id, label: PickerText.addMore) { row($0, ambiguous: ambiguous) }
        }
    }

    /// A door's row says its state ("Shut", "Locked"), with the id only where two share a name.
    private func rowSubtitle(_ e: HaEntity, ambiguous: Set<String>) -> String? {
        let idLine = entityPickerSubtitle(e, ambiguous: ambiguous, query: search)
        guard doorsOnly, let state = doorPickerStateWord(entityID: e.id, state: e.state) else { return idLine }
        return [state, idLine].compactMap { $0 }.joined(separator: HomeRowText.separator)
    }

    private func row(_ e: HaEntity, ambiguous: Set<String> = [], subtitle: String? = nil) -> some View {
        Button {
            guard settingsDiscoveryCurrent(config: config, scope: requestScope, current: runtime.loadHa()) else {
                phase = .failed("Your account changed. Reopen Settings to continue.")
                return
            }
            let edit = selectionAfterToggle(selectedOrder, id: e.id, available: entities.map(\.id), limit: limit)
            limitBlocked = edit.blockedByLimit
            guard !edit.blockedByLimit else { return }
            do {
                try onChange(edit.ids)
                selectedOrder = edit.ids
                selected = Set(edit.ids)
            } catch { saveError = friendlyError(error) }
        } label: {
            HearthChoiceRow(e.name, subtitle: subtitle ?? rowSubtitle(e, ambiguous: ambiguous),
                            selected: selected.contains(e.id))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.picker.\(e.id)")
        .accessibilityValue(selected.contains(e.id) ? "Selected" : "Not selected")
    }

    private var selectionCount: String {
        guard let limit else { return "\(selected.count) selected" }
        return selected.count > limit ? "\(selected.count) selected · Limit \(limit)" :
            "\(selected.count) of \(limit) selected"
    }

    private var missingSelections: [String] {
        selectedOrder.filter { id in
            selected.contains(id) && (phase != .loaded || !entities.contains { $0.id == id })
        }
    }

    private func load() async {
        phase = .loading
        do {
            let discovery = try await runtime.discoverHa(config: config, scope: requestScope,
                purpose: .entities(domains, doorsOnly: doorsOnly))
            guard let completed = runtime.loadHa(), completed.scope == requestScope,
                  let currentConfig = completed.config, haSameConnection(currentConfig, config) else {
                throw HaError("Your account changed. Reopen Settings to continue.")
            }
            guard let data = discovery.statesJSON.data(using: .utf8),
                  let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw HaError("Unexpected entity list")
            }
            let eligible = doorsOnly ? rows.filter {
                guard let data = try? JSONSerialization.data(withJSONObject: $0),
                      let value = String(data: data, encoding: .utf8) else { return false }
                return isDoorEligible(value)
            } : rows
            let filtered = String(data: try JSONSerialization.data(withJSONObject: eligible), encoding: .utf8) ?? "[]"
            entities = entitiesInDomains(parseEntities(filtered), domains)
            PickerNameCache.remember(entities)
            if doorsOnly {
                selectedOrder = currentConfig.doorIds
                selected = Set(selectedOrder)
            }
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            NSLog("[Picker] \(title) list failed: \(error)")
            phase = .failed(pickerFailureText(error))
        }
    }
}
