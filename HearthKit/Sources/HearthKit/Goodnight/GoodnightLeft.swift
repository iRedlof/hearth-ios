import Foundation

/// What a Goodnight that a Disarm stopped left, for its page. A door goes once it was read locked or shut, the alarm once it was read armed.
public struct GoodnightLeft: Codable, Equatable, Sendable {
    struct Door: Codable, Equatable, Sendable {
        let id: String
        /// In the list of what wasn't done; nil: it has a sentence of its own, as nobody saw how it ended.
        let name: String?
        let sentence: String?
    }

    /// Only a door read after this counts.
    let endedAt: Date
    private(set) var doors: [Door]
    let lights: Bool
    private(set) var alarm = true

    init(_ result: GoodnightResult, home: HaConfig?, endedAt: Date) {
        let lock = GoodnightStopText.lock(home?.lockName ?? ""), alone = result.garages.count == 1
        let front = result.locked ? nil : Door(id: home?.lockId ?? "", name: result.lockStopped ? GoodnightStopText.listed(lock) : nil,
                                               sentence: result.lockStopped ? nil : GoodnightStopText.unsureLock(lock))
        doors = [front].compactMap { $0 } + result.garages.filter { $0.end != .shut }.map { garage in
            let name = garage.short(alone: alone), isUnsure = garage.end == .unconfirmed
            return Door(id: garage.id, name: garage.end == .stopped ? name : nil,
                        sentence: isUnsure ? GoodnightStopText.unsureGarage(alone && garage.isGarage ? "the " + name : name) : garage.sentence(alone: alone))
        }
        lights = result.lightsStopped
        self.endedAt = endedAt
    }

    /// Lights alone are nothing anybody has to look at.
    var isDone: Bool { doors.isEmpty && !alarm }

    var words: String {
        let names = doors.compactMap(\.name) + (lights ? ["lights"] : []) + (alarm ? ["alarm"] : [])
        return (["A Disarm stopped it."] + (names.isEmpty ? [] : ["Not done: \(names.joined(separator: ", "))."]) + doors.compactMap(\.sentence))
            .joined(separator: " ")
    }

    var alarmArmed: GoodnightLeft {
        var next = self
        next.alarm = false
        return next
    }

    /// `read`: a door's state and when it was read; nil: it wasn't.
    func afterDoors(_ read: (_ id: String) -> (state: String, at: Date)?) -> GoodnightLeft {
        var next = self
        next.doors = doors.filter { door in
            guard let (state, at) = read(door.id), at > endedAt else { return true }
            return state != (door.id.hasPrefix("lock.") ? "locked" : "closed")
        }
        return next
    }
}
