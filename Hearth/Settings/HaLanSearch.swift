import Foundation
import Network
import HearthKit

/// Finds Home Assistant on this Wi-Fi, as Android's `Discovery.find` does: Home Assistant announces
/// `_home-assistant._tcp` over Bonjour with its name and URLs in the TXT record. A short browse
/// (`HaDiscoveryTiming`), then the phase says what it heard. Nothing here changes an address: the
/// screens decide whether to fill one in (`haDiscoveryFill`).
@MainActor
final class HaLanSearch: ObservableObject {
    @Published private(set) var phase: HaDiscoveryPhase = .idle

    private var browser: NWBrowser?
    private var timer: Task<Void, Never>?
    private var heard: [FoundHa] = []

    static let serviceType = "_home-assistant._tcp"
    /// `kDNSServiceErr_PolicyDenied`: Local Network access is off for Hearth.
    nonisolated private static let policyDenied: DNSServiceErrorType = -65570

    var isSearching: Bool { phase == .searching }

    func start() {
        cancelBrowse()
        heard = []
        phase = .searching
        #if DEBUG
        if let fixture = HaDiscoverFixture.current {
            phase = fixture.phase
            return
        }
        #endif
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = uniqueFoundHa(results.compactMap(Self.foundHa(from:)))
            Task { @MainActor in self?.heard = found }
        }
        browser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.handle(state) }
        }
        browser.start(queue: .main)
        self.browser = browser
        timer = Task { [weak self] in await self?.listen() }
    }

    /// Stop looking (the person started typing, or the screen went away) and say nothing more.
    func stop() {
        cancelBrowse()
        if phase == .searching { phase = .idle }
    }

    private func listen() async {
        let clock = ContinuousClock()
        let started = clock.now
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(HaDiscoveryTiming.pollSeconds)) // cancellation ends the loop
            guard !Task.isCancelled, phase == .searching else { return }
            let elapsed = clock.now - started
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            if HaDiscoveryTiming.shouldStop(elapsed: seconds, foundCount: heard.count) {
                finish(HaDiscoveryTiming.outcome(heard))
                return
            }
        }
    }

    private func handle(_ state: NWBrowser.State) {
        guard phase == .searching else { return }
        switch state {
        case .waiting(let error) where Self.isDenied(error):
            NSLog("[HaLanSearch] Local Network access denied: \(error)")
            finish(.denied)
        case .failed(let error):
            NSLog("[HaLanSearch] browse failed: \(error)")
            finish(Self.isDenied(error) ? .denied : HaDiscoveryTiming.outcome(heard))
        default:
            break
        }
    }

    private func finish(_ next: HaDiscoveryPhase) {
        cancelBrowse()
        phase = next
    }

    private func cancelBrowse() {
        timer?.cancel()
        timer = nil
        browser?.cancel()
        browser = nil
    }

    nonisolated private static func isDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == policyDenied }
        return false
    }

    nonisolated private static func foundHa(from result: NWBrowser.Result) -> FoundHa? {
        guard case .service(let name, _, _, _) = result.endpoint else { return nil }
        var txt: [String: String] = [:]
        if case .bonjour(let record) = result.metadata { txt = record.dictionary }
        return FoundHa.fromTxt(serviceName: name, txt: txt)
    }
}

#if DEBUG
/// `-haDiscoverFixture searching|one|one-single|two|home-only|none|denied`: the Wi-Fi search ends in a fixed state instead of browsing, so the
/// sign-in screen and the Web address sheet can be rendered in each state on the simulator.
enum HaDiscoverFixture: String {
    case searching, one, oneSingle = "one-single", two, homeOnly = "home-only", none, denied

    static var current: HaDiscoverFixture? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-haDiscoverFixture"), index + 1 < args.count else { return nil }
        return HaDiscoverFixture(rawValue: args[index + 1])
    }

    private static let ourHome = FoundHa(name: "Our Home", version: "2026.12.1",
                                         externalUrl: "https://home.example.com",
                                         internalUrl: "http://192.168.1.20:8123")
    private static let cabin = FoundHa(name: "Lake Cabin", version: "2026.11.3",
                                       internalUrl: "https://cabin.example.net")

    var phase: HaDiscoveryPhase {
        switch self {
        case .searching: .searching
        case .one: .found([Self.ourHome])
        case .oneSingle: .found([Self.cabin])
        case .two: .found([Self.ourHome, Self.cabin])
        case .homeOnly: .found([FoundHa(name: "Our Home", internalUrl: "http://192.168.1.20:8123")])
        case .none: .none
        case .denied: .denied
        }
    }
}
#endif
