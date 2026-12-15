import SwiftUI
import HearthKit

/// A reusable Home Assistant entity picker: loads `GET /api/states`, filters to one domain,
/// and reports the chosen entity id back (`""` = None). This is the iOS equivalent of the
/// Android settings entity pickers (alarm panel, lock, climate, …).
///
/// Lives in the app target: it performs a network call and presents navigation UI; the widget
/// extension never configures entities, it only reads the saved `HaConfig`.
@MainActor
struct EntityPickerView: View {
    let config: HaConfig
    let domain: String
    let title: String
    let allowNone: Bool
    let selected: String
    /// Offer only covers that can be the garage (garage / gate), not every blind and shade.
    let garagesOnly: Bool
    /// Choices offered above None and the entities (the Outside weather's "Automatic").
    let leadingChoices: [HaEntity]
    let runtime: any SettingsRuntime
    let onPick: (HaEntity) throws -> Void
    private let requestScope: String?

    @Environment(\.dismiss) private var dismiss
    @State private var entities: [HaEntity] = []
    @State private var phase: Phase = .loading
    @State private var saveError: String?
    #if DEBUG
    /// Render harness: `-demoPickerSearch <text>` opens the picker with a search already typed.
    @State private var search = DemoHouse.pickerSearchSeed
    #else
    @State private var search = ""
    #endif

    private enum Phase: Equatable { case loading, loaded, failed(String) }

    init(config: HaConfig, domain: String, title: String, allowNone: Bool,
         selected: String, garagesOnly: Bool = false, leadingChoices: [HaEntity] = [],
         runtime: any SettingsRuntime = LiveSettingsRuntime.shared,
         onPick: @escaping (HaEntity) throws -> Void) {
        self.config = config; self.domain = domain; self.title = title
        self.allowNone = allowNone; self.selected = selected; self.onPick = onPick
        self.garagesOnly = garagesOnly
        self.leadingChoices = leadingChoices
        self.runtime = runtime
        let current = runtime.loadHa()
        requestScope = haSameConnection(current?.config, config) ? current?.scope : nil
    }

    var body: some View {
        HearthPage(title) {
            HearthSearchField(text: $search)
            switch phase {
            case .loading:
                HearthLoadingGroup()
            case .failed(let message):
                HearthFailureGroup(message) { Task { await load() } }
            case .loaded:
                let shown = entitiesMatching(entities, query: search)
                let offersNone = allowNone && search.trimmingCharacters(in: .whitespaces).isEmpty
                let choices = (offersNone ? leadingChoices + [HaEntity(id: "", name: "None")] : []) + shown
                // Names two offered entities share: those rows show the entity id to tell them apart.
                let ambiguous = ambiguousEntityNames(entities)
                if !choices.isEmpty {
                    HearthLazyGroup(choices, id: \.id) { row($0, ambiguous: ambiguous) }
                }
                if entities.isEmpty {
                    HearthGroup { HearthTextRow("No \(title.lowercased()) found in Home Assistant") }
                } else if shown.isEmpty {
                    HearthGroup { HearthTextRow("Nothing matches “\(search)”") }
                }
            }
        }
        .task { await load() }
        .alert("Couldn't save settings", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "") }
    }

    private func row(_ entity: HaEntity, ambiguous: Set<String>) -> some View {
        let (id, name) = (entity.id, entity.name)
        return Button {
            guard settingsDiscoveryCurrent(config: config, scope: requestScope, current: runtime.loadHa()) else {
                phase = .failed("Your account changed. Reopen Settings to continue.")
                return
            }
            do {
                try onPick(HaEntity(id: id, name: name))
                dismiss()
            } catch { saveError = friendlyError(error) }
        } label: {
            HearthChoiceRow(name, subtitle: entityPickerSubtitle(entity, ambiguous: ambiguous, query: search),
                            selected: id == selected)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.picker.\(id.isEmpty ? "none" : id)")
        .accessibilityValue(id == selected ? "Selected" : "Not selected")
    }

    private func load() async {
        phase = .loading
        do {
            let discovery = try await runtime.discoverHa(config: config, scope: requestScope,
                                                         purpose: .entity(domain))
            entities = entitiesInDomain(garagesOnly ? garageDoorEntities(discovery.statesJSON) : discovery.entities, domain)
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            NSLog("[Picker] \(title) list failed: \(error)")
            phase = .failed(pickerFailureText(error))
        }
    }
}
