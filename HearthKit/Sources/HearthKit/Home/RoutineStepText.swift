import Foundation

/// How the Routines page shows one step of a routine, from the device's entity id.
public enum RoutineStepText {
    /// The step's name: a light or a garage with what happens to it, a lock or the alarm by its device.
    public static func name(_ entityID: String) -> String {
        guard let (kind, device) = parts(entityID) else { return entityID }
        switch kind {
        case "light": return "\(device) off"
        case "cover": return "Close \(device)"
        case "alarm_control_panel": return "Alarm"
        default: return device
        }
    }

    /// The symbol beside the name. It is chosen from words, and the name alone doesn't have them all.
    public static func symbol(_ entityID: String) -> String {
        let words = symbolWords(entityID).lowercased()
        if words.contains("off") { return "lightbulb.fill" }
        if words.contains("close") { return "door.garage.closed" }
        if words.contains("lock") { return "lock.fill" }
        if words.contains("arm") { return "shield.fill" }
        return "square.fill"
    }

    private static func symbolWords(_ entityID: String) -> String {
        guard let (kind, device) = parts(entityID) else { return entityID }
        switch kind {
        case "lock": return "Lock \(device)"
        case "alarm_control_panel": return "Arm night"
        default: return name(entityID)
        }
    }

    /// "cover.garage_1" → ("cover", "Garage").
    private static func parts(_ entityID: String) -> (kind: String, device: String)? {
        let parts = entityID.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        let device = String(parts[1]).replacingOccurrences(of: "_\\d+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
        return (String(parts[0]), device)
    }
}
