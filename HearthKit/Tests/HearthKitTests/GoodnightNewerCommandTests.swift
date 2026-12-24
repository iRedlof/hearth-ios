import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// F-61b: a person's newer command wins. Once someone commands the alarm, a lock or the garage while
/// Goodnight runs, it sends that device nothing more, and says so. The other steps go on.
@Suite("A person's newer command wins over Goodnight (QA-206)")
struct GoodnightNewerCommandTests {
    typealias House = GoodnightHouse
    private static let arm = "alarm_control_panel/alarm_arm_night"
    private static let all = ["cover/close_cover", "light/turn_off", "lock/lock", arm]

    /// The phone's real shared record, tapped as a card does.
    private final class Card: @unchecked Sendable {
        let store: HaStateStore
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("card-" + UUID().uuidString)
        init(_ config: HaConfig) { store = HaStateStore(directory: folder, initialConfig: config, initialScope: "scope") }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func tap(_ id: String, _ action: String, at now: Date) {
            let now2 = try! store.snapshot()
            if id.hasPrefix("cover.") {
                #expect(throws: Never.self) {
                    _ = try store.beginDoorOperation(expectedScope: "scope", expectedRevision: now2.doorActionRevision, entityID: id, action: action, now: now)
                }
            } else {
                #expect(throws: Never.self) {
                    _ = try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: now2.alarmRevision, entityID: id, action: action, now: now)
                }
            }
        }
    }

    /// Runs Goodnight; before its request `at`, the person taps `action`, and the house does it after `then`.
    private func run(_ house: House, tap id: String, _ action: String, at: Int, becomes state: String? = nil) async -> GoodnightResult {
        let ha = house.haConfig()
        let card = Card(ha)
        house.before = {
            guard $0 == at else { return }
            card.tap(id, action, at: house.clock().now)
            if let state { house.set(id, state) }
        }
        return await house.run(ha: ha, commanded: { try card.store.personCommand($0, since: $1) })
    }

    /// The number of the request that carries `service` in an undisturbed run.
    private func request(of service: String) async -> Int {
        let house = House()
        _ = await house.run()
        return house.paths.firstIndex(of: "/api/services/\(service)")!
    }

    /// Tapped anywhere from the run's first request up to the moment the step's own request leaves, and
    /// not yet confirmed by the house: that device gets nothing, the rest go on.
    @Test(arguments: [(House.panel, "disarm", arm, "You disarmed the alarm, so Goodnight didn't arm it."),
                      (House.door, "unlock", "lock/lock", "You unlocked Test Door, so Goodnight left it unlocked."),
                      (House.garage, "open", "cover/close_cover", "You opened the garage, so Goodnight left it open."),
                      (House.garage, "stop", "cover/close_cover", "You stopped the garage, so Goodnight left it alone.")])
    func theOppositeCommandStopsThatStepOnly(id: String, action: String, service: String, words: String) async {
        for at in 0...(await request(of: service)) {
            let house = House()
            let result = await run(house, tap: id, action, at: at)
            #expect(house.services() == Self.all.filter { $0 != service }, "\(action) before request \(at)")
            #expect(result.summary == "Goodnight didn't finish. \(words)")
            #expect(house.record == nil)
        }
    }

    /// The same command as Goodnight's: it isn't sent twice, and its end is read.
    @Test func theSameCommandIsNotSentAgain() async {
        for (id, action, service, state) in [(House.panel, "armNight", Self.arm, "armed_night"), (House.door, "lock", "lock/lock", "locked"),
                                             (House.garage, "close", "cover/close_cover", "closed")] {
            let house = House()
            let result = await run(house, tap: id, action, at: await request(of: service), becomes: state)
            #expect(house.services() == Self.all.filter { $0 != service })
            #expect(result.completed, "\(action)")
        }
        let away = House()
        #expect(await run(away, tap: House.panel, "armAway", at: await request(of: Self.arm), becomes: "armed_away").summary
            == "Goodnight didn't finish. The alarm is armed Away, not Night.")
        let arming = House()
        let result = await run(arming, tap: House.panel, "armAway", at: await request(of: Self.arm), becomes: "arming")
        #expect(result.summary == "Goodnight didn't finish. The alarm was already arming.")
        #expect(result.arm == nil, "not Goodnight's Arm to watch")
    }

    /// Tapped after Goodnight's own command went: it is never sent again, and the answer is how it is now.
    @Test func aCommandAfterGoodnightsOwnIsNotUndone() async {
        let house = House(); house.exitDelay = 60
        #expect(await run(house, tap: House.panel, "disarm", at: await request(of: Self.arm) + 2, becomes: "disarmed").summary
            == "Goodnight didn't finish. The alarm isn't armed.")
        #expect(house.services() == Self.all)
        let door = House(); door.ignored = [House.door]
        #expect(await run(door, tap: House.door, "unlock", at: await request(of: "lock/lock") + 1).summary
            == "Goodnight didn't finish. Door wasn't locked.", "its Lock went, so it left nothing alone")
        #expect(door.services() == Self.all)
    }

    /// Recorded while Goodnight's own request is on its way: it may still land, so how the house reads
    /// afterwards is the answer, never "so Goodnight didn't".
    @Test(arguments: [0.0, 60], [200, 504]) func aDisarmDuringTheArmDoesntHideIt(exit: TimeInterval, code: Int) async {
        let house = House(); house.exitDelay = exit
        house.status = ["/api/services/\(Self.arm)": code]
        let result = await house.run(commanded: { id, _ in
            id == House.panel && house.services().contains(Self.arm) ? PersonCommand(action: "disarm", at: house.clock().now) : nil
        })
        #expect(house.services() == Self.all)
        #expect(result.summary == (exit == 0 ? "Goodnight didn't finish. The alarm is still armed." : "Alarm is arming."))
        #expect(house.record == nil)
        #expect(result.arm != nil && house.paths.last == "/api/states/\(House.panel)" || exit == 0)
    }

    @Test(arguments: [(House.garage, "open", "cover/close_cover", "Garage wasn't closed."),
                      (House.door, "unlock", "lock/lock", "Door wasn't locked.")])
    func aCommandDuringACloseOrLockDoesntHideIt(id: String, action: String, service: String, words: String) async {
        for lands in [true, false] {
            let house = House()
            if !lands { house.ignored = [id] }
            let result = await house.run(commanded: { asked, _ in
                asked == id && house.services().contains(service) ? PersonCommand(action: action, at: house.clock().now) : nil
            })
            #expect(house.services() == Self.all)
            #expect(result.summary == (lands ? "Goodnight completed successfully." : "Goodnight didn't finish. \(words)"))
        }
    }

    /// The same, and the lock can't be read any more: nothing says how it is.
    @Test func anUnlockDuringALockThatCantBeReadIsNoAnswer() async {
        let house = House()
        house.onItsWay = { if $0 == "/api/services/lock/lock" { house.status = ["/api/states/\(House.door)": 502] } }
        let result = await house.run(commanded: { asked, _ in
            asked == House.door && house.services().contains("lock/lock") ? PersonCommand(action: "unlock", at: house.clock().now) : nil
        })
        #expect(result.summary == "Goodnight didn't finish. No answer from the lock.")
    }

    /// A garage already closing when read, then opened by the person: Goodnight sent it nothing.
    @Test func aGarageItSentNothingIsStillLeft() async {
        let house = House([House.cover(House.garage, "closing")])
        let result = await house.run(ha: house.haConfig(lock: "", panel: ""), commanded: { _, _ in
            house.elapsed > 1 ? PersonCommand(action: "open", at: house.clock().now) : nil
        })
        #expect(result.summary == "Goodnight didn't finish. You opened the garage, so Goodnight left it open.")
    }

    /// Tapped open, and it still reads closed: it is about to open, so it isn't done.
    @Test func aGarageTappedOpenThatStillReadsClosedIsLeft() async {
        let house = House([House.cover(House.garage, "closed")])
        let result = await house.run(ha: house.haConfig(lock: "", panel: ""), commanded: { id, _ in
            id == House.garage ? PersonCommand(action: "open", at: house.clock().now) : nil
        })
        #expect(result.summary == "Goodnight didn't finish. You opened the garage, so Goodnight left it open.")
        #expect(!house.services().contains("cover/close_cover"))
    }

    /// One from before the run is over: Goodnight goes on as usual.
    @Test func aCommandFromBeforeTheRunDoesntCount() async {
        let house = House(), ha = house.haConfig()
        let card = Card(ha)
        card.tap(House.panel, "disarm", at: House.tap.addingTimeInterval(-1))
        #expect(await house.run(ha: ha, commanded: { try card.store.personCommand($0, since: $1) }).completed)
    }

    /// Whether someone commanded a device can't be told: it gets nothing, and that is said. The lights
    /// don't depend on it.
    @Test func anUnreadableRecordStopsTheAlarmLockAndGarage() async {
        let house = House()
        let result = await house.run(commanded: { _, _ in throw HaError("no") })
        #expect(house.services() == ["light/turn_off"])
        #expect(result.summary == "Goodnight didn't finish. Garage wasn't closed. Door wasn't locked. Alarm wasn't armed.")
    }

    // MARK: - Changed by anyone since the start

    /// Shut, locked or armed when the run began, and not at its step: someone undid it since, at a keypad,
    /// with a key or in Home Assistant. It is left, and named.
    @Test func whatWasUndoneSinceTheStartIsLeft() async {
        let cases = [(House.panel, "armed_home", "disarmed", Self.arm, "The alarm was disarmed after Goodnight started, so it was left disarmed."),
                     (House.door, "locked", "unlocked", "lock/lock", "Test Door was unlocked after Goodnight started, so it was left unlocked."),
                     (House.door, "locked", "unlocking", "lock/lock", "Test Door was unlocked after Goodnight started, so it was left unlocked."),
                     (House.garage, "closed", "open", "cover/close_cover", "The garage was opened after Goodnight started, so it was left open."),
                     (House.garage, "closed", "opening", "cover/close_cover", "The garage was opened after Goodnight started, so it was left open.")]
        for (id, before, after, service, words) in cases {
            for at in 1...(await request(of: service) - 1) {     // from the first step up to that step's own reading
                let house = House()
                house.set(id, before)
                house.before = { if $0 == at { house.set(id, after) } }
                let result = await house.run()
                #expect(!house.services().contains(service), "\(id) before request \(at)")
                #expect(result.summary == "Goodnight didn't finish. \(words)")
                #expect(house.record == nil)
            }
        }
    }

    /// Open or unlocked already when it began: Goodnight sees to it as always. Without a start reading,
    /// each step's own reading decides, and the panel's modes are still read.
    @Test func whatWasOpenAtTheStartIsSeenTo() async {
        let usual = House()
        #expect(await usual.run().completed)
        #expect(usual.services() == Self.all)

        let house = House([House.cover(House.garage, "closed"), (id: House.door, state: "locked", more: ""),
                           (id: House.panel, state: "disarmed", more: #","supported_features":3"#)])
        house.status = ["/api/states": 502]
        house.before = {
            if $0 == 2 { house.status = [:]; house.set(House.garage, "open"); house.set(House.door, "unlocked") }
        }
        #expect(await house.run().completed)
        #expect(house.services() == ["cover/close_cover", "lock/lock", "alarm_control_panel/alarm_arm_home"])
    }

    /// The start reading is one request, before the first step's own.
    @Test func theStartReadingIsOneRequest() async {
        let house = House()
        _ = await house.run()
        #expect(house.paths.prefix(3) == ["/api/states", "/api/states/\(House.garage)", "/api/services/cover/close_cover"])
    }

    // MARK: - The record

    @Test func onlyAnAcceptedTapIsRecordedAndOldRecordsLoad() throws {
        let card = Card(House().haConfig()), start = House.tap
        #expect(try card.store.personCommand(House.panel, since: .distantPast) == nil)
        let stale = try card.store.beginAlarmOperation(expectedScope: "scope", expectedRevision: "old card", entityID: House.panel, action: "disarm", now: start)
        #expect(try stale == nil && card.store.personCommand(House.panel, since: start) == nil, "refused: the card did nothing")
        card.tap(House.panel, "disarm", at: start)
        #expect(try card.store.personCommand(House.panel, since: start) == PersonCommand(action: "disarm", at: start))
        #expect(try card.store.personCommand(House.panel, since: start.addingTimeInterval(0.001)) == nil)
        #expect(try card.store.personCommand(House.door, since: start) == nil)
        card.tap(House.garage, "open", at: start.addingTimeInterval(1))
        #expect(try card.store.personCommand(House.garage, since: start)?.action == "open")
        #expect(try card.store.personCommand(House.panel, since: start)?.action == "disarm", "each device has its own")
        // Another account's home starts with none.
        _ = try card.store.saveConfig(HaConfig(baseUrl: "https://other.invalid", token: "inert", entityId: House.panel, lockId: House.door))
        #expect(try card.store.personCommand(House.panel, since: start) == nil)
    }

    @Test func theIntentReadsTheSharedRecord() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let intent = try String(contentsOf: root.appendingPathComponent("Shared/RunGoodnightIntent.swift"), encoding: .utf8)
        #expect(intent.contains("commanded: { try GoodnightShared.commanded($0, since: $1) },"))
        #expect(intent.contains("willArm: { ArmSafety.superseded(); await GoodnightShared.disarmSuperseded(waits) },"), "its own notice takes over from the card's")
        let shared = try String(contentsOf: root.appendingPathComponent("Shared/GoodnightShared.swift"), encoding: .utf8)
        #expect(shared.contains(#"guard let store = HaConfigStore.store else { throw HaError("Shared storage is unavailable") }"#))
        #expect(shared.contains("return try store.personCommand(entityID, since: since)"))
    }
}
