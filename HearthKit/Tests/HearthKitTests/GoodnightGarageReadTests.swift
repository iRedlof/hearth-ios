import Foundation
import Testing
@testable import HearthKit

/// Goodnight reads a garage before it closes it, and says how it ended only from what it read afterwards (QA-302).
@Suite("Goodnight reads the garage (QA-302)")
struct GoodnightGarageReadTests {
    private static let close = "cover/close_cover", rest = ["lock/lock", "alarm_control_panel/alarm_arm_night"]
    private static let garage = "cover.garage", gate = "cover.gate"

    /// The wall clock, and one that can't be set.
    private final class Clocks: @unchecked Sendable {
        private let lock = NSLock()
        private var wall = Date(timeIntervalSinceReferenceDate: 800_000_000)
        private var steady = ContinuousClock().now
        private var requests = 0
        var now: (Date, ContinuousClock.Instant) { lock.withLock { (wall, steady) } }
        func pass(_ wallSeconds: Double, _ steadySeconds: Double? = nil) {
            lock.withLock { wall += wallSeconds; steady = steady.advanced(by: .seconds(steadySeconds ?? wallSeconds)) }
        }
        func request() -> Int { lock.withLock { requests += 1; return requests } }
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        var lines: [String] { lock.withLock { kept } }
        func add(_ line: String) { lock.withLock { kept.append(line) } }
    }

