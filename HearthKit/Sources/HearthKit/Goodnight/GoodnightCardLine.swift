import Foundation

/// A Disarm has stopped a Goodnight: the Alarm card says so under "Disarmed" while a door isn't known to be locked or shut.
public struct GoodnightStopMark: Codable, Equatable, Sendable {
    /// The card says it at most this long.
    static let shownFor: TimeInterval = 30 * 60

    /// The run that was stopped.
    let run: String
    let at: Date
    /// What that run left: the garages it didn't see shut, and whether it didn't see the front door locked. nil: it hasn't said so, and never
    /// will if iOS ended Hearth. Then nobody knows, and both count.
    var garages: [String]?
    var lock: Bool?
    /// What it left has read locked and shut since then. What happens to the doors later is no longer about that Goodnight.
    var isOver = false

    init(run: String, at: Date, garages: [String]? = nil, lock: Bool? = nil) { self.run = run; self.at = at; self.garages = garages; self.lock = lock }

    func isShown(at now: Date) -> Bool {
        let age = now.timeIntervalSince(at)
        return !isOver && age >= 0 && age < Self.shownFor
    }

    /// Only readings from after the Disarm count, and a door that wasn't read isn't known to be secure. A garage the card never reads isn't waited for.
    func settled(by readings: [String: HaStateReading], config: HaConfig?) -> GoodnightStopMark {
        guard !isOver, let config else { return self }
        func reads(_ id: String, _ state: String) -> Bool {
            readings[id].flatMap { $0.checkedAt > at ? alarmObservation($0, entityID: id)?.state : nil } == state
        }
        var next = self
        let chosen = [garageSelectedID(config)].compactMap { $0 }, known = Set(chosen + alarmHouseDoorIDs(config))
        let waitsForLock = config.hasLock && lock ?? true
        next.isOver = (!waitsForLock || reads(config.lockId, "locked"))
            && (garages ?? chosen).filter(known.contains).allSatisfy { reads($0, "closed") }
        return next
    }
}

extension HaStoreSnapshot {
    /// What stands under "Disarmed" in place of the time; nil: the time. Not beside a command of the alarm's or the front door's, whose words come first, and not when
    /// the alarm can't be read or says anything else.
    func goodnightStopLine(under card: AlarmSnapshot, at now: Date) -> String? {
        guard goodnightStopped?.isShown(at: now) == true, card.operation == nil, card.error == nil, !card.stale, !card.setup,
              let id = config?.entityId, let panel = readings[id].flatMap({ alarmObservation($0, entityID: id) }), panel.state == "disarmed" else { return nil }
        return ([GoodnightStopText.title] + (card.doorSelected ? [] : [GoodnightStopText.checkDoors])).joined(separator: "\n")
    }
}

extension HaStateStore {
    /// The run is over. `stop`: what it says about its Arm; without a certain Disarm it wasn't stopped after all.
    func noteGoodnightStop(_ run: String, _ stop: GoodnightStop?, now: Date = .now) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            let before = state.goodnightStopped
            if let stop, stop.isCertain {
                // The card's Disarm has marked it already, at its own time.
                state.goodnightStopped = GoodnightStopMark(run: run, at: before.flatMap { $0.run == run ? $0.at : nil } ?? now, garages: stop.garages, lock: stop.lock)
            } else if before?.run == run { state.goodnightStopped = nil }
            return (state.goodnightStopped != before, true)
        }
    }
}
