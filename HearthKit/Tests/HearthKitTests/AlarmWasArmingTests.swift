import Foundation
import Testing
@testable import HearthKit

/// "Was arming": what the Alarm card says once the exit delay has passed and no newer reading came (QA-718).
/// Times are seconds after the Arm, by the phone's clock.
@Suite("Once the exit delay has passed without a newer reading, the card says Was arming")
struct AlarmWasArmingTests {
    typealias Home = AlarmStepHome
    private static let panel = ArmHoldHome.panel, lock = ArmHoldHome.lock, garage = ArmHoldHome.garage, shed = "binary_sensor.shed_door"
    private static let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: panel, lockId: lock,
                                         lockName: "Front Door", doorIdsJson: #"["cover.garage","binary_sensor.shed_door"]"#,
                                         doorsChosen: true, garageId: garage)
    private static func at(_ seconds: TimeInterval) -> Date { ArmHoldHome.at(seconds) }

    private static func reading(_ id: String, _ state: String, changed: TimeInterval?, checked: TimeInterval, _ attributes: String) -> HaStateReading {
        let since = changed.map { #""last_changed":"\#(at($0).ISO8601Format())","# } ?? ""
        return HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)",\#(since)"attributes":{\#(attributes)}}"#,
                              checkedAt: at(checked))
    }

    /// The card's stored home: the panel changed at `changed`, read at `checked`.
    private static func context(_ state: String = "arming", changed: TimeInterval? = 0, checked: TimeInterval = 7, exitDelay: Int? = nil,
                                failed: Bool = false, lockState: String = "locked", garageState: String = "open",
                                alarm: AlarmOperation? = nil, door: DoorOperation? = nil, ended: TimeInterval? = nil) -> HaStoreSnapshot {
        let delay = exitDelay.map { #","exit_delay":\#($0)"# } ?? ""
        return HaStoreSnapshot(config: config, scope: "fixture", readings: [
            panel: reading(panel, state, changed: changed, checked: checked, #""supported_features":7\#(delay)"#),
            lock: reading(lock, lockState, changed: -3630, checked: checked, ""),
            garage: reading(garage, garageState, changed: -3630, checked: checked, #""supported_features":11,"device_class":"garage""#),
            shed: reading(shed, "on", changed: -3630, checked: checked, #""device_class":"door","friendly_name":"Shed Door""#),
        ], alarmOperation: alarm, failures: failed ? [panel: HaStateFailure(message: "Can't reach home", checkedAt: at(checked))] : [:],
           doorOperation: door, alarmEndedAt: ended.map(at))
    }
    private static func due(_ context: HaStoreSnapshot) -> TimeInterval? { context.alarmWasArmingAt?.timeIntervalSince(at(0)) }
    private static func card(_ context: HaStoreSnapshot, at seconds: TimeInterval) -> AlarmSnapshot {
        alarmStoredSnapshot(context, now: at(seconds))
    }
    /// The card's timeline, handed over at `seconds`.
    private static func cards(_ context: HaStoreSnapshot, at seconds: TimeInterval = 7) -> [(at: Date, card: AlarmSnapshot)] {
        alarmWidgetCards(card(context, at: seconds), context, now: at(seconds))
    }

    // MARK: When

    @Test("The exit delay and 30 s from the panel's last change; 2 minutes if the home reports none, or one over 10 minutes",
          arguments: [(nil, 120.0), (15, 45), (60, 90), (400, 430), (600, 630), (601, 120)] as [(Int?, TimeInterval)])
    func fromLastChange(exitDelay: Int?, due: TimeInterval) {
        #expect(Self.due(Self.context(exitDelay: exitDelay)) == due)
    }

    @Test("A newer reading that still says arming stands for 30 s: the same change starts no new count, a new one does",
          arguments: [(0.0, 67.0, 120.0), (0, 110, 140), (0, 500, 530), (100, 107, 220)] as [(TimeInterval, TimeInterval, TimeInterval)])
    func newerReading(changed: TimeInterval, checked: TimeInterval, due: TimeInterval) {
        #expect(Self.due(Self.context(changed: changed, checked: checked)) == due)
    }

    @Test("No last change: from the reading. The home's clock an hour ahead or behind: one full count or 30 s after the reading",
          arguments: [(nil, 127.0), (3600, 127), (-3600, 37)] as [(TimeInterval?, TimeInterval)])
    func clocks(changed: TimeInterval?, due: TimeInterval) {
        #expect(Self.due(Self.context(changed: changed)) == due)
    }

    @Test("Any other state never was arming", arguments: ["armed_night", "armed_away", "disarmed", "pending", "triggered", "unavailable"])
    func otherStates(state: String) {
        #expect(Self.due(Self.context(state)) == nil)
        #expect(Self.card(Self.context(state), at: 700).stateWord == statusFor(state).title)
    }

    // MARK: The planned picture

    @Test("It is planned with the reading, asks for no other one, and nothing after it says Arming again")
    func planned() {
        let context = Self.context(ended: 5), cards = Self.cards(context)
        #expect(cards.contains { $0.at == Self.at(120) } && cards.last?.at == Self.at(125))
        for (at, card) in cards {
            #expect(card.stateWord == (at < Self.at(120) ? "Arming…" : "Was arming"), "at \(at)")
        }
        #expect(alarmProgressTimeline(context, now: Self.at(7)).reloadAt == Self.at(67))
    }

    @Test("After this card's own Arm that ended while the panel was arming, it is planned among the cards drawn again")
    func afterOwnArm() async throws {
        let home = Home("disarmed", fault: .armingFor(600))
        #expect(try await home.run(try home.begin("armAway")) == false)
        let context = try home.store.snapshot(), due = try #require(context.alarmWasArmingAt)
        let cards = alarmWidgetCards(try home.card(), context, now: home.date)
        #expect(cards.map(\.at) == [home.date] + (home.redrawDates(after: home.seconds) + [due]).sorted())
        #expect(cards.allSatisfy { $0.card.stateWord == ($0.at < due ? "Arming…" : "Was arming") && $0.card.actions == [.disarm] })
    }

    // MARK: What it says

    @Test("Only the word, its line and the colour change: Disarm, the doors, the garage, the house and every key stay",
          arguments: ["locked", "unlocked"], ["open", "closed"])
    func onlyTheWords(lockState: String, garageState: String) {
        let context = Self.context(lockState: lockState, garageState: garageState), before = Self.card(context, at: 119.9)
        var expected = before
        expected.stateWord = "Was arming"
        expected.detail = "Not checked recently"
        expected.tone = .offline
        let after = Self.card(context, at: 120)
        #expect(after == expected)
        #expect(before.stateWord == "Arming…" && before.actions == [.disarm] && before.garage != nil && before.house?.rows.isEmpty == false)
        #expect(!after.stale && after.error == nil)
        #expect(after.railDetail == "Not checked recently" && after.railDetailSpoken == "Not checked recently")
    }

    @Test("After a failed reading: the word, with that reading's line and keys as before")
    func failedReading() {
        let context = Self.context(failed: true), before = Self.card(context, at: 119.9)
        var expected = before
        expected.stateWord = "Was arming"
        #expect(Self.card(context, at: 120) == expected)
        #expect(before.tone == .offline && before.actions.isEmpty && before.railDetail == "Can't reach home")
    }

    // MARK: The card's own commands

    @Test("A Disarm that runs, wasn't sent or had no answer keeps its words and keys", arguments: ["runs", "not sent", "no answer"])
    func ownCommand(which: String) {
        var disarm = AlarmOperation(entityID: Self.panel, action: "disarm", startedAt: Self.at(100))
        if which != "runs" { disarm.endUnanswered(sent: which == "no answer") }
        let context = Self.context(alarm: disarm), before = Self.card(context, at: 119.9)
        #expect(Self.card(context, at: 120) == before && before.stateWord == "Arming…")
        #expect(before.commandPending == (which == "runs"))
        #expect(before.alarmKeyTitle(for: "disarm") == (which == "runs" ? AlarmKeyText.working : AlarmKeyText.checkAgain))
        #expect(!Self.cards(context, at: 101).contains { $0.card.stateWord == "Was arming" })
    }

    @Test("Within the 5 s after Check again answered, Disarm stays dimmed until their end")
    func disarmWaits() throws {
        let home = Home("armed_home"), step = try home.begin("disarm"), id = step.operation.id
        #expect(try home.store.finishAlarmStep(expectedScope: Home.scope, operationID: id, end: .notSent, now: home.date) != nil)
        try home.store.recheckDisarm(now: Self.at(50))
        // Asked for at 50 s, so due at 170 s; the answer came late.
        #expect(try home.store.settleAlarmStep(expectedScope: Home.scope, operationID: id,
            reading: ArmHoldHome.reading(Self.panel, "arming", at: 50), requestedAt: Self.at(50), now: Self.at(167)) != nil)
        let context = try home.store.snapshot(), first = Self.card(context, at: 167)
        let holds = try home.store.noteAlarmKeys(alarmWidgetCards(first, context, now: Self.at(167)), now: Self.at(167))
        let cards = alarmWidgetCards(first, context, holds: holds, now: Self.at(167))
        let was = try #require(cards.first { $0.at == Self.at(170) }), free = try #require(cards.first { $0.at == Self.at(172) })
        #expect(was.card.stateWord == "Was arming" && was.card.actions == [.disarm] && was.card.disarmDimmed == true)
        #expect(free.card.stateWord == "Was arming" && free.card.actions == [.disarm] && free.card.disarmDimmed != true)
    }

    // MARK: The kept waits

    @Test("The planned picture changes no wait of Arm, Unlock, Open or Disarm",
          arguments: ["locked", "unlocked"], ["open", "closed"])
    func waits(lockState: String, garageState: String) {
        let closing = DoorOperation(entityID: Self.garage, action: "close", startedAt: Self.at(5))
        for door in [nil, closing] {
            let context = Self.context(lockState: lockState, garageState: garageState, door: door, ended: 5)
            let with = Self.cards(context), without = with.filter { $0.at != Self.at(120) }
            #expect(with.count == without.count + 1)
            var stood = AlarmKeyHolds()
            stood.arm = stood.arm.oldTapped(); stood.lock = stood.lock.oldTapped(); stood.garage = stood.garage.oldTapped()
            stood.disarm = stood.disarm.oldTapped()
            for holds in [AlarmKeyHolds(), stood] {
                #expect(holds.drawing(with, now: Self.at(7)) == holds.drawing(without, now: Self.at(7)))
            }
        }
    }
}
