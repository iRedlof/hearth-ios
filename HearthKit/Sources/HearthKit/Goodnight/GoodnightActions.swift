import Foundation

/// Turns off multiple lights via Home Assistant's `light.turn_off` service.
///
/// **Best-effort per entity:** Attempts ALL lights even if one fails. A single flaky bulb
/// does NOT skip the remaining lights.
///
/// - Parameters:
///   - ids: The entity IDs of the lights to turn off (e.g., ["light.living_room", "light.bedroom"]).
///   - client: The home.
///   - mayGoOn: Asked before each light, and again right before its request leaves.
/// - Returns: false if it was stopped before every light had its turn.
/// - Throws: `HaError` if at least one service call failed (after attempting all).
func turnOffLights(ids: [String], client: HaClient, mayGoOn: @escaping @Sendable () -> Bool) async throws -> Bool {
    var anyFailed = false
    for id in ids {
        guard mayGoOn() else { return false }
        do {
            try await client.callService(domain: "light", service: "turn_off", entityId: id, isAuthorized: mayGoOn)
        } catch {
            guard mayGoOn() else { return false }
            anyFailed = true
        }
    }
    if anyFailed {
        throw HaError("One or more lights failed to turn off")
    }
    return true
}
