import Foundation
import HearthKit

/// Inert native capture inputs pass through the same identity/freshness/capability mapper as HA.
enum AlarmParityInputs {
    static let states = [
        "disarmed", "armed_home", "armed_away", "armed_night", "armed_vacation", "armed_custom_bypass",
        "arming", "disarming", "pending", "triggered", "offline", "setup", "first_failure",
        "panel_failed", "historical_triggered", "triggered_pending_door", "door_failed", "door_first_failure", "no_door", "long_names",
        "door_unlocked", "door_open", "door_jammed", "door_locking", "door_unlocking", "door_opening",
        "door_unknown", "door_unavailable", "panel_unavailable", "panel_unknown",
        "home_only", "away_only", "no_arm_modes", "code_required", "pending_arm", "failed_arm",
        "pending_door", "failed_door", "interrupted", "auth_failed", "door_bad_entity", "old_cache"
    ] + garageStates.keys.sorted() + ["house_no_garage"]
    /// Front door + garage: the cover state behind each `alarm-garage_*` id. `garage_closed` and
    /// `garage_open` are disarmed with the front door locked (as Android's fixtures), `garage_offline` is last known.
    /// `garage_failed` is `garage_open` after a Close that was sent but not confirmed.
    /// `failed_arm_deck` and `triggered_house` are a failed Arm home and a trigger with the deck open.
    private static let garageStates = [
        "garage_closed": "closed", "garage_open": "open", "garage_failed": "open", "garage_moving": "opening", "garage_offline": "closed",
        "failed_arm_deck": "closed", "triggered_house": "closed", "house_shut": "closed", "house_open": "open"
    ]
    /// The house's other doors, as Android's fixtures have them: contact sensors that have no row
    /// in the body, so the rail lists them (layout B). `house_shut` / `house_open` have the garage
    /// opener too (open 3 minutes in `house_open`), as Android's; without a garage cover
    /// (`house_no_garage`) the garage's own sensor has no body row either and is listed first.
    private static let houseStates: Set = ["garage_closed", "garage_open", "garage_failed", "failed_arm_deck", "triggered_house",
                                           "house_shut", "house_open", "house_no_garage"]
    private static let garageSensorID = "binary_sensor.garage_door"
    private static let houseDoors = [("binary_sensor.main_door", "Main Door"), ("binary_sensor.deck_door", "Deck Door"),
                                     ("binary_sensor.pantry_door", "Pantry Door")]
    private static let garageID = "cover.garage"
    /// Open, close and stop.
    private static let garageFeatures = 11
    private static let now = ISO8601DateFormatter().date(from: "2026-10-21T16:46:00Z")!
    private static let checked = now.addingTimeInterval(-300)
    private static let zone = TimeZone(identifier: "America/Los_Angeles")!
    private static let panelID = "alarm_control_panel.home"
    private static let doorID = "lock.front"

    static func snapshot(_ state: String) -> AlarmSnapshot {
        if state == "setup" {
            return AlarmFetchResult(setup: true).snapshot(now: now, zone: zone, locale: Locale(identifier: "en_US"))
        }
        let alarmStates = ["disarmed", "armed_home", "armed_away", "armed_night", "armed_vacation",
                           "armed_custom_bypass", "arming", "disarming", "pending", "triggered"]
        let panelState = ["historical_triggered", "triggered_pending_door", "triggered_house"].contains(state) ? "triggered"
            : alarmStates.contains(state) ? state
            : state == "panel_unavailable" ? "unavailable" : state == "panel_unknown" ? "unknown"
            : ["offline", "panel_failed", "pending_door", "failed_door", "garage_offline"].contains(state) ? "armed_home" : "disarmed"
        let doorStates = ["unlocked", "open", "jammed", "locking", "unlocking", "opening", "unknown", "unavailable"]
        let doorState = state.hasPrefix("door_") && doorStates.contains(String(state.dropFirst(5)))
            ? String(state.dropFirst(5)) : "locked"
        let features = state == "home_only" ? 1 : state == "away_only" ? 2 : state == "no_arm_modes" ? 0 : 3
        var panelAttributes: [String: Any] = [
            "friendly_name": state == "long_names" ? "Upstairs family home alarm" : "Home Alarm",
            "supported_features": features
        ]
        if state == "code_required" {
            panelAttributes["code_format"] = "number"
            panelAttributes["code_arm_required"] = true
        }
        var readings: [String: HaStateReading] = [:]
        if state != "first_failure" {
            readings[panelID] = reading(panelID, panelState, panelAttributes, old: state == "old_cache")
        }
        if !["no_door", "door_first_failure", "first_failure"].contains(state) {
            readings[doorID] = reading(doorID, doorState, ["friendly_name": "Front Door", "supported_features": 0],
                old: state == "old_cache")
        }
        let garageState = garageStates[state]
        if let garageState {
            readings[garageID] = reading(garageID, garageState, ["friendly_name": "Garage", "device_class": "garage",
                "supported_features": garageFeatures], old: false, changed: state == "house_open" ? recentChange : nil)
        }
        let houseIDs = houseStates.contains(state) ? houseReadings(state, into: &readings) : []
        var errors: [String: String] = [:]
        if ["offline", "first_failure", "panel_failed", "historical_triggered", "garage_offline"].contains(state) { errors[panelID] = "Can't reach Home Assistant" }
        if ["offline", "first_failure", "door_failed", "door_first_failure", "garage_offline"].contains(state) {
            errors[doorID] = "Can't reach Home Assistant"
        }
        if state == "garage_offline" { errors[garageID] = "Can't reach Home Assistant" }
        if state == "auth_failed" { errors[panelID] = "Signed out: sign in again"; errors[doorID] = errors[panelID] }
        if state == "door_bad_entity" { errors[doorID] = "Not found: check the entity" }
        var result = AlarmFetchResult(entityID: panelID, lockID: state == "no_door" ? "" : doorID,
            lockName: state == "long_names" ? "Main entrance beside the garage" : "Front Door",
            garageID: garageState == nil ? "" : garageID,
            readings: readings, errors: errors, garageCommandFailure: garageFailure(state, readings: readings),
            houseIDs: houseIDs).snapshot(now: now, zone: zone, locale: Locale(identifier: "en_US"))
        if ["pending_arm", "failed_arm", "failed_arm_deck", "pending_door", "triggered_pending_door", "failed_door", "interrupted"].contains(state) {
            let isDoor = state.hasSuffix("_door")
            result = alarmApplyingOperation(result, AlarmOperation(entityID: isDoor ? doorID : panelID,
                action: isDoor ? "unlock" : "armHome", startedAt: now,
                error: state.hasPrefix("failed_") ? "Service rejected: check Home Assistant"
                    : state == "interrupted" ? "Update interrupted · Refresh to check" : nil))
        }
        // An empty scope/revision renders the production controls as inert native labels.
        #if DEBUG
        result = held(result)
        if ProcessInfo.processInfo.arguments.contains("-parityKeyOrigins") { return withOrigins(result) }
        #endif
        return result
    }