    /// `look` runs before each look at the garages; Lock and Arm have such pauses too, one each.
    private func goodnight(_ house: GoodnightTestHouse, doors: [String] = [], clocks: Clocks = Clocks(), recorded: Log = Log(), late: Double = 0,
                           store: HaStateStore?? = nil, garageRead: TimeInterval = 5,
                           beforeRequest: @escaping @Sendable () -> Void = {}, commandsDone: @escaping @Sendable () -> Void = {},
                           pause: Double = 2, look: @escaping @Sendable () throws -> Void = {}) async -> GoodnightResult {
        let list = "[" + doors.map { "\"\($0)\"" }.joined(separator: ",") + "]"
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test",
                              lockId: "lock.test_door", doorIdsJson: list, garageId: doors.isEmpty ? Self.garage : "")
        let done = Log()
        return await GoodnightRuntime.run(
            config: GoodnightConfig(enabled: true, armMode: .night), haConfig: config, now: clocks.now.0,
            injectedFetchState: { _ in clocks.pass(late); return ([], true) }, injectedRecord: { _ in recorded.add("record") },
            client: house.client(config, beforeRequest: beforeRequest), store: store ?? house.store, commandsDone: { done.add("done"); commandsDone() },
            garageRead: garageRead,
            wait: { clocks.pass(pause); if !done.lines.isEmpty { try look() } }, clock: { clocks.now })
    }

    // MARK: Before the Close

    @Test("Open: one Close, then read until it is shut")
    func open() async {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open", "open", "closing", "closed"]]), recorded = Log()
        let result = await goodnight(house, recorded: recorded)
        #expect(house.closed == [Self.garage])
        #expect(house.services == [Self.close] + Self.rest)
        #expect(result.garagesClosed)
        #expect(result.closing == "Goodnight completed successfully.")
        #expect(recorded.lines.count == 1)
    }

    @Test("Shut already: nothing is sent to it")
    func shut() async {
        let house = GoodnightTestHouse(garages: [Self.garage: ["closed"]])
        let result = await goodnight(house)
        #expect(house.services == Self.rest)
        #expect(result.closing == "Goodnight completed successfully.")
    }

    @Test("On its way: nothing is sent, and the last look says how it ended", arguments: [
        ("closing", "closed", "Goodnight completed successfully."),
        ("closing", "open", "The garage is open, and Hearth didn't close it."),
        ("opening", "open", "The garage is open, and Hearth didn't close it."),
        ("closing", "unavailable", "Couldn't confirm the garage closed. Look at it."),
        ("opening", "unknown", "Couldn't confirm the garage closed. Look at it."),
        ("opening", "closed", "Goodnight completed successfully."),
    ])
    func moving(first: String, last: String, words: String) async {
        let house = GoodnightTestHouse(garages: [Self.garage: [first, last]])
        let result = await goodnight(house)
        #expect(house.services == Self.rest)
        #expect(result.closing == words)
    }

    @Test("It can't be read: nothing is sent to it, the other steps go on, and it is told",
          arguments: ["unknown", "unavailable", "ajar", nil])
    func unread(state: String?) async {
        let house = GoodnightTestHouse(garages: state.map { [Self.garage: [$0]] } ?? [:]), recorded = Log()
        let result = await goodnight(house, recorded: recorded)
        #expect(house.services == Self.rest)
        #expect(result.locked && result.armed && !result.garagesClosed)
        #expect(result.closing == "Couldn't check the garage. Look at it.")
        #expect(recorded.lines.isEmpty)
    }

    // MARK: Never late

    /// The first request reads the garage, the second is the Close.
    @Test("Held up: one Close up to 10 s after the step began and 5 s after the reading, none later",
          arguments: [(1, 10.0, true), (1, 10.5, false), (2, 5, true), (2, 5.5, false)])
    func heldUp(request: Int, seconds: Double, sent: Bool) async {
        let clocks = Clocks(), house = GoodnightTestHouse(garages: [Self.garage: ["open"]])
        let result = await goodnight(house, clocks: clocks, beforeRequest: { if clocks.request() == request { clocks.pass(seconds) } })
        #expect(house.closed == (sent ? [Self.garage] : []))
        #expect(result.closing == (sent ? "The garage was still open. Check that it shut." : "The garage is open, and Hearth didn't close it."))
        #expect(result.locked && result.armed)
    }

    @Test("None leaves more than 2 min after Goodnight's start", arguments: [(120.0, true), (120.5, false)])
    func startLimit(late: Double, sent: Bool) async {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open"]])
        _ = await goodnight(house, late: late)
        #expect(house.closed == (sent ? [Self.garage] : []))
    }

    /// Two garages of three never answer: the third isn't asked any more in the step.
    @Test("Garages that don't answer: Lock and Arm still go in time")
    func silent() async {
        let ids = ["cover.one", "cover.two", "cover.three"], clocks = Clocks()
        let house = GoodnightTestHouse(garages: ["cover.three": ["open"]], silent: ["cover.one", "cover.two"])
        let result = await goodnight(house, doors: ids, clocks: clocks, garageRead: 1,
                                     beforeRequest: { if clocks.request() < 3 { clocks.pass(5) } })
        #expect(house.services == Self.rest)
        #expect(result.locked && result.armed)
        #expect(result.closing == "Couldn't check One. Look at it. Couldn't check Two. Look at it. cover.three name is open, and Hearth didn't close it.")
    }

    /// The app's own limit of 5 s, in real seconds: the step's 10 s alone would still take this answer. The front door
    /// refuses, so no later look follows.
    @Test("A garage that answers only after 8 s isn't waited for: unread, and no Close")
    func readLimit() async {
        let house = GoodnightTestHouse(refused: ["lock/lock"], garages: [Self.garage: ["open"]], answersAfter: [Self.garage: 8])
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test",
                              lockId: "lock.test_door", garageId: Self.garage)
        let result = await GoodnightRuntime.run(
            config: GoodnightConfig(enabled: true, armMode: .night), haConfig: config, now: Date(),
            injectedFetchState: { _ in ([], true) }, injectedRecord: { _ in },
            client: house.client(config), store: house.store, wait: {}, clock: GoodnightTestHouse.stoppedClock)
        #expect(house.closed.isEmpty)
        #expect(result.garages.map(\.end) == [.unread])
    }

    @Test("A clock moved back: none", arguments: [(-2.0, 0.0), (0, 15.5), (15.5, 0)])
    func clocks(wall: Double, steady: Double) async {
        let clocks = Clocks(), house = GoodnightTestHouse(garages: [Self.garage: ["open"]])
        _ = await goodnight(house, clocks: clocks, beforeRequest: { if clocks.request() == 1 { clocks.pass(wall, steady) } })
        #expect(house.closed.isEmpty)
    }

    // MARK: After the Close

    @Test("What the last look says", arguments: [
        (["open", "closing"], "The garage was still closing. Check that it shut."),
        (["open", "open"], "The garage was still open. Check that it shut."),
        (["open", "closing", "opening"], "The garage was still open. Check that it shut."),
        (["open", "closing", "unavailable"], "Couldn't confirm the garage closed. Look at it."),
        (["open", "unavailable"], "Couldn't confirm the garage closed. Look at it."),
        (["open", "unavailable", "closed"], "Goodnight completed successfully."),
    ])
    func lastLook(states: [String], words: String) async {
        let house = GoodnightTestHouse(garages: [Self.garage: states])
        let result = await goodnight(house)
        #expect(house.closed == [Self.garage], "once, whatever it reads")
        #expect(result.closing == words)
    }

    @Test("Still closing counts for the learned routine, still open doesn't", arguments: [("closing", 1), ("open", 0)])
    func learned(last: String, times: Int) async {
        let recorded = Log()
        _ = await goodnight(GoodnightTestHouse(garages: [Self.garage: ["open", last]]), recorded: recorded)
        #expect(recorded.lines.count == times)
    }

    @Test("Refused: told; an answer that is lost may have arrived", arguments: [true, false])
    func answers(refused: Bool) async {
        let house = GoodnightTestHouse(refused: refused ? [Self.close] : [], lost: refused ? [] : [Self.close],
                                       garages: [Self.garage: refused ? ["open", "unknown"] : ["open", "closed"]])
        let result = await goodnight(house)
        #expect(house.services == [Self.close] + Self.rest, "one Close")
        #expect(result.closing == (refused ? "The garage didn't get the Close. Look at it." : "Goodnight completed successfully."))
    }

    @Test("The looks come after every command, and end 25 s after the start")
    func looks() async {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open"]]), clocks = Clocks(), log = Log()
        _ = await goodnight(house, clocks: clocks, commandsDone: { log.add("done after \(house.services.count)") },
                            look: { clocks.pass(1); log.add("look") })
        #expect(log.lines == ["done after 3"] + Array(repeating: "look", count: 7))
    }

    @Test("At most ten looks, though the clock stands still")
    func tenLooks() async {
        let log = Log()
        _ = await goodnight(GoodnightTestHouse(garages: [Self.garage: ["open"]]), pause: 0, look: { log.add("look") })
        #expect(log.lines.count == 10)
    }

    @Test("Nothing to look at: the cards aren't drawn twice", arguments: ["closed"])
    func noLooks(state: String) async {
        let log = Log()
        _ = await goodnight(GoodnightTestHouse(garages: [Self.garage: [state]]), commandsDone: { log.add("done") }, look: { log.add("look") })
        #expect(log.lines.isEmpty)
    }

    @Test("iOS stops the looks: nobody knows how it ended")
    func stopped() async {
        let clocks = Clocks(), log = Log()
        let result = await goodnight(GoodnightTestHouse(garages: [Self.garage: ["open", "closing"]]), clocks: clocks, look: {
            log.add("look")
            if log.lines.count == 2 { throw CancellationError() }
        })
        #expect(result.closing == "Couldn't confirm the garage closed. Look at it.")
    }

    // MARK: No Close after another command of Hearth's

    /// A card's Close for `id`: running, or sent `ago` seconds before Goodnight.
    private func tapped(_ house: GoodnightTestHouse, _ id: String, ago: TimeInterval, ended: Bool, clocks: Clocks) throws {
        let store = HaStateStore(directory: house.directory, initialConfig: HaConfig(baseUrl: "https://home.invalid", token: "inert",
            entityId: "alarm_control_panel.test", garageId: id), initialScope: "scope")
        let at = clocks.now.0.addingTimeInterval(-ago)
        let begun = try #require(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: store.snapshot().doorActionRevision,
                                                          entityID: id, action: "close", now: at))
        let operation = try #require(begun.doorOperation)
        _ = try store.claimDoorDispatch(expectedScope: "scope", operationID: operation.id)
        if ended { _ = try store.finishDoorOperation(expectedScope: "scope", operationID: operation.id, error: nil, now: at) }
    }

    /// The one request in flight counts for 5 minutes more: how busy the Mac is decides nothing then, and a Goodnight that waits for
    /// the door still ends.
    private static func keepInFlight(_ house: GoodnightTestHouse) throws {
        let marks = try FileManager.default.contentsOfDirectory(at: house.directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "inflight" }
        let mark = try #require(marks.count == 1 ? marks.first : nil)
        let parts = try String(contentsOf: mark, encoding: .utf8).split(separator: " ")
        let token = try #require(parts.count == 2 ? parts.first : nil)
        let since = try #require(parts.last.flatMap { Double($0) })
        try Data("\(token) \(since + 300)".utf8).write(to: mark, options: .atomic)
    }

    @Test("A card's command for this garage: nothing while it runs, or less than a minute after it",
          arguments: [(5.0, false, false), (59, true, false), (61, true, true), (89, false, false), (91, false, true)])
    func card(ago: Double, ended: Bool, sent: Bool) async throws {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open"]]), clocks = Clocks()
        try tapped(house, Self.garage, ago: ago, ended: ended, clocks: clocks)
        let result = await goodnight(house, clocks: clocks)
        #expect(house.closed == (sent ? [Self.garage] : []))
        #expect(result.closing == "The garage was still open. Check that it shut.")
        #expect(result.locked && result.armed)
    }

    @Test("A card's command for another garage doesn't hold this one")
    func otherGarage() async throws {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open", "closed"]]), clocks = Clocks()
        try tapped(house, Self.gate, ago: 5, ended: false, clocks: clocks)
        _ = await goodnight(house, clocks: clocks)
        #expect(house.closed == [Self.garage])
    }

    @Test("Goodnight twice: one Close in a minute", arguments: [(53.0, 1), (54, 2)])
    func twice(later: Double, closes: Int) async {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open"]]), clocks = Clocks()
        // The first run ends 6 s after its Close: three pauses, and iOS stops it at the first look.
        _ = await goodnight(house, clocks: clocks, look: { throw CancellationError() })
        clocks.pass(later)
        _ = await goodnight(house, clocks: clocks)
        #expect(house.closed.count == closes)
    }

    @Test("A request for this door is in flight: nothing is sent, and Lock and Arm don't wait for it")
    func inFlight() async throws {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open", "closed"]])
        let result = try await house.store.doorServiceGate(entityID: Self.garage).dispatch(isAuthorized: { true }) {
            try Self.keepInFlight(house)
            return await goodnight(house, garageRead: GoodnightTestHouse.patientRead)
        }
        #expect(house.services == Self.rest)
        #expect(result.closing == "Goodnight completed successfully.")
    }

    @Test("What Hearth just sent can't be read: nothing is sent", arguments: [true, false])
    func unreadableStore(missing: Bool) async throws {
        let house = GoodnightTestHouse(garages: [Self.garage: ["open", "unknown"]])
        _ = try house.store.claimGoodnightClose(Self.gate, now: .now)
        for file in try FileManager.default.contentsOfDirectory(at: house.directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "json" { try Data("{".utf8).write(to: file) }
        let result = await goodnight(house, store: .some(missing ? nil : house.store))
        #expect(house.services == Self.rest)
        #expect(result.closing == "The garage didn't get the Close. Look at it.")
    }

    @Test("A Close noted in a way this version can't read costs only itself")
    func unreadableNote() throws {
        let house = GoodnightTestHouse()
        #expect(try house.store.claimGoodnightClose(Self.garage, now: .now))
        let revision = try house.store.snapshot().doorActionRevision
        var changed = 0
        for file in try FileManager.default.contentsOfDirectory(at: house.directory, includingPropertiesForKeys: nil) {
            guard var row = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any],
                  row["goodnightCloses"] != nil else { continue }
            row["goodnightCloses"] = "later"
            try JSONSerialization.data(withJSONObject: row).write(to: file)
            changed += 1
        }
        #expect(changed == 1)
        #expect(try house.store.snapshot().doorActionRevision == revision)
    }

    // MARK: What it says

    @Test("Unread at first: no Close later either, and a good look decides the words", arguments: [
        ("open", "The garage is open, and Hearth didn't close it."),
        ("closing", "The garage was still closing. Check that it shut."),
        ("closed", "Goodnight completed successfully."),
    ])
    func unreadThenRead(last: String, words: String) async {
        let house = GoodnightTestHouse(garages: [Self.garage: ["unavailable", last]]), log = Log()
        let result = await goodnight(house, look: { log.add("look") })
        #expect(house.services == Self.rest)
        #expect(result.closing == words)
        #expect(log.lines.count == 1, "looked at once")
    }

    @Test("Lock or Arm failed: told at once, without a look",
          arguments: [("lock/lock", "lock"), ("alarm_control_panel/alarm_arm_night", "alarm")])
    func failed(service: String, word: String) async {
        let house = GoodnightTestHouse(refused: [service], garages: [Self.garage: ["open", "closed"]]), log = Log()
        let result = await goodnight(house, commandsDone: { log.add("done") })
        #expect(house.closed == [Self.garage])
        #expect(log.lines.isEmpty)
        #expect(result.closing == "Goodnight completed with errors: \(word). Couldn't confirm the garage closed. Look at it.")
    }

    @Test("Another cover is called by its name, also when it is alone")
    func gateAlone() async {
        let result = await goodnight(GoodnightTestHouse(garages: [Self.gate: ["open"]]), doors: [Self.gate])
        #expect(result.closing == "cover.gate name was still open. Check that it shut.")
    }

    /// From Doors, with no garage chosen: only its own answer says its name and whether it is a garage door.
    @Test("First read by the last look: no Close, and called by its own name, or the garage if it is one", arguments: [
        ("cover.garage", "The garage is open, and Hearth didn't close it."),
        ("cover.gate", "cover.gate name is open, and Hearth didn't close it."),
    ])
    func namedByTheLastLook(id: String, words: String) async {
        let house = GoodnightTestHouse(garages: [id: ["unavailable", "open"]])
        let result = await goodnight(house, doors: [id])
        #expect(house.services == Self.rest)
        #expect(result.closing == words)
    }

    @Test("A last look without an answer, or without a name, takes no name back")
    func nameStays() async {
        let result = await goodnight(GoodnightTestHouse(garages: [Self.gate: ["open", "unavailable"]]), doors: [Self.gate])
        #expect(result.closing == "Couldn't confirm cover.gate name closed. Look at it.")
        let read = GoodnightGarage(id: Self.gate, name: "Side gate", isGarage: false, end: .unconfirmed, looks: .untilShut)
        #expect(read.seen("open", isGarage: false).sentence(alone: true) == "Side gate is open, and Hearth didn't close it.")
    }

    // MARK: Several garages

    @Test("Each is decided alone and called by its name")
    func several() async {
        let house = GoodnightTestHouse(garages: [Self.gate: ["unknown"], Self.garage: ["open", "closing"]])
        let result = await goodnight(house, doors: [Self.gate, Self.garage])
        #expect(house.closed == [Self.garage])
        #expect(result.closing == "Couldn't check Gate. Look at it. cover.garage name was still closing. Check that it shut.")
    }
}
