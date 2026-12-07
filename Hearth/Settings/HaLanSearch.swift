import Foundation
import Network
import HearthKit

/// One Home Assistant found on this Wi-Fi: its name and the address it offers.
struct HaLanResult: Identifiable, Equatable, Sendable {
    let name: String
    let address: String
    var id: String { address }
}

/// Address sheet → "Search my Wi-Fi": Home Assistant announces `_home-assistant._tcp` over
/// Bonjour, with its name and URLs in the TXT record. A short browse, then the results; nothing is
/// changed unless the person picks one.
@MainActor
final class HaLanSearch: ObservableObject {
    enum Phase: Equatable { case idle, searching, done, failed(String) }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var results: [HaLanResult] = []

    private var browser: NWBrowser?
    private var stopTask: Task<Void, Never>?

    static let serviceType = "_home-assistant._tcp"
    /// Long enough for the servers on a home network to answer; then the search stops by itself.
    static let searchSeconds: Double = 4
    static let deniedMessage = "Hearth can't look on this Wi-Fi. Allow Local Network in Settings."

    func start() {
        stop()
        results = []
        phase = .searching
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] found, _ in
            let parsed = found.compactMap(Self.result(from:))
            Task { @MainActor in self?.results = Self.unique(parsed) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            NSLog("[HaLanSearch] browse failed: \(error)")
            Task { @MainActor in self?.finish(.failed(Self.deniedMessage)) }
        }
        browser.start(queue: .main)
        self.browser = browser
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.searchSeconds))
            guard !Task.isCancelled else { return }
            self?.finish(.done)
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        browser?.cancel()
        browser = nil
    }

    private func finish(_ phase: Phase) {
        stop()
        self.phase = phase
    }

    nonisolated private static func result(from found: NWBrowser.Result) -> HaLanResult? {
        guard case .service(let name, _, _, _) = found.endpoint else { return nil }
        var txt: [String: String] = [:]
        if case .bonjour(let record) = found.metadata { txt = record.dictionary }
        let host = "\(name.replacingOccurrences(of: " ", with: "-")).local"
        guard let address = haDiscoveredAddress(txt: txt, host: host, port: nil) else { return nil }
        let title = txt["location_name"].flatMap { $0.isEmpty ? nil : $0 } ?? name
        return HaLanResult(name: title, address: address)
    }

    nonisolated private static func unique(_ results: [HaLanResult]) -> [HaLanResult] {
        var seen = Set<String>()
        return results.filter { seen.insert($0.address).inserted }
    }
}
