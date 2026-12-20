#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// The tap-matrix release gate's seams (DEBUG only, Simulator only; docs/tap-matrix/).
///
/// - `-tapMatrixStub https://127.0.0.1:<port>`: points this install's Home Assistant (and so Hearth
///   Brain, which is the HA base URL + `/api/hearth_brain/sandbox/…`) at the loopback stub
///   (`scripts/tap-matrix/stub_server.py`). The app and the widget extension share the App Group
///   config, so every widget tap's command reaches the stub. Any host but 127.0.0.1 / localhost
///   is refused, so production and the real sandbox are unreachable by construction.
/// - `-tapMatrixStubOff`: removes it (and the stub's HA config).
/// - While a stub is set, every URL Hearth is asked to open (`onOpenURL`, `openFirst`) is posted to
///   the stub (`POST /_stub/event`), so "opens ChargePoint app" is proven on a Simulator that has
///   no ChargePoint app.
/// - `-tapMatrixExport`: writes the stub's data to Documents/tap-matrix/: each card stage's brain
///   snapshot (`stages/<id>.json`, the phone view exactly as the stage catalog's) and the demo
///   house's Home Assistant answers (`ha.json`).
enum TapMatrixSeams {
    static let stubFlag = "-tapMatrixStub"
    static let stubOffFlag = "-tapMatrixStubOff"
    static let exportFlag = "-tapMatrixExport"
    private static let stubKey = "tapMatrix.stub"
    static let stubToken = "tap-matrix-stub-token"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static var exportRequested: Bool { arguments.contains(exportFlag) }

    /// The stub's URL when it is a loopback HTTPS origin with no path; nil for anything else.
    static func loopbackStub(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", let host = url.host,
              host == "127.0.0.1" || host == "localhost",
              url.path.isEmpty || url.path == "/", url.query == nil, url.user == nil else { return nil }
        return url
    }

    static var stubURL: URL? { defaults?.string(forKey: stubKey).flatMap(loopbackStub) }

    static func applyLaunchArguments() {
        #if targetEnvironment(simulator)
        if arguments.contains(stubOffFlag) {
            defaults?.removeObject(forKey: stubKey)
            do { try HaConfigStore.clear() } catch { NSLog("[TapMatrix] clearing the stub config failed: \(error)") }
            WidgetCenter.shared.reloadAllTimelines()
            return
        }
        guard let index = arguments.firstIndex(of: stubFlag), index + 1 < arguments.count else { return }
        let raw = arguments[index + 1]
        guard let url = loopbackStub(raw) else {
            NSLog("[TapMatrix] refused stub \(raw): only https://127.0.0.1 or https://localhost")
            return
        }
        var config = DemoHouseCatalog.config
        config.baseUrl = url.absoluteString.hasSuffix("/") ? String(url.absoluteString.dropLast()) : url.absoluteString
        config.token = stubToken
        do {
            try HaConfigStore.save(config)
            defaults?.set(config.baseUrl, forKey: stubKey)
        } catch {
            NSLog("[TapMatrix] saving the stub config failed: \(error)")
        }
        WidgetCenter.shared.reloadAllTimelines()
        #else
        NSLog("[TapMatrix] seams run on the Simulator only")
        #endif
    }

    /// One opened URL, told to the stub (fire and forget: the harness reads the stub's log).
    static func noteOpened(_ url: URL, via: String) {
        guard let stub = stubURL else { return }
        var request = URLRequest(url: stub.appendingPathComponent("_stub/event"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["kind": "open", "url": url.absoluteString, "via": via]
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } catch {
            return NSLog("[TapMatrix] open note not encoded: \(error)")
        }
        URLSession.shared.dataTask(with: request) { _, _, error in
            if let error { NSLog("[TapMatrix] open note not delivered: \(error.localizedDescription)") }
        }.resume()
    }
}

/// `-tapMatrixExport`: writes the stub's data and says how many stages it wrote.
struct TapMatrixExportScreen: View {
    @State private var status = "tap-matrix exporting"

