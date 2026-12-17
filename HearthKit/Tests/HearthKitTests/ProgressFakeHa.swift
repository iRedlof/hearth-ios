import Foundation
@testable import HearthKit

/// A fake Home Assistant entity on a virtual clock, for the progress steps' executors: the state it
/// reports from each time on, every service call it receives, and whether it refuses them. `sleep`
/// moves the clock at once, so a 60 s window runs in microseconds. Never a real Home Assistant.
final class ProgressFakeHa: @unchecked Sendable {
    private let lock = NSLock()
    private var clock: TimeInterval = 0
    private var script: [(from: TimeInterval, state: String, lastChanged: TimeInterval)]
    private var sendLog: [String] = []
    private var readLog: [TimeInterval] = []
    private var sentMarks: [TimeInterval] = []
    private var sendTimes: [TimeInterval] = []
    let entityID: String
    let start: Date
    /// HA's own refusal (a 4xx reply) with this message.
    var refuse: String?
    /// A send that fails without HA's answer: a timeout, a lost connection, a 5xx (delivery unknown).
    /// The send's effect still applies (it may have reached HA), unless `sendErrorAppliesNot`.
    var sendError: Error?
    var sendErrorAppliesNot = false
    /// A refusal that still went through (HA timed out after acting): the send's effect applies.
    var appliesWhenRefused = false
    var failReadsBetween: ClosedRange<TimeInterval>?
    var current = true
    /// What a send makes the entity report from then on (a lock's "locking", then "locked").
    var onSend: ((TimeInterval) -> [(TimeInterval, String)])?

    init(entityID: String, initial: String, start: Date = Date(timeIntervalSince1970: 50_000)) {
        self.entityID = entityID; self.start = start
        script = [(0, initial, -600)]
    }

    var now: Date { lock.withLock { start.addingTimeInterval(clock) } }
    var elapsed: TimeInterval { lock.withLock { clock } }
    var sends: [String] { lock.withLock { sendLog } }
    var reads: [TimeInterval] { lock.withLock { readLog } }
    var sent: [TimeInterval] { lock.withLock { sentMarks } }
    /// When each service call arrived, on the virtual clock.
    var sendClock: [TimeInterval] { lock.withLock { sendTimes } }

    /// From `time` on the entity reports `state` (its last_changed moves then).
    func at(_ time: TimeInterval, _ state: String) {
        lock.withLock {
            script.append((time, state, time))
            script.sort { $0.from < $1.from }
        }
    }

    func advance(_ seconds: TimeInterval) { lock.withLock { clock += seconds } }

    func reading() throws -> HaStateReading {
        try lock.withLock {
            readLog.append(clock)
            if let failing = failReadsBetween, failing.contains(clock) { throw HaError("Can't reach home") }
            let entry = script.last { $0.from <= clock } ?? script[0]
            let changed = ISO8601DateFormatter().string(from: start.addingTimeInterval(entry.lastChanged))
            let attributes = entityID.hasPrefix("cover.")
                ? "{\"device_class\":\"garage\",\"supported_features\":11,\"friendly_name\":\"Garage\"}"
                : "{\"friendly_name\":\"Front Door\"}"
            return HaStateReading(entityID: entityID,
                json: "{\"entity_id\":\"\(entityID)\",\"state\":\"\(entry.state)\",\"last_changed\":\"\(changed)\",\"attributes\":\(attributes)}",
                checkedAt: start.addingTimeInterval(clock))
        }
    }

    func send(_ service: String) throws {
        let (time, refused): (TimeInterval, String?) = lock.withLock {
            sendLog.append(service)
            sendTimes.append(clock)
            return (clock, refuse)
        }
        let failure: Error? = lock.withLock { sendError }
        let applies = failure.map { _ in !sendErrorAppliesNot } ?? (refused == nil || appliesWhenRefused)
        if applies {
            for (offset, state) in onSend?(time) ?? [] { at(time + offset, state) }
        }
        if let failure { throw failure }
        if let refused { throw HaError(refused, code: 400) }
    }

    func markSent() { lock.withLock { sentMarks.append(clock) } }
}
