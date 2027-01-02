import Foundation

/// What Hearth says at once when a Disarm has stopped a running Goodnight. Every word of it is here.
enum GoodnightStopText {
    static let title = "Goodnight stopped"
    /// Only the alarm was left. Nothing about how that Disarm ended: one from the card may not have got there, or may fail.
    static let onlyAlarm = "Disarm was used, so Hearth didn't arm the alarm."
    /// On the card, without a front door chosen in Hearth.
    static let checkDoors = "Check the doors"
    /// Two garages are called by their names, more of them like this.
    private static let garages = "the garage doors"
    private static let namedGarages = 2
    private static let frontDoor = "the front door"

    /// The front door by its own name, unless that only says "front door" or there is none.
    static func lock(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["", "front door", "front door lock"].contains(name.lowercased()) ? frontDoor : name
    }

    /// The same in a list: "front door".
    static func listed(_ lock: String) -> String { lock == frontDoor ? String(frontDoor.dropFirst("the ".count)) : lock }
    static func unsureLock(_ lock: String) -> String { "Couldn't confirm \(lock) locked. Check it." }
    static func unsureGarage(_ garage: String) -> String { "Couldn't confirm \(garage) closed. Check it." }

    /// The doors Hearth didn't lock or close come first, then those nobody saw locked or shut. nil: there are none.
    static func doors(undone: GoodnightDoors, unsure: GoodnightDoors) -> String? {
        let count = undone.count + unsure.count
        guard count > 0 else { return nil }
        let didnt = [undone.lock.map { "lock \($0)" }, garages(undone.garages, "or").map { "close \($0)" }].compactMap { $0 }
        let confirm = [unsure.lock.map { "\($0) locked" }, garages(unsure.garages, "and").map { "\($0) closed" }].compactMap { $0 }
        // "lock the front door, or close Cellar or Shed"
        let or = undone.garages.count == namedGarages ? ", or " : " or "
        var said = didnt.isEmpty ? "" : "Hearth didn't " + didnt.joined(separator: or)
        if !confirm.isEmpty { said += (said.isEmpty ? "Couldn't" : " and couldn't") + " confirm " + confirm.joined(separator: " and ") }
        return said + ". Check " + (count == 1 ? "it." : count == 2 ? "both." : "them.")
    }

    private static func garages(_ names: [String], _ word: String) -> String? {
        guard !names.isEmpty else { return nil }
        return names.count > namedGarages ? garages : names.joined(separator: " \(word) ")
    }
}

/// The front door and the garages of one Goodnight, as a sentence names them.
struct GoodnightDoors: Equatable {
    var lock: String?
    var garages: [String] = []
    var count: Int { (lock == nil ? 0 : 1) + garages.count }
}

/// What Goodnight's notice says when its Arm was held back.
public struct GoodnightStop: Codable, Equatable, Sendable {
    /// Somebody disarmed; false: nobody can say whether somebody did.
    public let isCertain: Bool
    /// The sentence about the doors; nil: none has to be looked at.
    public let doors: String?
    /// The garages not seen shut. nil: kept before the card asked for them. It has to stay optional, or such a notice can't be read, and
    /// with it all the others. So does the next one.
    public var garages: [String]?
    /// The front door wasn't seen locked.
    public var lock: Bool?
}

extension GoodnightResult {
    /// nil: its Arm wasn't held back. `lockName`: as chosen in Hearth.
    func stop(lockName: String) -> GoodnightStop? {
        guard arm == .stopped || arm == .unsure else { return nil }
        func names(_ ends: Set<GoodnightGarageEnd>) -> [String] {
            garages.filter { ends.contains($0.end) }.map { garages.count == 1 && $0.isGarage ? "the garage" : $0.name }
        }
        let door = locked ? nil : GoodnightStopText.lock(lockName)
        // Nothing of this Goodnight's reached these, or the home refused it.
        let undone = GoodnightDoors(lock: lockStopped ? door : nil, garages: names([.stopped, .unread, .notSent, .leftOpen]))
        let unsure = GoodnightDoors(lock: lockStopped ? nil : door, garages: names([.closing, .stillOpen, .unconfirmed]))
        return GoodnightStop(isCertain: arm == .stopped, doors: GoodnightStopText.doors(undone: undone, unsure: unsure),
                             garages: garages.filter { $0.end != .shut }.map(\.id), lock: !locked)
    }
}