    #if DEBUG
    /// `-parityHeldArm 12` or `24`: the Arm keys held after a Disarm (QA-532), with the longest time in that clock.
    /// `-parityNoHouse YES`: without the rail's table of house doors.
    private static func held(_ snapshot: AlarmSnapshot) -> AlarmSnapshot {
        var card = snapshot
        if UserDefaults.standard.bool(forKey: "parityNoHouse") { card.house = nil }
        guard let clock = UserDefaults.standard.string(forKey: "parityHeldArm"), card.actions.contains(where: \.isArm) else { return card }
        card.armDimmed = true
        card.armFrom = HearthTimeFormatter.shortTime(ISO8601DateFormatter().date(from: "2026-10-21T19:44:00Z")!,
                                                     locale: Locale(identifier: clock == "24" ? "en_GB" : "en_US"), timeZone: zone)
        return card
    }

    /// `-parityKeyOrigins`: the card's keys as the Home Screen has them, real Buttons and not labels, so a
    /// render or a frame check covers what ships. The in-app parity screen takes no taps, and the scope names
    /// no account, so nothing could be sent.
    static func withOrigins(_ snapshot: AlarmSnapshot) -> AlarmSnapshot {
        var live = snapshot
        live.requestScope = "parity"; live.alarmRevision = "parity"
        live.garage?.actionRevision = "parity"
        return live
    }
    #endif

    /// `garage_failed`: a Close that ended after the garage's reading, unconfirmed, through the
    /// same rule the live card applies (`garageCommandFailure`), so the row keeps it until a newer reading.
    private static func garageFailure(_ state: String, readings: [String: HaStateReading]) -> GarageCommandFailure? {
        #if DEBUG
        guard state == "garage_failed" else { return nil }
        let operation = DoorOperation(entityID: garageID, action: "close", startedAt: checked,
            endedAt: checked.addingTimeInterval(60), error: "Couldn't confirm · Refresh to check", delivered: true)
        return garageCommandFailure(operation, entityID: garageID, readings: readings, failures: [:])
        #else
        return nil
        #endif
    }

    /// Main, Deck and Pantry (the deck open since 8:36 AM in `failed_arm_deck` and `triggered_house`),
    /// after the garage's sensor when no garage cover has a row (`house_no_garage`).
    private static func houseReadings(_ state: String, into readings: inout [String: HaStateReading]) -> [String] {
        var doors = houseDoors.map { ($0.0, $0.1, $0.0.contains("deck") && ["failed_arm_deck", "triggered_house"].contains(state)) }
        if state == "house_no_garage" { doors.insert((garageSensorID, "Garage Door", false), at: 0) }
        for (id, name, open) in doors {
            readings[id] = reading(id, open ? "on" : "off", ["friendly_name": name, "device_class": "door"], old: false)
        }
        return doors.map(\.0)
    }

    /// Three minutes before `now`: "Open 3m".
    private static let recentChange = "2026-10-21T16:43:00Z"

    private static func reading(_ id: String, _ state: String, _ attributes: [String: Any], old: Bool,
                                changed: String? = nil) -> HaStateReading {
        let body: [String: Any] = ["entity_id": id, "state": state,
                                 "last_changed": changed ?? "2026-10-21T15:36:00Z", "attributes": attributes]
        return HaStateReading(entityID: id,
            json: String(data: try! JSONSerialization.data(withJSONObject: body), encoding: .utf8)!,
            checkedAt: old ? now.addingTimeInterval(-901) : checked)
    }
}
