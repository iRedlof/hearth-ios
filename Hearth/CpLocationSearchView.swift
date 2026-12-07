import SwiftUI
import MapKit
import CoreLocation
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
    @State private var zones: [HaZone] = []
    @State private var locationOff = false
    @StateObject private var here = OneShotLocation()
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
            if query.trimmingCharacters(in: .whitespaces).isEmpty && results.isEmpty && phase != .searching {
                suggestions
            }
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
        .task {
            #if DEBUG
            // Render harness: `-cpPlaceNearMe` taps Near me (the simulator's set location).
            if ProcessInfo.processInfo.arguments.contains("-cpPlaceNearMe") { await searchNearMe() }
            #endif
            await loadZones()
        }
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
                .disabled(expected == nil)
                ForEach(zones) { zone in
                    Button { Task { await search(at: CLLocationCoordinate2D(latitude: zone.latitude, longitude: zone.longitude)) } } label: {
                        HearthRow(icon: zone.isHome ? "house.fill" : "building.2.fill", hue: .orange,
                                  title: CpPlaceText.zone(zone), subtitle: CpPlaceText.zoneDetail) { HearthChevron() }
                    }
                    .buttonStyle(.plain)
                    .disabled(expected == nil)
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

    /// Home Assistant's zones, when it is signed in. Without them the suggestions are just Near me.
    private func loadZones() async {
        guard let config = HaConfigStore.load(), config.carReady,
              let json = try? await HaClient(config).allStatesJson() else { return } // no zones: Near me still works
        zones = haZones(json)
    }

    @MainActor private func searchNearMe() async {
        locationOff = false
        switch await here.locate() {
        case .found(let coordinate): await search(at: coordinate)
        case .denied: locationOff = true
        case .failed: phase = .failed(CpPlaceText.locationFailed)
        }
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
        guard !text.isEmpty else { return }
        await findStations(query: text) {
            let request = MKLocalSearch.Request(); request.naturalLanguageQuery = text
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.first?.placemark.coordinate
        }
    }

    /// Chargers near a point that needed no typing (this phone, or a Home Assistant zone).
    @MainActor private func search(at coordinate: CLLocationCoordinate2D) async {
        await findStations(query: "") { coordinate }
    }

    @MainActor private func findStations(query text: String,
                                         place: () async throws -> CLLocationCoordinate2D?) async {
        var attempted: CpDiscoveryOwner?
        do {
            guard let expected,
                  let captured = try CpSessionStore.repository().store.beginDiscovery(expected: expected) else {
                phase = .failed("Details changed · Reopen location search"); return
            }
            attempted = captured
            owner = captured; phase = .searching; results = []
            guard let coord = try await place() else {
                guard owner == captured else { return }
                phase = .failed("Couldn't find that place"); return
            }
            guard owner == captured else { return }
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

/// This phone's location, once, asking for When In Use permission on the first tap. Never kept.
@MainActor
final class OneShotLocation: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Outcome { case found(CLLocationCoordinate2D), denied, failed }

    private let manager = CLLocationManager()
    private var waiting: CheckedContinuation<Outcome, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func locate() async -> Outcome {
        waiting?.resume(returning: .failed)
        return await withCheckedContinuation { continuation in
            waiting = continuation
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: finish(.denied)
            default: manager.requestLocation()
            }
        }
    }

    private func finish(_ outcome: Outcome) {
        waiting?.resume(returning: outcome)
        waiting = nil
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            guard self.waiting != nil else { return }
            switch status {
            case .notDetermined: break
            case .denied, .restricted: self.finish(.denied)
            default: self.manager.requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let coordinate = locations.last?.coordinate
        Task { @MainActor in self.finish(coordinate.map(Outcome.found) ?? .failed) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let denied = (error as? CLError)?.code == .denied
        Task { @MainActor in self.finish(denied ? .denied : .failed) }
    }
}
