import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore
@testable import HearthKit

/// A made-up Home Assistant with its own time, for running the production Goodnight. Commands change
/// it; `pause` stops the run right before a request leaves, as iOS does.
final class GoodnightHouse: @unchecked Sendable {
    struct Command: Equatable {
        let service: String
        let ids: [String]
        let at: TimeInterval
        /// Since the last reading that covers it.
        let readAge: TimeInterval
    }

    /// 22:00 UTC.
    static let tap = Date(timeIntervalSince1970: 1_799_964_000)
    static let garage = "cover.test_garage", door = "lock.test_door", panel = "alarm_control_panel.test"

    private let lock = NSRecursiveLock()
    private let instant = ContinuousClock().now
    private var wall: TimeInterval = 0
    private var continuous: TimeInterval = 0
    private var states: [(id: String, state: String, more: String)]
    private var closingUntil: [String: TimeInterval] = [:]
    private var armed: (from: TimeInterval, at: TimeInterval, as: String)?
    private var lastRead: [String: TimeInterval] = [:]
    private var _paths: [String] = []
    private var _answered: [String] = []
    private var asked = 0
    private var _commands: [Command] = []
    private var _record: ActionHistoryRecord?

    /// How long each answer takes.
    var latency: TimeInterval = 0.2
    /// How long a garage takes to close.
    var closing: TimeInterval = 12
    /// How long the alarm says `arming` before it is armed, and what it then becomes (nil: as asked).
    var exitDelay: TimeInterval = 0
    var endsAs: String?
    /// How long after its request an Arm reaches the panel.
    var armLands: TimeInterval = 0
    /// Runs while a request is on its way, once Home Assistant has it.
    var onItsWay: (@Sendable (String) async -> Void)?
    /// Runs right before request n leaves (before the last check); a stopped request counts too.
    var before: (@Sendable (Int) async -> Void)?
    /// The status a path answers instead; the command isn't done.
    var status: [String: Int] = [:]
    /// Signed in, with a sign-in that renews, not a pasted token.
    var signedIn = false
    /// Home Assistant doesn't accept that sign-in any more.
    var renewalRefused = false
    /// It gives its first token, then can't be renewed just now, which says nothing about the sign-in.
    var renewalUnavailable = false
    /// Accepted, but nothing happens.
    var ignored: Set<String> = []
    /// What a light becomes when it is switched off, if not `off`.
    var offAs: [String: String] = [:]
    /// What a light takes along when it is switched off (a group nothing marks as one), and to what state.
    var along: [String: [String]] = [:]
    var alongState = "off"
    /// false: the run is cancelled in its next wait.
    var wakes: @Sendable () -> Bool = { true }
    /// The whole `/api/states` reply, in place of the house's.
    var statesReply: String?

    init(_ states: [(id: String, state: String, more: String)] = GoodnightHouse.usual) { self.states = states }

