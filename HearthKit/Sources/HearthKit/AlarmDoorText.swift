import Foundation

/// The front-door row's second and third lines, as both apps word them.
///
/// A last-known value says so beside its time ("Last known · 9:41 AM"). A door whose entity is
/// gone says that ("Not found") and where to fix it ("Pick another in Settings") instead of a
/// stale "Locked".
extension AlarmSnapshot {
    /// The selected door's entity can't be found: only Settings can put it right.
    public var doorMissing: Bool {
        doorSelected && doorError.map { beaconNeedsSettings($0) && !beaconNeedsSignIn($0) } == true
    }

    /// The row's second line: "Locked", or for a missing entity the error's own word ("Not found").
    public var doorStatusWord: String {
        guard doorMissing, let doorError else { return doorState }
        return doorError.components(separatedBy: AlarmDoorText.errorSeparator).first ?? doorError
    }

    /// The row's third line: "since 8:36 AM", "Last known · 9:41 AM", or the way to fix a missing door.
    public var doorDetailLine: String? {
        if doorMissing { return AlarmDoorText.pickAnother }
        guard let doorSince else { return nil }
        guard doorStale else { return doorSince }
        let time = doorSince.hasPrefix(GarageText.lastCheckedPrefix)
            ? String(doorSince.dropFirst(GarageText.lastCheckedPrefix.count)) : doorSince
        return AlarmDoorText.lastKnown + GarageText.separator + time
    }
}

extension AlarmSnapshot {
    /// The compact row's one status line, longest first, with the same words as the single row's
    /// second and third lines: "Not found · Pick another in Settings", "Locked · Last known · 9:41 AM",
    /// "Locked · since 8:36 AM", each falling back to shorter forms and last to the status alone.
    public var doorCompactStatusLines: [String] {
        guard doorMissing else {
            let lines = alarmDoorStatusLines(state: doorStatusWord, since: doorSince, stale: doorStale)
            // Last known without a failed reading: an Unlock that isn't confirmed. Where there is no room, "Locked" is what goes.
            return doorStale && doorError == nil ? lines.dropLast() + [AlarmDoorText.lastKnown] : lines
        }
        return [doorStatusWord + GarageText.separator + AlarmDoorText.pickAnother, doorStatusWord]
    }
}

public enum AlarmDoorText {
    public static let lastKnown = "Last known"
    public static let pickAnother = "Pick another in Settings"
    /// "Not found: check the entity" → "Not found".
    static let errorSeparator = ":"
}
