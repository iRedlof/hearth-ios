import Foundation
import Testing
@testable import HearthKit

/// A made-up home, its store and its Alarm card: the card is drawn as the widget's provider does, and a tap
/// sends what the key drawn there sends, with that card's own origin.
final class AlarmKeyHome {
    static let garage = "cover.garage", lock = "lock.front", panel = "alarm_control_panel.home"
    let store: HaStateStore
    private let url: URL
    private var states = [garage: "closed", lock: "locked", panel: "disarmed"]
    private(set) var card = AlarmSnapshot.sample
    /// All cards of the last timeline handed over.
    private(set) var cards: [(at: Date, card: AlarmSnapshot)] = []

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: Self.panel, lockId: Self.lock,
                              lockName: "Front Door", doorIdsJson: #"["cover.garage"]"#, doorsChosen: true, garageId: Self.garage)
        store = HaStateStore(directory: url, initialConfig: config, initialScope: "fixture")
    }
    deinit { do { try FileManager.default.removeItem(at: url) } catch { print("fixture not removed: \(error)") } }

    static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

    func reading(_ id: String, at seconds: TimeInterval) -> HaStateReading {
        let json = #"{"entity_id":"\#(id)","state":"\#(states[id] ?? "unknown")","last_changed":"2027-01-01T00:00:00+00:00","#
            + #""attributes":{"supported_features":11,"device_class":"garage","friendly_name":"Home"}}"#
        return HaStateReading(entityID: id, json: json, checkedAt: Self.at(seconds))
    }
    func set(_ id: String, _ state: String) { states[id] = state }

    /// The provider: reads the home (unless `reads` is false or a command runs), then hands over its timeline.
    /// `handedOver`: when that is, if its read took long.
    func draw(at seconds: TimeInterval, reads: Bool = true, unreachable: Bool = false, handedOver: TimeInterval? = nil) throws {
        let now = Self.at(seconds), before = try store.snapshot()
        if reads, before.alarmOperation?.pending != true, before.doorOperation?.pending != true {
            let ids = [Self.garage, Self.lock, Self.panel]
            _ = try store.merge(unreachable ? [:] : Dictionary(uniqueKeysWithValues: ids.map { ($0, reading($0, at: seconds)) }),
                expectedScope: before.scope, expectedAlarmRevision: before.alarmRevision,
                failures: unreachable ? Dictionary(uniqueKeysWithValues: ids.map { ($0, "Can't reach home") }) : [:], checkedAt: now)
        }
        let context = try store.snapshot()
        cards = alarmWidgetCards(alarmStoredSnapshot(context, now: now), context, now: now)
        card = cards[0].card
        try store.noteAlarmKeys(cards, now: Self.at(handedOver ?? seconds))
    }

    /// What the key in `place` sends on the card as drawn; "" when it sends nothing.
    func key(_ place: AlarmKeyPlace, _ index: Int = 0) -> String { alarmKeyCommands(card)[place.rawValue]?[index] ?? "" }

    /// A tap on that key. The command's id; nil: refused. `letIn`: when the store let it in, if later.
    @discardableResult
    func tap(_ place: AlarmKeyPlace, _ index: Int = 0, at seconds: TimeInterval, letIn: TimeInterval? = nil) throws -> String? {
        let action = key(place, index), tapped = Self.at(seconds), now = Self.at(letIn ?? seconds)
        guard !action.isEmpty else { return nil }
        let last = try store.noteAlarmTap(in: place, at: tapped)
        if place == .garage {
            let replacing = card.garage?.replacingOperation ?? ""
            return try store.beginDoorOperation(expectedScope: card.requestScope, expectedRevision: card.garage?.actionRevision ?? "",
                entityID: Self.garage, action: action, replacingID: action == "stop" && !replacing.isEmpty ? replacing : nil,
                now: now, tappedAt: tapped, lastTap: last)?.doorOperation?.id
        }
        return try store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision,
            entityID: place == .door ? Self.lock : Self.panel, action: action, now: now, tappedAt: tapped, lastTap: last)?.alarmOperation?.id
    }

    /// A tap on "Check again" there: it reads the house, sends nothing, and is kept as that place's last tap.
    func checkAgain(_ place: AlarmKeyPlace, at seconds: TimeInterval) throws { _ = try store.noteAlarmTap(in: place, at: Self.at(seconds)) }

    /// A tap on the header's ↻ (`WidgetRefreshIntent` without a place) or on the panel's Check again (with it).
    func refresh(named place: String, at seconds: TimeInterval) throws {
        if let place = AlarmKeyPlace.tapped(place) { try checkAgain(place, at: seconds) }
    }

    /// Changes the stored file as `edit` does.
    func editFile(_ edit: (inout [String: Any]) throws -> Void) throws {
        let file = url.appendingPathComponent("ha-state.json")
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        try edit(&stored)
        try JSONSerialization.data(withJSONObject: stored).write(to: file)
    }

    /// The store can't be written while `body` runs.
    func whileUnwritable(_ body: () throws -> Void) throws {
        let lock = url.appendingPathComponent("ha-state.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        defer { do { try FileManager.default.removeItem(at: lock) } catch { print("fixture not restored: \(error)") } }
        try body()
    }

    /// Ends the command in `place` as its runtime does when the live read finds the house already so.
    func end(_ place: AlarmKeyPlace, _ id: String, at seconds: TimeInterval, error: String? = nil) throws {
        let now = Self.at(seconds), scope = "fixture"
        switch place {
        case .garage where error != nil: _ = try store.finishDoorOperation(expectedScope: scope, operationID: id, error: error, now: now)
        case .garage: _ = try store.finishGarageStep(expectedScope: scope, operationID: id, outcome: nil, heldSince: nil, now: now)
        case .door where error == nil: _ = try store.finishLockStep(expectedScope: scope, operationID: id, outcome: nil, heldSince: nil, now: now)
        default: _ = try store.finishAlarmOperation(expectedScope: scope, operationID: id, error: error)
        }
    }
}

