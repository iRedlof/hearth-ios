import SwiftUI
import MapKit
import CoreLocation
import HearthKit

/// "Pick your place" for the Hearth Brain account: the same page as the phone's
/// (`CpLocationSearchView`): type a place (MapKit finds the point) or tap Near me or a Home
/// Assistant zone, then pick one of the ChargePoint sites the brain's own search offers. The
/// phone never reads ChargePoint here; it only sends the point and the picked site's id.
@MainActor
struct CpBrainLocationSheet: View {
    /// The saved site's name, for the subtitle.
    let current: String?
    let search: @Sendable (_ lat: Double, _ lon: Double) async throws -> [CpBrainLocation]
    let zones: @Sendable () async -> [HaZone]
    let pick: @Sendable (CpBrainLocation) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [CpBrainLocation] = []
    @State private var phase: Phase = .idle
    @State private var homeZones: [HaZone] = []
    @State private var locationOff = false
    /// Each search's number: an answer for an older one is dropped.
    @State private var generation = 0
    @StateObject private var here = OneShotLocation()

    private enum Phase: Equatable { case idle, searching, saving, failed(String) }

    var body: some View {
        NavigationStack {
            HearthPage("Pick your place", subtitle: current.map { "Now: \($0)" } ?? "Where you charge") {
                HStack(spacing: HearthMetrics.smallPadding) {
                    HearthSearchField(text: $query, prompt: "Address, building or ZIP", capitalizesWords: true)
                        .padding(.horizontal, -HearthMetrics.groupInset)
                        .onSubmit { Task { await searchTyped() } }
                    Button("Search") { Task { await searchTyped() } }
                        .hearthInk()
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || phase == .saving)
                }
                .padding(.horizontal, HearthMetrics.groupInset)
                if query.trimmingCharacters(in: .whitespaces).isEmpty && results.isEmpty && phase != .searching {
                    suggestions
                }
                switch phase {
                case .searching:
                    HearthLoadingGroup("Searching…")
                case .saving:
                    HearthLoadingGroup("Saving…")
                case .failed(let message):
                    HearthGroup { HearthTextRow(message, tone: .critical) }
                case .idle:
                    EmptyView()
                }
                if !results.isEmpty && phase != .searching {
                    HearthLazyGroup(results, id: \.id, label: "ChargePoint locations near there") { site in
                        Button { choose(site) } label: {
                            HearthChoiceRow(site.name, subtitle: CpBrainLocationText.detail(site), selected: false)
                        }
                        .buttonStyle(.plain)
                        .disabled(phase == .saving)
                    }
                }
            }
            .hearthCloseButton("Cancel") { dismiss() }
        }
        .onChange(of: query) { _, _ in
            generation += 1
            results = []
            if phase != .saving { phase = .idle }
        }
        .task { homeZones = await zones() }
    }

    /// Places that need no typing: this phone's location (asked for once, on the tap), and the
    /// zones Home Assistant already has.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            HearthGroup(CpPlaceText.suggestions) {
                Button { Task { await searchNearMe() } } label: {
                    HearthRow(icon: "location.fill", hue: .blue, title: CpPlaceText.nearMe,
                              subtitle: CpPlaceText.nearMeDetail) { HearthChevron() }
                }
                .buttonStyle(.plain)
                ForEach(homeZones) { zone in
                    Button { Task { await find(CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude)) } } label: {
                        HearthRow(icon: zone.isHome ? "house.fill" : "building.2.fill", hue: .orange,
                                  title: CpPlaceText.zone(zone), subtitle: CpPlaceText.zoneDetail) { HearthChevron() }
                    }
                    .buttonStyle(.plain)
                }
            }
            if locationOff {
                HearthFootnote(CpPlaceText.locationOff, icon: "location.slash")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .hearthInkSmall()
                .padding(.horizontal, HearthMetrics.groupInset)
            }
        }
    }

    private func searchNearMe() async {
        locationOff = false
        switch await here.locate() {
        case .found(let coordinate): await find(coordinate)
        case .denied: locationOff = true
        case .failed: phase = .failed(CpPlaceText.locationFailed)
        }
    }

    private func searchTyped() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let mine = generation
        phase = .searching
        do {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = text
            let response = try await MKLocalSearch(request: request).start()
            guard mine == generation else { return }
            guard let point = response.mapItems.first?.placemark.coordinate else {
                phase = .failed(CpBrainLocationText.placeNotFound); return
            }
            await find(point, generation: mine)
        } catch {
            guard mine == generation else { return }
            phase = .failed(CpBrainLocationText.placeNotFound)
        }
    }

    /// Asks the brain for the sites near `point`.
    private func find(_ point: CLLocationCoordinate2D, generation asked: Int? = nil) async {
        let mine = asked ?? generation
        phase = .searching
        results = []
        do {
            let sites = try await search(point.latitude, point.longitude)
            guard mine == generation else { return }
            results = sites
            phase = sites.isEmpty ? .failed(CpBrainLocationText.noSites) : .idle
        } catch {
            guard mine == generation else { return }
            phase = .failed(friendlyError(error))
        }
    }

    private func choose(_ site: CpBrainLocation) {
        phase = .saving
        Task {
            do {
                try await pick(site)
                dismiss()
            } catch {
                phase = .failed(friendlyError(error))
            }
        }
    }
}

enum CpBrainLocationText {
    static let placeNotFound = "Couldn't find that place"
    static let noSites = "No ChargePoint stations near there"

    static func detail(_ site: CpBrainLocation) -> String {
        let chargers = site.chargers == 1 ? "1 charger" : "\(site.chargers) chargers"
        return site.address.isEmpty ? chargers : "\(site.address) · \(chargers)"
    }
}
