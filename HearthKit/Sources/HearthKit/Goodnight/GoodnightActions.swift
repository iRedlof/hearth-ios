import Foundation

/// Closes a cover (e.g., a garage door) via Home Assistant's `cover.close_cover` service.
///
/// - Parameters:
///   - id: The entity ID of the cover (e.g., "cover.garage_door").
///   - config: Home Assistant configuration for authentication and URL.
/// - Throws: `HaError` if the service call fails.
func closeCover(id: String, config: HaConfig) async throws {
    try await HaClient(config).callService(domain: "cover", service: "close_cover", entityId: id)
}

/// Turns off multiple lights via Home Assistant's `light.turn_off` service.
///
/// **Best-effort per entity:** Attempts ALL lights even if one fails. A single flaky bulb
/// does NOT skip the remaining lights.
///
/// - Parameters:
///   - ids: The entity IDs of the lights to turn off (e.g., ["light.living_room", "light.bedroom"]).
///   - keepOn: Lights never sent, whatever `ids` says.
///   - client: The Home Assistant client that sends the calls.
/// - Throws: `HaError` if at least one service call failed (after attempting all).
func turnOffLights(ids: [String], keepOn: [String], client: HaClient) async throws {
    var anyFailed = false
    for id in lightsToTurnOff(all: ids, keepOn: keepOn) {
        do {
            try await client.callService(domain: "light", service: "turn_off", entityId: id)
        } catch {
            anyFailed = true
        }
    }
    if anyFailed {
        throw HaError("One or more lights failed to turn off")
    }
}