@Suite("A key that has just replaced another takes no tap for a second")
struct AlarmNewKeyTests {
    struct Turn: Sendable { let place: AlarmKeyPlace, entity: String, old: String, live: String, first: String, second: String }
    /// QA-269: the card says `old`, the house is already `live`, and the key turns from `first` to `second`.
    static let turns = [
        Turn(place: .garage, entity: AlarmKeyHome.garage, old: "open", live: "closed", first: "close", second: "open"),
        Turn(place: .garage, entity: AlarmKeyHome.garage, old: "closed", live: "open", first: "open", second: "close"),
        Turn(place: .garage, entity: AlarmKeyHome.garage, old: "open", live: "closing", first: "close", second: "stop"),
        Turn(place: .garage, entity: AlarmKeyHome.garage, old: "closed", live: "opening", first: "open", second: "stop"),
        Turn(place: .door, entity: AlarmKeyHome.lock, old: "unlocked", live: "locked", first: "lock", second: "unlock"),
        Turn(place: .door, entity: AlarmKeyHome.lock, old: "locked", live: "unlocked", first: "unlock", second: "lock"),
        Turn(place: .panel, entity: AlarmKeyHome.panel, old: "disarmed", live: "armed_home", first: "armHome", second: "disarm"),
        Turn(place: .panel, entity: AlarmKeyHome.panel, old: "disarmed", live: "armed_away", first: "armHome", second: "disarm"),
        Turn(place: .panel, entity: AlarmKeyHome.panel, old: "armed_home", live: "disarmed", first: "disarm", second: "armHome")]

