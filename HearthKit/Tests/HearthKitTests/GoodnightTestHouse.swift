import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore
@testable import HearthKit

/// A made-up Home Assistant with one lock and one alarm panel, for Goodnight's real lock and alarm
/// steps: they read it, decide, and send, as on a phone. Any other entity is not found.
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

    /// `features`: the panel's `supported_features` (1 Home, 2 Away, 4 Night); nil: it reports none.
    init(door: String? = "unlocked", panel: String = "disarmed", features: Int? = 7, refused: Set<String> = [],
         armsTo: String? = nil) {
        self.door = door; self.panel = panel; self.features = features; self.refused = refused; self.armsTo = armsTo
    }

    /// The lock and alarm services called, in order.
    var services: [String] { lock.withLock { sent } }

    /// `beforeRequest` runs before each request, right before its last check.
    func client(_ config: HaConfig, beforeRequest: @escaping @Sendable () -> Void = {}) -> HaClient {
        HaClient(config, tokenProvider: { beforeRequest(); return "inert" }, transport: { request in
            let url = request.url!
            let (code, body) = self.lock.withLock { self.answer(url.path) }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
        })
    }

    private func answer(_ path: String) -> (Int, String) {
        if path.hasPrefix("/api/services/") {
            let service = String(path.dropFirst("/api/services/".count))
            sent.append(service)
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
        if id.hasPrefix("lock."), let door { return (200, #"{"entity_id":"\#(id)","state":"\#(door)","attributes":{}}"#) }
        if id.hasPrefix("alarm_control_panel.") {
            let attributes = features.map { #""supported_features":\#($0)"# } ?? ""
            return (200, #"{"entity_id":"\#(id)","state":"\#(panel)","attributes":{\#(attributes)}}"#)
        }
        return path == "/api/states" ? (200, "[]") : (404, "")
    }
}
