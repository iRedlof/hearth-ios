import Foundation

/// How a garage was at Goodnight's end, by the last look (QA-302).
public enum GoodnightGarageEnd: Sendable, Equatable {
    case shut, closing
    /// Open, after a command of Hearth's.
    case stillOpen
    /// Open, and Goodnight sent nothing to it.
    case leftOpen
    /// It couldn't be read, so nothing was sent.
    case unread
    /// It was on its way, or a Close may have arrived, and the last look said nothing.
    case unconfirmed
    /// The Close was refused, or it couldn't be sent in time.
    case notSent
    /// Somebody disarmed first, so nothing was sent.
    case stopped
}

/// One garage of a Goodnight run.
public struct GoodnightGarage: Sendable, Equatable {
    public let id: String
    public internal(set) var name: String
    /// A garage door, or the one chosen in the Garage setting: any other cover is always called by its name.
    public internal(set) var isGarage: Bool
    public internal(set) var end: GoodnightGarageEnd
    /// Its end when a later look says nothing.
    let unseen: GoodnightGarageEnd
    /// A command of Hearth's may be on its way to it.
    let commanded: Bool
    var looks: Looks

    enum Looks: Sendable { case none, once, untilShut }

    init(id: String, name: String, isGarage: Bool, end: GoodnightGarageEnd, looks: Looks, commanded: Bool = false) {
        self.id = id; self.name = name; self.isGarage = isGarage; self.end = end; self.unseen = end
        self.looks = looks; self.commanded = commanded
    }

    /// After a later look; nil: it said nothing. What it read before that look isn't how it ended, but what it is
    /// called stays, unless this look says it: it may be the first one with an answer.
    func seen(_ state: String?, name: String? = nil, isGarage: Bool? = nil) -> GoodnightGarage {
        var garage = self
        garage.name = name ?? self.name
        garage.isGarage = isGarage ?? self.isGarage
        garage.end = switch state {
        case "closed": .shut
        case "closing": .closing
        case "open", "opening": commanded ? .stillOpen : .leftOpen
        default: unseen
        }
        if garage.end == .shut || looks == .once { garage.looks = .none }
        return garage
    }

    /// What Goodnight says about it; nil: it is shut. Never "didn't close": a slow door may still be moving when a
    /// run ends.
    func sentence(alone: Bool) -> String? {
        let plain = alone && isGarage
        let subject = plain ? "The garage" : name, object = plain ? "the garage" : name
        return switch end {
        case .shut: nil
        case .closing: "\(subject) was still closing. Check that it shut."
        case .stillOpen: "\(subject) was still open. Check that it shut."
        case .leftOpen: "\(subject) is open, and Hearth didn't close it."
        case .unread: "Couldn't check \(object). Look at it."
        case .unconfirmed: "Couldn't confirm \(object) closed. Look at it."
        case .notSent: "\(subject) didn't get the Close. Look at it."
        case .stopped: nil      // named with the other steps that weren't done
        }
    }
    /// Its name in the list of what wasn't done.
    func short(alone: Bool) -> String { alone && isGarage ? "garage" : name }
}

/// Goodnight's garage step: reads each garage, sends one Close only to one that reads open, and looks again later.
struct GoodnightGarages: Sendable {
    /// No garage is read or closed later than this after the step began: Lock and Arm come after it.
    static let stepLimit: TimeInterval = 10
    /// Looked at again until this long after Goodnight began: iOS gives an action about 30 s for everything.
    static let looksUntil: TimeInterval = 25
    static let looks = 10

    typealias Moment = (Date, ContinuousClock.Instant)
    private typealias Reading = (state: String, name: String?, isGarage: Bool)

    let client: HaClient
    let store: HaStateStore?
    /// The garage chosen in the Garage setting.
    let chosen: String?
    /// When Goodnight began.
    let started: Moment
    let readLimit: TimeInterval
    let disarms: GoodnightDisarmWatch
    /// Looks whether the panel was disarmed meanwhile.
    let look: @Sendable () async -> Void
    let clock: @Sendable () -> Moment
    let wait: @Sendable () async throws -> Void

    /// One after another; none stops the next.
    func close(_ ids: [String]) async -> [GoodnightGarage] {
        let began = clock()
        var garages: [GoodnightGarage] = []
        for id in ids {
            if !garages.isEmpty { await look() }
            garages.append(await close(id, stepBegan: began))
        }
        return garages
    }