    static func light(_ id: String, _ state: String = "on", _ more: String = "") -> (id: String, state: String, more: String) {
        ("light.\(id)", state, more)
    }
    static func cover(_ id: String, _ state: String, name: String = "Test garage") -> (id: String, state: String, more: String) {
        (id, state, #","device_class":"garage","supported_features":15,"friendly_name":"\#(name)""#)
    }
    static let secure = [(id: door, state: "unlocked", more: ""), (id: panel, state: "disarmed", more: #","supported_features":7"#)]
    static let usual = [cover(garage, "open"), light("test_lamp"), light("test_spot")] + secure

    var paths: [String] { lock.withLock { _paths } }
    var commands: [Command] { lock.withLock { _commands } }
    var record: ActionHistoryRecord? { lock.withLock { _record } }
    /// The alarm as a later reading of Hearth's finds it.
    var alarmReading: HaStateReading {
        let json = lock.withLock { row(states.first { $0.id == Self.panel }!) }
        return HaStateReading(entityID: Self.panel, json: json, checkedAt: clock().now)
    }
    /// The alarm is on, or an Arm that arrived at Home Assistant is still to reach the panel.
    var isArmed: Bool { lock.withLock { armed != nil } }
    var elapsed: TimeInterval { lock.withLock { continuous } }
    func services() -> [String] { commands.map(\.service) }

    func pass(_ seconds: TimeInterval) { pass(wall: seconds, continuous: seconds) }
    func pass(wall: TimeInterval, continuous: TimeInterval) {
        lock.withLock { self.wall += wall; self.continuous += continuous }
    }

    /// While true, Goodnight's own waits pass no time: a card beside it gets its request out in its own time.
    private var held = false
    /// Whether Goodnight itself has read the panel after its Arm; the card's own readings don't count.
    var readAfterArm: Bool {
        lock.withLock { _answered.lastIndex(of: "/api/services/alarm_control_panel/alarm_arm_night").map { _answered[$0...].contains("/api/states/" + Self.panel) } ?? false }
    }
    func hold(_ on: Bool) { lock.withLock { held = on } }

    /// For a test that measures real time: until this Mac answers short waits in time again. With every test started at
    /// once, a limit of 2 s ends after 5. A Mac that never gets quiet is measured all the same.
    static func quietMac() async {
        let end = ContinuousClock.now + .seconds(120)
        var inTime = 0
        while inTime < 5, ContinuousClock.now < end {
            let began = ContinuousClock.now
            try? await Task.sleep(for: .milliseconds(50))
            inTime = ContinuousClock.now - began < .milliseconds(250) ? inTime + 1 : 0
        }
    }

    /// Someone else changes a device.
    func set(_ id: String, _ state: String) {
        lock.withLock {
            if id == Self.panel { armed = nil }
            closingUntil[id] = nil
            states = states.map { $0.id == id ? ($0.id, state, $0.more) : $0 }
        }
    }

    /// A device's row changes as a whole, comes back, or is gone from Home Assistant.
    func replace(_ id: String, _ state: String, _ more: String) {
        lock.withLock { states = states.filter { $0.id != id } + [(id, state, more)] }
    }
    func leave(_ id: String) { lock.withLock { states = states.filter { $0.id != id } } }

    func clock() -> GoodnightClock {
        GoodnightClock(now: { self.lock.withLock { (Self.tap.addingTimeInterval(self.wall), self.instant.advanced(by: .seconds(self.continuous))) } })
    }

    /// `chosen` false: the person never chose Doors, so the house's own count.
    func haConfig(doors: [String] = [], garage: String? = GoodnightHouse.garage, lock: String = GoodnightHouse.door,
                  panel: String = GoodnightHouse.panel, chosen: Bool = true) -> HaConfig {
        HaConfig(baseUrl: "https://home.invalid", token: signedIn ? "" : "inert", entityId: panel, refreshToken: signedIn ? "inert" : "", lockId: lock,
                 doorIdsJson: "[" + doors.map { #""\#($0)""# }.joined(separator: ",") + "]", doorsChosen: chosen, garageId: garage ?? "")
    }

    func run(_ config: GoodnightConfig = GoodnightConfig(enabled: true), ha: HaConfig? = nil, clock: GoodnightClock? = nil,
             latest: (@Sendable () -> GoodnightConfig)? = nil, ours: @escaping @Sendable () -> Bool = { true },
             commanded: @escaping @Sendable (String, Date) throws -> PersonCommand? = { _, _ in nil },
             arms: HaStateStore? = nil, open: @escaping @Sendable ([String]) async -> Void = { _ in },
             watch: GoodnightGarageWatch = GoodnightGarageWatch(), willArm: @Sendable () async -> Void = {},
             willLock: @Sendable () async -> Void = {}) async -> GoodnightResult {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let ha = ha ?? haConfig()
        let client = client(ha, asking: {
            // Counted here, not by `paths`: a request stopped at the last check never gets there.
            let hook = self.lock.withLock { () -> ((@Sendable (Int) async -> Void)?, Int) in
                defer { self.asked += 1 }
                return (self.before, self.asked)
            }
            await hook.0?(hook.1)
        }, answered: { path in self.lock.withLock { self._answered.append(path) } })
        return await GoodnightRuntime.run(config: config, haConfig: ha, clock: clock ?? self.clock(), latest: latest, ours: ours, commanded: commanded, arms: arms, open: open, watch: watch, willArm: willArm, willLock: willLock, client: client,
                                          calendar: calendar, sleep: {
                                              while self.lock.withLock({ self.held }) { try await Task.sleep(for: .milliseconds(1)) }
                                              guard self.wakes() else { throw CancellationError() }
                                              self.pass($0)
                                          },
                                          record: { record, _ in self.lock.withLock { self._record = record } })
    }

    private final class Given: @unchecked Sendable {
        private let lock = NSLock()
        private var any = false
        func first() -> Bool { lock.withLock { defer { any = true }; return !any } }
    }

    /// Home Assistant as one of Hearth's processes reaches it. `asking` runs right before a request leaves.
    func client(_ ha: HaConfig, asking: @escaping @Sendable () async -> Void = {}, answered: @escaping @Sendable (String) -> Void = { _ in }) -> HaClient {
        let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            let answer = try self.answer($0)
            await self.lock.withLock { self.onItsWay }?($0.url!.path)
            answered($0.url!.path)
            return answer
        }
        guard signedIn else { return HaClient(ha, tokenProvider: { await asking(); return "inert" }, transport: transport) }
        let refused = renewalRefused, unavailable = renewalUnavailable, given = Given()
        let auth = HaAuth(renew: { _, _ in
            guard !refused else { throw HaError(HaClientText.signedOut, code: 400) }
            guard given.first() || !unavailable else { throw HaError(HaClientText.unavailable, code: 502) }
            return HaTokens(access: UUID().uuidString, expiresAt: .greatestFiniteMagnitude, refresh: nil)
        }, nowMilliseconds: { 0 })
        return HaClient(ha, auth: auth, transport: transport)
    }

    private func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        try lock.withLock {
            let path = request.url!.path
            _paths.append(path)
            defer { pass(latency) }
            var code = status[path] ?? 200
            var reply = "[]"
            if path.hasPrefix("/api/services/") {
                let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
                // As Home Assistant takes it: one entity, or several with commas between.
                let ids = (body["entity_id"] as! String).components(separatedBy: ",")
                let read = lastRead[ids[0]] ?? lastRead["all"]
                _commands.append(Command(service: String(path.dropFirst(14)), ids: ids, at: continuous,
                                         readAge: read.map { continuous - $0 } ?? .infinity))
                if code < 400 || code >= 500 { ids.filter { !ignored.contains($0) }.forEach { apply(path, $0) } }
            } else if path == "/api/states" {
                reply = statesReply ?? "[" + states.map(row).joined(separator: ",") + "]"
                lastRead["all"] = continuous + latency
            } else {
                let id = String(path.dropFirst("/api/states/".count))
                if let state = states.first(where: { $0.id == id }) { reply = row(state) } else { code = 404 }
                lastRead[id] = continuous + latency
            }
            return (Data(reply.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func apply(_ path: String, _ id: String) {
        if path.hasSuffix("alarm_disarm") {
            if armed.map({ continuous >= $0.from }) == true { armed = nil }
            states = states.map { $0.id == id ? ($0.id, "disarmed", $0.more) : $0 }
            return
        }
        let new = path.hasSuffix("turn_off") ? "off" : path.hasSuffix("lock/lock") ? "locked"
            : path.hasSuffix("arm_night") ? "armed_night" : path.hasSuffix("arm_home") ? "armed_home" : "closing"
        if new.hasPrefix("armed_") {
            armed = (continuous + armLands, continuous + armLands + exitDelay, endsAs ?? new)
            return
        }
        if new == "closing" { closingUntil[id] = continuous + closing }
        let taken = new == "off" ? along[id] ?? [] : []
        states = states.map { $0.id == id ? ($0.id, new == "off" ? offAs[id] ?? new : new, $0.more) : taken.contains($0.id) ? ($0.id, alongState, $0.more) : $0 }
    }

    private func row(_ entity: (id: String, state: String, more: String)) -> String {
        let shut = closingUntil[entity.id].map { continuous >= $0 } ?? false
        let alarm = entity.id == Self.panel ? armed.flatMap { continuous < $0.from ? nil : continuous >= $0.at ? $0.as : "arming" } : nil
        return #"{"entity_id":"\#(entity.id)","state":"\#(alarm ?? (shut ? "closed" : entity.state))","attributes":{"x":0\#(entity.more)}}"#
    }
}
