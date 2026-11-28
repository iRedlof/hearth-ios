import SwiftUI
import MapKit
import WidgetKit
import HearthKit

/// A query captures Settings ownership before geocoding; its results retain that owner through picking.
struct CpLocationSearchView: View {
    let expected: CpSettingsOrigin?
    var onPicked: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [CpLocation] = []
    @State private var owner: CpDiscoveryOwner?
    @State private var phase: Phase = .idle
    private enum Phase: Equatable { case idle, searching, failed(String) }

    init(expected: CpSettingsOrigin? = nil, onPicked: @escaping () -> Void) {
        self.expected = expected ?? (try? CpSessionStore.context().settingsOrigin)
        self.onPicked = onPicked
    }

    var body: some View {
        HearthPage("Pick your place", subtitle: "Where you charge") {
            HStack(spacing: HearthMetrics.smallPadding) {
                HearthSearchField(text: $query, prompt: "Address, building or ZIP", capitalizesWords: true)
                    .padding(.horizontal, -HearthMetrics.groupInset)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }
                    .hearthInk()
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || expected == nil)
            }
            .padding(.horizontal, HearthMetrics.groupInset)
            switch phase {
            case .searching:
                HearthLoadingGroup("Searching…")
            case .failed(let message):
                HearthGroup { HearthTextRow(message, tone: .critical) }
            case .idle:
                if !results.isEmpty {
                    HearthLazyGroup(results, id: \.name, label: "ChargePoint locations near there") { loc in
                        Button { pick(loc) } label: {
                            HearthChoiceRow(loc.title,
                                            subtitle: "\(loc.fullAddress) · \(loc.deviceIds.count) chargers",
                                            selected: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .onChange(of: query) { _, _ in owner = nil; results = []; phase = .idle }
    }

    private func pick(_ loc: CpLocation) {
        do {
            guard let owner, try CpSessionStore.repository().store.finishDiscovery(owner: owner, location: loc) != nil else {
                phase = .failed("Details changed · Search again"); return
            }
            WidgetCenter.shared.reloadAllTimelines()
            onPicked(); dismiss()
        } catch { phase = .failed(friendlyError(error)) }
    }

    @MainActor private func search() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        var attempted: CpDiscoveryOwner?
        do {
            guard !text.isEmpty, let expected,
                  let captured = try CpSessionStore.repository().store.beginDiscovery(expected: expected) else {
                phase = .failed("Details changed · Reopen location search"); return
            }
            attempted = captured
            owner = captured; phase = .searching; results = []
            let request = MKLocalSearch.Request(); request.naturalLanguageQuery = text
            let response = try await MKLocalSearch(request: request).start()
            guard owner == captured else { return }
            guard let coord = response.mapItems.first?.placemark.coordinate else {
                phase = .failed("Couldn't find that place"); return
            }
            let stations = try await CpSessionStore.runtime().discover(owner: captured,
                bounds: cpBounds(lat: coord.latitude, lon: coord.longitude))
            guard owner == captured else { return }
            results = cpLocations(stations)
            phase = results.isEmpty ? .failed("No ChargePoint stations near there") : .idle
        } catch {
            guard owner == attempted, query.trimmingCharacters(in: .whitespaces) == text else { return }
            phase = .failed(friendlyError(error))
        }
    }
}