    var body: some View {
        Text(status).font(.caption.monospaced()).padding().accessibilityIdentifier("tap-matrix-export")
            .task { status = Self.export() }
    }

    static func export() -> String {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return "tap-matrix export failed: no Documents"
        }
        let root = documents.appendingPathComponent("tap-matrix", isDirectory: true)
        let stagesDir = root.appendingPathComponent("stages", isDirectory: true)
        let now = Date()
        do {
            try? FileManager.default.removeItem(at: root)   // a fresh export each time; absent is fine
            try FileManager.default.createDirectory(at: stagesDir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let inputs = CpCardStageInputs.all(now: now)
            var written = 0
            for input in inputs + extraInputs(now: now) {
                let view = CpCardStageInputs.brainView(input, now: now)
                let phone = try JSONSerialization.jsonObject(with: encoder.encode(view))
                let snapshot: [String: Any] = [
                    "now": ISO8601DateFormatter().string(from: now), "phone": phone, "requests": [],
                    "health": "ok", "spot": NSNull(), "watchOnly": false,
                    "target": target(input.state) ?? NSNull(),
                    "capabilities": ["auto": true, "stop": true, "widgetPush": true, "joinAuto": true],
                ]
                let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
                try data.write(to: stagesDir.appendingPathComponent("\(input.id).json"))
                written += 1
            }
            let ha: [String: Any] = [
                "config": ["location_name": "Our Home", "components": ["hearth_brain", "api", "http"],
                           "unit_system": ["temperature": "°F"], "version": "2026.12.0"],
                "states": DemoHouseCatalog.allStateObjects,
                "templates": ["car": DemoHouseCatalog.carTemplateResult, "lights": DemoHouseCatalog.lightsTemplateResult,
                              "battery": DemoHouseCatalog.batteryTemplateResult],
                "logbook": DemoHouseCatalog.logbookResult,
            ]
            try JSONSerialization.data(withJSONObject: ha, options: [.sortedKeys])
                .write(to: root.appendingPathComponent("ha.json"))
            return "tap-matrix exported \(written)"
        } catch {
            return "tap-matrix export failed: \(error.localizedDescription)"
        }
    }

    /// The catalog's audit-only stages, by their inputs (`extraStages` builds them the same way), and
    /// the Beacon card's states (`B-*`: idle, ChargePoint signed out, no place set).
    private static func extraInputs(now: Date) -> [CpCardStageInput] {
        let idle = CpCardStageInputs.state(nil, auto: false, now: now)
        let signedOut = CpState(signedOut: true, account: cpAccount(hasSession: false, expired: false),
                                location: idle.location, now: idle.now, waitlist: .notQueued, charging: nil,
                                autoOn: false, floors: idle.floors, snoozesLeft: nil)
        let noPlace = CpState(signedOut: false, account: idle.account, location: nil, now: nil,
                              waitlist: .notQueued, charging: nil, autoOn: false, floors: [], snoozesLeft: nil)
        let beacon = [("B-idle", "Idle, not in line", idle), ("B-signed-out", "ChargePoint signed out", signedOut),
                      ("B-setup", "No place set", noPlace)]
        return CpCardStageCatalog.extraStages(now: now).map(\.input)
            + beacon.map { CpCardStageInput(id: $0.0, title: $0.1, caption: "tap-matrix Beacon state", state: $0.2) }
    }

    /// The offer the brain names in its snapshot (`HaBrainTarget`'s wire keys), from the state.
    private static func target(_ state: CpState) -> [String: Any]? {
        guard case let .inLine(_, status, _, offer, _) = state.waitlist else { return nil }
        var body: [String: Any] = ["phase": status,
                                   "stationIds": Array((state.location?.deviceIds ?? []).prefix(HaBrainTarget.maxStations))]
        if let offer {
            body["deviceId"] = offer.deviceId; body["port"] = offer.port; body["startMs"] = offer.startMs
        } else {
            body["deviceId"] = NSNull(); body["port"] = NSNull(); body["startMs"] = NSNull()
        }
        return body
    }
}
#endif