    /// Refused, with nothing changed in the store but the time of the tap.
    private func refused(_ home: AlarmKeyHome, _ place: AlarmKeyPlace, _ index: Int = 0, at seconds: TimeInterval) throws -> Bool {
        let before = try home.store.snapshot()
        let taken = try home.tap(place, index, at: seconds)
        let after = try home.store.snapshot()
        if taken == nil {
            #expect(after.doorOperation == before.doorOperation && after.alarmOperation == before.alarmOperation)
            #expect(after.doorActionRevision == before.doorActionRevision && after.alarmRevision == before.alarmRevision)
            #expect(after.drawnKeys == before.drawnKeys)
        }
        return taken == nil
    }

    /// An old card, a tap that sends nothing, and the card drawn again at `drawn`.
    private func turned(_ turn: Turn, tapped: TimeInterval = 0, drawn: TimeInterval) throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        home.set(turn.entity, turn.old)
        try home.draw(at: -600)
        #expect(home.key(turn.place) == turn.first)
        home.set(turn.entity, turn.live)
        let id = try #require(try home.tap(turn.place, at: tapped))
        let target = ["close": "closed", "open": "open", "lock": "locked", "unlock": "unlocked", "armHome": "armed_home", "disarm": "disarmed"]
        try home.end(turn.place, id, at: drawn - 0.05, error: target[turn.first] == turn.live ? nil : "Action no longer available")
        try home.draw(at: drawn)
        #expect(home.key(turn.place) == turn.second)
        return home
    }

    // MARK: QA-269, and Stop after a Close or Open that sent nothing

    @Test("The key an unsent tap turned round is refused at 0.4 s and taken from 1 s, Stop from 1 s after that tap",
          arguments: turns, [0, 0.4, 0.9, 1, 1.1])
    func unsentTap(turn: Turn, after: TimeInterval) throws {
        let home = try turned(turn, drawn: 0.25)
        // Someone else has armed, so this Arm wasn't sent: Disarm waits for 4 s after the tap all the same (main, 2026-12-26).
        // Who sees nothing happen taps again, and that tap would disarm a house someone else has armed.
        if turn.first == "armHome", turn.second == "disarm" { return #expect(try refused(home, turn.place, at: 0.25 + after) == (0.25 + after < 4)) }
        #expect(try refused(home, turn.place, at: 0.25 + after) == ((turn.second == "stop" ? 0.25 + after : after) < 1))
    }

    @Test("A first tap that started late after a cold launch, and a card drawn late, count from the drawing; Stop works at once",
          arguments: turns)
    func late(turn: Turn) throws {
        let home = try turned(turn, tapped: 3, drawn: 4.6)
        if turn.second == "stop" {
            #expect(try !refused(home, turn.place, at: 4.7))
        } else {
            #expect(try refused(home, turn.place, at: 5))
            // Disarm after an Arm that wasn't sent: 4 s after its tap at 3, as above.
            #expect(try !refused(home, turn.place, at: turn.first == "armHome" && turn.second == "disarm" ? 7.1 : 5.7))
        }
    }

    @Test("Judged by when the tap's action started, not by when the store let it in", arguments: turns)
    func slowStore(turn: Turn) throws {
        let home = try turned(turn, drawn: 0.2)
        #expect(try home.tap(turn.place, at: 0.6, letIn: 1.5) == nil)
    }

    // MARK: QA-252

    @Test("Stop in place of a tapped Open or Close is refused in its first second only, a triple tap too", arguments: ["open", "closed"])
    func stop(state: String) throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, state)
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, at: 0))
        try home.draw(at: 0.1)
        #expect(home.key(.garage) == "stop")
        #expect(try refused(home, .garage, at: 0.45))
        try home.draw(at: 0.5)
        #expect(try refused(home, .garage, at: 0.9))
        #expect(try home.store.snapshot().doorOperation?.id == id)
        try home.draw(at: 1)
        #expect(try home.tap(.garage, at: 1.1) != nil)
    }

    @Test("Stop more than a second after the tap on Open or Close works, however new it is", arguments: ["open", "closed"])
    func lateStop(state: String) throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, state)
        try home.draw(at: -600)
        _ = try #require(try home.tap(.garage, at: 0))
        try home.draw(at: 0.9)
        #expect(home.key(.garage) == "stop")
        #expect(try home.tap(.garage, at: 1.05) != nil)
    }

    @Test("Stop that appears by itself, the garage moved by someone else, works at once")
    func stopByItself() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        home.set(AlarmKeyHome.garage, "opening")
        try home.draw(at: 5)
        #expect(home.key(.garage) == "stop")
        #expect(try home.tap(.garage, at: 5.1) != nil)
    }

    @Test("Stop on a garage already moving when its card was first drawn works at once")
    func movingAlready() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, "opening")
        try home.draw(at: 0)
        #expect(home.key(.garage) == "stop")
        #expect(try home.tap(.garage, at: 0.1) != nil)
    }

    // MARK: QA-273

    @Test("Check again turning into an Arm key is refused for a second")
    func checkAgain() throws {
        let keys = ["armHome", "armAway"]
        for index in keys.indices {
            let home = AlarmKeyHome()
            try home.draw(at: -600)
            try home.draw(at: 0, unreachable: true)
            #expect(home.key(.panel) == "")
            try home.draw(at: 5)
            #expect(home.key(.panel, index) == keys[index])
            #expect(try refused(home, .panel, index, at: 5))
            #expect(try refused(home, .panel, index, at: 5.4))
            #expect(try home.tap(.panel, index, at: 6) != nil)
        }
    }

    /// "Check again" on the card, tapped at `tapped` (nil: nobody did), and Disarm in its place from 5 s.
    private func disarmAppears(_ state: String, tapped: TimeInterval?) throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, state)
        try home.draw(at: -600)
        try home.draw(at: 0, unreachable: true)
        #expect(home.key(.panel) == "")
        if let tapped { try home.checkAgain(.panel, at: tapped) }
        try home.draw(at: 5)
        #expect(home.key(.panel) == "disarm")
        return home
    }

    @Test("Disarm that appears by itself works at once, in an alarm too", arguments: ["armed_away", "pending", "triggered"], [5, 5.4])
    func disarmByItself(state: String, tapped: TimeInterval) throws {
        #expect(try disarmAppears(state, tapped: nil).tap(.panel, at: tapped) != nil)
    }

    @Test("Disarm in place of a tapped Check again: refused within a second of that tap, taken after it",
          arguments: ["armed_away", "pending"])
    func disarmAfterCheckAgain(state: String) throws {
        #expect(try refused(disarmAppears(state, tapped: 4.7), .panel, at: 5.2))
        #expect(try disarmAppears(state, tapped: 4.7).tap(.panel, at: 5.75) != nil)
        // Tapped at 5.2 on a locked iPhone, the action starts only once it is unlocked: that is its time.
        #expect(try disarmAppears(state, tapped: 4.7).tap(.panel, at: 7.2) != nil)
        #expect(try disarmAppears(state, tapped: 3.9).tap(.panel, at: 5) != nil)
        #expect(try disarmAppears(state, tapped: 3.9).tap(.panel, at: 5.4) != nil)
    }

    @Test("While the alarm is going off Disarm refuses nothing, whatever was tapped before")
    func goingOff() throws {
        #expect(try disarmAppears("triggered", tapped: 4.9).tap(.panel, at: 5.1) != nil)
        #expect(try disarmAfterArm("triggered").tap(.panel, at: 4.4) != nil)
        #expect(try disarmAfterArm("triggered", workingDrawn: false).tap(.panel, at: 4) != nil)
        // The siren after an own Arm: the first tap on the new Disarm goes out, and only once.
        let siren = try disarmAfterArm("triggered")
        let sent = try #require(try siren.tap(.panel, at: 4.5))
        #expect(try siren.tap(.panel, at: 4.9) == nil)
        #expect(try siren.store.snapshot().alarmOperation?.id == sent)
    }

    /// Arm home tapped on the card at 0, "Working…" drawn or not, and Disarm in its place from 4 s.
    private func disarmAfterArm(_ state: String, workingDrawn: Bool = true) throws -> AlarmKeyHome {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        if workingDrawn {
            try home.draw(at: 0.1)
            #expect(home.key(.panel) == "")
        }
        home.set(AlarmKeyHome.panel, state)
        try home.end(.panel, id, at: 4)
        try home.draw(at: 4)
        #expect(home.key(.panel) == "disarm")
        return home
    }

    @Test("Disarm in place of the card's own Arm takes no tap for a second, then the next one works",
          arguments: ["armed_home", "arming"], [true, false])
    func disarmAfterOwnArm(state: String, workingDrawn: Bool) throws {
        let home = try disarmAfterArm(state, workingDrawn: workingDrawn)
        #expect(try refused(home, .panel, at: 4.4))
        try home.draw(at: 4.6)
        #expect(try refused(home, .panel, at: 4.9))
        #expect(try home.tap(.panel, at: 5.1) != nil)
    }

    @Test("An entry the card was already given before the Arm doesn't make it someone else's")
    func ownArmDuringGarage() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, "open")
        try home.draw(at: -600)
        let close = try #require(try home.tap(.garage, at: 0))
        _ = try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: close, now: AlarmKeyHome.at(0.1))
        try home.draw(at: 58)
        #expect(try home.store.snapshot().drawnKeys?.later.isEmpty == false)
        let arm = try #require(try home.tap(.panel, at: 58.5))
        home.set(AlarmKeyHome.panel, "armed_home"); home.set(AlarmKeyHome.garage, "closed")
        try home.end(.panel, arm, at: 62)
        try home.end(.garage, close, at: 62)
        try home.draw(at: 62)
        #expect(home.key(.panel) == "disarm")
        #expect(try refused(home, .panel, at: 62.4))
    }

    @Test("Disarm after an own Arm that first ended in Check again works at once")
    func ownArmThenCheckAgain() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.draw(at: 0.1)
        try home.store.markLockSendUncertain(expectedScope: "fixture", operationID: id)
        try home.end(.panel, id, at: 4, error: "Couldn't confirm")
        try home.draw(at: 4)
        #expect(home.key(.panel) == "")
        home.set(AlarmKeyHome.panel, "armed_home")
        try home.draw(at: 20)
        #expect(home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 20.4) != nil)
    }

    @Test("Disarm after an Arm made somewhere else works at once")
    func someoneElsesArm() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        home.set(AlarmKeyHome.panel, "armed_away")
        try home.draw(at: 5)
        #expect(home.key(.panel) == "disarm")
        #expect(try home.tap(.panel, at: 5.1) != nil)
    }

    /// Not "triggered" in these: then nothing is refused, and they would show nothing.
    @Test("A tap on the door's or the garage's key never holds a new Disarm back", arguments: [AlarmKeyPlace.door, .garage])
    func tapElsewhere(place: AlarmKeyPlace) throws {
        let home = try disarmAppears("armed_away", tapped: nil)
        try home.checkAgain(place, at: 4.9)
        #expect(try home.tap(.panel, at: 5.1) != nil)
    }

    @Test("A tap on the header's arrow never holds a new Disarm back; one on the panel's Check again does")
    func arrow() throws {
        let arrow = try disarmAppears("armed_away", tapped: nil)
        try arrow.refresh(named: "", at: 4.9)
        #expect(try arrow.tap(.panel, at: 5.1) != nil)
        let key = try disarmAppears("armed_away", tapped: nil)
        try key.refresh(named: "panel", at: 4.9)
        #expect(try refused(key, .panel, at: 5.1))
    }

    @Test("A tap timed after this one, as after a clock change, never holds Disarm back")
    func laterTap() throws {
        #expect(try disarmAppears("armed_away", tapped: 900).tap(.panel, at: 5.1) != nil)
    }

    @Test("A tap whose time couldn't be saved holds neither Disarm nor Stop back")
    func tapNotSaved() throws {
        let home = try disarmAppears("armed_away", tapped: nil)
        try home.whileUnwritable { #expect(throws: (any Error).self) { try home.checkAgain(.panel, at: 4.9) } }
        #expect(try home.tap(.panel, at: 5.1) != nil)
        // The tap itself can't be noted: nil goes to the store, as `AlarmLiveSnapshot.noteTap` gives it.
        let other = try disarmAppears("armed_away", tapped: 4.9), card = other.card
        #expect(try other.store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision,
            entityID: AlarmKeyHome.panel, action: "disarm", now: AlarmKeyHome.at(5.1), tappedAt: AlarmKeyHome.at(5.1), lastTap: nil) != nil)
        let garage = AlarmKeyHome()
        try garage.draw(at: -600)
        _ = try #require(try garage.tap(.garage, at: 0))
        try garage.draw(at: 0.1)
        let row = try #require(garage.card.garage)
        #expect(try garage.store.beginDoorOperation(expectedScope: garage.card.requestScope, expectedRevision: row.actionRevision,
            entityID: AlarmKeyHome.garage, action: "stop", replacingID: row.replacingOperation, now: AlarmKeyHome.at(0.4),
            tappedAt: AlarmKeyHome.at(0.4), lastTap: nil) != nil)
    }

    @Test("Tapped again and again, Disarm waits a second at most: drawing it again, the next state or a refused tap never adds to it")
    func waitingDisarm() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.panel, "armed_away")
        try home.draw(at: -600)
        try home.draw(at: 0, unreachable: true)
        try home.checkAgain(.panel, at: 4.9)
        home.set(AlarmKeyHome.panel, "pending")
        try home.draw(at: 5)
        for tick in 1...9 {
            if tick == 5 { home.set(AlarmKeyHome.panel, "armed_home") }
            #expect(try refused(home, .panel, at: 5 + Double(tick) / 10))
            try home.draw(at: 5.05 + Double(tick) / 10)
        }
        #expect(try home.tap(.panel, at: 6) != nil)
    }

    @Test("Disarm that stayed in its place works at once while the alarm goes from armed to triggered")
    func steadyDisarm() throws {
        let home = AlarmKeyHome()
        for (index, state) in ["armed_away", "pending", "triggered"].enumerated() {
            home.set(AlarmKeyHome.panel, state)
            try home.draw(at: Double(index * 60))
        }
        #expect(try home.tap(.panel, at: 120.1) != nil)
    }

    @Test("Working… turning into Try again or into Disarm is refused for a second", arguments: ["disarmed", "armed_home"])
    func working(ends: String) throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.draw(at: 0.1)
        #expect(home.key(.panel) == "" && home.key(.panel, 1) == "")
        home.set(AlarmKeyHome.panel, ends)
        try home.end(.panel, id, at: 4, error: ends == "disarmed" ? "Couldn't confirm" : nil)
        try home.draw(at: 4)
        #expect(home.key(.panel) == (ends == "disarmed" ? "armHome" : "disarm"))
        #expect(try refused(home, .panel, at: 4.4))
        #expect(try home.tap(.panel, at: 5) != nil)
    }

    @Test("A key that kept its place beside one that changed works at once")
    func besideCheckAgain() throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.store.markLockSendUncertain(expectedScope: "fixture", operationID: id)
        try home.end(.panel, id, at: 4, error: "Couldn't confirm")
        try home.draw(at: 4)
        #expect(home.key(.panel) == "" && home.key(.panel, 1) == "armAway")
        #expect(try home.tap(.panel, 1, at: 4.1) != nil)
    }

    @Test("The front door's and the garage's running word and Check again are refused into their keys for a second",
          arguments: [AlarmKeyPlace.door, .garage], [true, false])
    func rows(place: AlarmKeyPlace, checkAgain: Bool) throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(place, at: 0))
        try home.draw(at: 0.1)
        #expect(home.key(place) == (place == .door ? "" : "stop"))
        if checkAgain {
            _ = place == .door
                ? try home.store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: .noAnswer, heldSince: nil, now: AlarmKeyHome.at(4))
                : try home.store.finishGarageStep(expectedScope: "fixture", operationID: id, outcome: .noAnswer, heldSince: nil, now: AlarmKeyHome.at(4))
            try home.draw(at: 4)
            #expect(home.key(place) == "")
            _ = place == .door ? try home.store.recheckLockOperation(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(9))
                : try home.store.recheckDoorOperation(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(9))
        } else {
            home.set(AlarmKeyHome.lock, "unlocked"); home.set(AlarmKeyHome.garage, "open")
            try home.end(place, id, at: 9.9)
        }
        try home.draw(at: 10)
        #expect(!home.key(place).isEmpty && home.key(place) != "stop")
        #expect(try refused(home, place, at: 10.4))
        #expect(try home.tap(place, at: 11) != nil)
    }

    @Test("A key the timeline changes by itself, with no new reading, waits from that entry")
    func laterEntry() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, "open")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, at: 0))
        #expect(try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(0.1)) == .claimed)
        _ = try home.store.observeDoorOperation(expectedScope: "fixture", operationID: id, reading: home.reading(AlarmKeyHome.garage, at: 58))
        try home.draw(at: 58.1)
        let keys = try #require(try home.store.snapshot().drawnKeys)
        // Stop until the 60 s deadline, then "Garage didn't close": Try again, which sends Close.
        #expect(!keys.isNew("stop", in: .garage, tapped: AlarmKeyHome.at(59.5)))
        #expect(keys.isNew("close", in: .garage, tapped: AlarmKeyHome.at(60.4)))
        #expect(!keys.isNew("close", in: .garage, tapped: AlarmKeyHome.at(61.1)))
    }

    @Test("Try again whose time had passed before the timeline was handed over counts from the hand-over")
    func entryAlreadyDue() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, "open")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.garage, at: 0))
        #expect(try home.store.claimGarageStepDispatch(expectedScope: "fixture", operationID: id, now: AlarmKeyHome.at(0.1)) == .claimed)
        _ = try home.store.observeDoorOperation(expectedScope: "fixture", operationID: id, reading: home.reading(AlarmKeyHome.garage, at: 58))
        try home.draw(at: 58.1)
        // The read began at 59 s, before the 60 s deadline, and ended at 62 s.
        try home.draw(at: 59, handedOver: 62)
        let keys = try #require(try home.store.snapshot().drawnKeys)
        func refuses(_ seconds: TimeInterval) -> Bool {
            keys.refuses("close", in: .garage, tapped: AlarmKeyHome.at(seconds), lastTap: nil, goingOff: false)
        }
        #expect(refuses(62) && refuses(62.2) && refuses(62.9))
        #expect(!refuses(63.1))
        // Drawing it again doesn't start the second again.
        try home.draw(at: 62.5)
        let again = try #require(try home.store.snapshot().drawnKeys)
        #expect(!again.isNew("close", in: .garage, tapped: AlarmKeyHome.at(63.1)))
    }

    @Test("When a drawing couldn't be saved, the next one makes the key new for a second at most, and Stop works at once")
    func lostNote() throws {
        let home = AlarmKeyHome()
        home.set(AlarmKeyHome.garage, "open")
        try home.draw(at: -600)
        _ = try #require(try home.tap(.garage, at: 0))
        // The drawing at 0.1 s was not kept; the one at 31 s is.
        try home.draw(at: 31)
        try home.draw(at: 31.5)
        let keys = try #require(try home.store.snapshot().drawnKeys)
        #expect(keys.isNew("stop", in: .garage, tapped: AlarmKeyHome.at(31.9)))
        #expect(!keys.isNew("stop", in: .garage, tapped: AlarmKeyHome.at(32)))
        #expect(try home.tap(.garage, at: 31.6) != nil)
    }

    // MARK: Never in the way

    @Test("The first card ever drawn, and a clock set back, block nothing")
    func firstCard() throws {
        let home = AlarmKeyHome()
        try home.draw(at: 0)
        #expect(try home.tap(.panel, at: 0.1) != nil)
        let turned = try turned(Self.turns[0], drawn: 0.25)
        #expect(try turned.tap(.garage, at: -500) != nil)
    }

    /// `kind`: the keys as the builds before `ownArm` wrote them, or a record that is no record at all.
    private func spoil(_ home: AlarmKeyHome, _ kind: String) throws {
        try home.editFile { stored in
            var keys = try #require(stored["drawnKeys"] as? [String: Any])
            let taps = try #require(stored["alarmTaps"] as? [String: Any])
            #expect(keys.removeValue(forKey: "ownArm") != nil && !taps.isEmpty)
            switch kind {
            case "earlier keys": stored["drawnKeys"] = keys
            case "broken keys": stored["drawnKeys"] = "?"
            default: stored["alarmTaps"] = "?"
            }
        }
    }

    @Test("Keys or taps that can't be read are left out alone: sign-in, readings, the Arm and its open check stay",
          arguments: ["earlier keys", "broken keys", "broken taps"])
    func unreadableRecord(kind: String) throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let arm = try #require(try home.tap(.panel, at: 0))
        #expect(try home.store.beginFirstArmCheck(expectedScope: "fixture", operationID: arm, now: AlarmKeyHome.at(1)))
        let before = try home.store.snapshot()
        try spoil(home, kind)
        let after = try home.store.snapshot()
        #expect(after.config?.token == "fixture" && after.config?.entityId == before.config?.entityId && after.scope == before.scope)
        #expect(after.readings.mapValues(\.json) == before.readings.mapValues(\.json) && !after.readings.isEmpty)
        #expect(after.alarmOperation == before.alarmOperation && after.alarmOperation?.id == arm)
        #expect(after.armCheck == before.armCheck && after.armCheck != nil)
        #expect(after.alarmRevision == before.alarmRevision)
        #expect((after.drawnKeys == nil) == (kind != "broken taps"))
    }

    @Test("After an unreadable record Disarm goes through, and the next drawing keeps the keys again",
          arguments: ["earlier keys", "broken keys", "broken taps"])
    func tapAfterUnreadableRecord(kind: String) throws {
        let home = try disarmAppears("armed_away", tapped: 4.9)
        try spoil(home, kind)
        #expect(try home.tap(.panel, at: 5.1) != nil)
        try home.draw(at: 6)
        #expect(try home.store.snapshot().drawnKeys != nil)
    }

    @Test("Drawing the same card again writes nothing")
    func quietRedraw() throws {
        let home = AlarmKeyHome()
        try home.draw(at: 0)
        let kept = try home.store.snapshot().drawnKeys
        try home.draw(at: 900)
        #expect(try home.store.snapshot().drawnKeys == kept)
    }

    @Test("Setup, sign-in and a card without an origin show no key that sends")
    func inertCards() {
        var card = AlarmSnapshot.sample
        #expect(alarmKeyCommands(card).values.allSatisfy { $0 == [""] })
        card.requestScope = "scope"; card.alarmRevision = "revision"; card.actions = [.disarm]; card.actionSlots = [.disarm]
        #expect(alarmKeyCommands(card)["panel"] == ["disarm"])
        card.error = "Signed out: sign in again"
        #expect(alarmKeyCommands(card)["panel"] == [""])
        card.error = nil; card.setup = true
        #expect(alarmKeyCommands(card)["panel"] == [""])
    }
}
