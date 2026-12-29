import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore
@testable import HearthKit

/// A made-up Home Assistant with one lock, one alarm panel and garages, for Goodnight's real garage, lock and
/// alarm steps: they read it, decide, and send, as on a phone. Any other entity is not found.
final class GoodnightTestHouse: @unchecked Sendable {
    private let lock = NSLock()
    private var door: String?
    private var panel: String
    private let features: Int?
    private var sent: [String] = []
    /// Services Home Assistant refuses.
    private let refused: Set<String>
    /// The panel after an Arm; nil: armed as asked.
    private let armsTo: String?
    /// Services whose answer is lost after they arrived.
    private let lost: Set<String>
    private var garages: [String: [String]]
    private var closes: [String] = []
    /// Entities whose reading is never answered.
    private let silent: Set<String>
    /// Entities whose reading is answered only after so many real seconds.
    private let answersAfter: [String: TimeInterval]
    /// Goodnight's two clocks, standing still, for tests of what it sends in time: how busy the Mac is decides nothing then.
    /// What it does when time runs out is in `GoodnightGarageReadTests`.
    static let stoppedClock: @Sendable () -> (Date, ContinuousClock.Instant) = {
        let moment = (Date(), ContinuousClock().now)
        return { moment }
    }()
    /// How long such a test lets a garage's reading take: more than the garage step has, so that only the step's 10 s count.
    static let patientRead: TimeInterval = 60
    /// What Hearth keeps in this phone.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: HaStateStore { HaStateStore(directory: directory) }

    /// `garages`: what each reading of a garage says, one after another; the last one stays.
    /// `features`: the panel's `supported_features` (1 Home, 2 Away, 4 Night); nil: it reports none.
    init(door: String? = "unlocked", panel: String = "disarmed", features: Int? = 7, refused: Set<String> = [],
         armsTo: String? = nil, lost: Set<String> = [], garages: [String: [String]] = [:],
         silent: Set<String> = [], answersAfter: [String: TimeInterval] = [:]) {
        self.silent = silent; self.answersAfter = answersAfter; self.lost = lost; self.garages = garages
        self.door = door; self.panel = panel; self.features = features; self.refused = refused; self.armsTo = armsTo
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    /// The garages a Close was sent to, in order.
    var closed: [String] { lock.withLock { closes } }

    /// The services called, in order.
    var services: [String] { lock.withLock { sent } }

    /// `beforeRequest` runs before each request, right before its last check.
    func client(_ config: HaConfig, beforeRequest: @escaping @Sendable () -> Void = {}) -> HaClient {
        HaClient(config, tokenProvider: { beforeRequest(); return "inert" }, transport: { request in
            let url = request.url!
            if self.silent.contains(url.lastPathComponent) { try await Task.sleep(for: .seconds(60)) }
            if let seconds = self.answersAfter[url.lastPathComponent] { try await Task.sleep(for: .seconds(seconds)) }
            let (code, body) = self.lock.withLock { self.answer(url.path, request.httpBody) }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
        })
    }

    private func answer(_ path: String, _ sentBody: Data?) -> (Int, String) {
        if path.hasPrefix("/api/services/") {
            let service = String(path.dropFirst("/api/services/".count))
            sent.append(service)
            if service == "cover/close_cover" {
                let body = sentBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                closes.append(body?["entity_id"] as? String ?? "none")
            }
            if lost.contains(service) { return (504, "") }
            if refused.contains(service) { return (400, "") }
            switch service {
            case "lock/lock": door = "locked"
            case "alarm_control_panel/alarm_arm_night": panel = armsTo ?? "armed_night"
            case "alarm_control_panel/alarm_arm_home": panel = armsTo ?? "armed_home"
            case "alarm_control_panel/alarm_arm_away": panel = armsTo ?? "armed_away"
            default: break
            }
            return (200, "[]")
        }
        let id = String(path.dropFirst("/api/states/".count))
        if let states = garages[id], let state = states.first {
            if states.count > 1 { garages[id] = Array(states.dropFirst()) }
            return (200, #"{"entity_id":"\#(id)","state":"\#(state)","attributes":{"device_class":"\#(id.contains("gate") ? "gate" : "garage")","friendly_name":"\#(id) name"}}"#)
        }
        if id.hasPrefix("lock."), let door { return (200, #"{"entity_id":"\#(id)","state":"\#(door)","attributes":{}}"#) }
        if id.hasPrefix("alarm_control_panel.") {
            let attributes = features.map { #""supported_features":\#($0)"# } ?? ""
            return (200, #"{"entity_id":"\#(id)","state":"\#(panel)","attributes":{\#(attributes)}}"#)
        }
        return path == "/api/states" ? (200, "[]") : (404, "")
    }
}