    private func close(_ id: String, stepBegan: Moment) async -> GoodnightGarage {
        let began = clock()
        guard disarms.mayGoOn else {
            return GoodnightGarage(id: id, name: doorFallbackName(id), isGarage: id == chosen, end: .stopped, looks: .none)
        }
        let step = WidgetDispatchClock(tap: began.0, now: clock, start: began.1)
        let reading = await read(id, within: Self.stepLimit - age(since: stepBegan))
        step.preflight(ended: clock().0)
        func garage(_ end: GoodnightGarageEnd, _ looks: GoodnightGarage.Looks, commanded: Bool = false) -> GoodnightGarage {
            GoodnightGarage(id: id, name: reading?.name ?? doorFallbackName(id),
                            isGarage: id == chosen || reading?.isGarage == true, end: end, looks: looks,
                            commanded: commanded)
        }
        switch reading?.state {
        // It gets no Close later either, whatever a later look says.
        case nil: return garage(.unread, .once)
        case "closed": return garage(.shut, .none)
        // The opener may be a toggle: a door on its way gets nothing.
        case "closing", "opening": return garage(.unconfirmed, .untilShut)
        default: break
        }
        switch await sendClose(id, inTime: {
            step.inTime(id: "goodnight") && age(since: stepBegan) <= Self.stepLimit
                && GoodnightRuntime.inArmLimit(since: started, now: clock()) && disarms.mayGoOn
        }) {
        case .left, .held: return garage(.unconfirmed, .untilShut, commanded: true)
        case .no: return disarms.mayGoOn ? garage(.notSent, .once) : garage(.stopped, .none)
        }
    }

    /// The one Close. Right before the request leaves: the time, then no other command of Hearth's for this door, then
    /// the time again, because writing may have taken a while.
    private func sendClose(_ id: String, inTime: @escaping @Sendable () -> Bool) async -> GoodnightSent {
        guard let store else { return .no }
        let run = GoodnightCloseRun()
        let gate = GoodnightCloseGate(door: store.doorServiceGate(entityID: id, waits: false)) {
            guard let free = try? store.claimGoodnightClose(id, now: clock().0) else { return false }     // unreadable: nothing is sent
            guard free else { run.state = .held; return false }
            guard inTime() else { return false }
            run.state = .left
            return true
        }
        do {
            try await client.callService(domain: "cover", service: "close_cover", entityId: id, isAuthorized: inTime, serviceGate: gate)
            return .left
        } catch is HaDoorBusy {
            return .held
        } catch {
            return run.state == .left && armRefused(error) ? .no : run.state
        }
    }

    /// Whether there is a garage to look at, and time for it.
    func canLook(_ garages: [GoodnightGarage]) -> Bool {
        garages.contains { $0.looks != .none } && timeLeft > 0
    }

    /// Reads those on their way again until they are shut, and the others that aren't shut once. Sends nothing.
    func lookAgain(_ garages: [GoodnightGarage]) async -> [GoodnightGarage] {
        var garages = garages
        for _ in 0..<Self.looks where canLook(garages) {
            do { try await wait() } catch { return garages.map { $0.looks == .none ? $0 : $0.seen(nil) } }
            for index in garages.indices where garages[index].looks != .none {
                guard timeLeft > 0 else { return garages }
                let id = garages[index].id, reading = await read(id, within: timeLeft)
                garages[index] = garages[index].seen(reading?.state, name: reading?.name,
                                                     isGarage: reading.map { id == chosen || $0.isGarage })
            }
        }
        return garages
    }

    private var timeLeft: TimeInterval { Self.looksUntil - age(since: started) }

    /// By the clock that has moved on more.
    private func age(since moment: Moment) -> TimeInterval {
        let now = clock(), steady = moment.1.duration(to: now.1).components
        return max(now.0.timeIntervalSince(moment.0), Double(steady.seconds) + Double(steady.attoseconds) / 1e18)
    }

    /// nil: no answer in time, another entity's, or one that doesn't say how the door is.
    private func read(_ id: String, within limit: TimeInterval) async -> Reading? {
        await withinTimeLimit(min(readLimit, limit)) {
            guard let json = try? await client.stateJson(id),     // a failed read is the answer "not known"; it is told
                  let row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                  row["entity_id"] as? String == id, let state = row["state"] as? String,
                  ["open", "opening", "closing", "closed"].contains(state) else { return nil }
            let attributes = row["attributes"] as? [String: Any]
            let name = (attributes?["friendly_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return (state, name, attributes?["device_class"] as? String == "garage")
        }
    }
}

private enum GoodnightSent: Sendable {
    /// The request was let go: it may have arrived.
    case left
    /// Another command of Hearth's is on its way to this door.
    case held
    case no
}

private final class GoodnightCloseRun: @unchecked Sendable {
    private let lock = NSLock()
    private var value = GoodnightSent.no
    var state: GoodnightSent {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// The door's own gate, which asks `mayLeave` once, right before the request leaves (`HaClient` asks its own check twice).
private struct GoodnightCloseGate: HaServiceGate {
    let door: HaDoorServiceGate
    let mayLeave: @Sendable () -> Bool

    func dispatch<T: Sendable>(isAuthorized: @Sendable () -> Bool, body: @Sendable () async throws -> T) async throws -> T {
        try await door.dispatch(isAuthorized: { isAuthorized() && mayLeave() }, body: body)
    }
}
