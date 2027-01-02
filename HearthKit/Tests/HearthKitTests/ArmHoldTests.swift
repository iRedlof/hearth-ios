import Foundation
import Testing
@testable import HearthKit

/// A tap meant for Disarm must never arm: Arm that has taken Disarm's place on the Alarm card takes no tap for
/// `KeyHold.armHolds`, whoever turned the alarm off.
@Suite("Arm in Disarm's place takes no tap for a while")
struct ArmHoldTests {
    static let holds = KeyHold.armHolds, more = KeyHold.holdsAfterTap

    /// Disarm on the card, the alarm off by now, and the new card handed over at 0. `tapped`: by a Disarm from this card.
    private func disarmed(byThisCard tapped: Bool) throws -> ArmHoldHome {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: -600)
        #expect(home.card.actions == [.disarm])
        home.set(ArmHoldHome.panel, "disarmed")
        if tapped {
            let id = try #require(try home.tap("disarm", at: -3))
            try home.draw(at: -2)                       // "Working…" in between doesn't end it
            #expect(home.card.actions.isEmpty)
            try home.end(id)
        }
        try home.draw(at: 0)
        #expect(home.card.actions == [.armHome, .armAway])
        return home
    }

    @Test("Both Arm keys send nothing for as long as it holds, and one Arm goes out after it",
          arguments: [true, false], ["armHome", "armAway"])
    func holds(byThisCard: Bool, key: String) throws {
        for seconds in [0, 0.5, 2, 5, 60, 150, Self.holds - 0.1] {
            #expect(try disarmed(byThisCard: byThisCard).tap(key, at: seconds) == nil, "armed at \(seconds) s")
        }
        let home = try disarmed(byThisCard: byThisCard)
        #expect(try home.tap(key, at: Self.holds) != nil)
        #expect(try home.store.snapshot().alarmOperation?.action == key)
    }

    @Test("A held tap changes no command and no revision")
    func heldChangesNothing() throws {
        let home = try disarmed(byThisCard: true), before = try home.store.snapshot()
        #expect(try home.tap("armHome", at: 5) == nil)
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision)
    }

    @Test("After a held tap it holds at least that much longer, and never shorter")
    func heldTap() throws {
        let late = try disarmed(byThisCard: true)
        #expect(try late.tap("armHome", at: Self.holds - 5) == nil)
        #expect(try late.tap("armHome", at: Self.holds + 1) == nil)                       // it would have been over
        #expect(try late.tap("armHome", at: Self.holds + 1 + Self.more) != nil)           // counted from the last held tap
        let early = try disarmed(byThisCard: true)
        #expect(try early.tap("armHome", at: 1) == nil)
        #expect(try early.tap("armHome", at: Self.holds - 1) == nil)
        let once = try disarmed(byThisCard: true)
        #expect(try once.tap("armHome", at: 1) == nil)
        #expect(try once.tap("armHome", at: Self.holds) != nil)                           // an early tap adds nothing
    }

    @Test("Tapping on and on never arms")
    func impatient() throws {
        let home = try disarmed(byThisCard: true)
        for seconds in stride(from: 0.3, through: Self.holds * 3, by: Self.more - 1) {
            #expect(try home.tap("armHome", at: seconds) == nil, "armed at \(seconds) s")
        }
    }

    @Test("Drawing the same keys again, a card without a reading, or a new process doesn't start or end it")
    func redraws() throws {
        let home = try disarmed(byThisCard: false)
        try home.draw(at: 60)
        try home.draw(at: 90, unreachable: true)
        try home.draw(at: 100)
        #expect(try home.tap("armHome", at: Self.holds - 1) == nil)
        let again = try disarmed(byThisCard: false)
        try again.draw(at: 60)
        #expect(try again.tap("armHome", at: Self.holds) != nil)
    }

    @Test("A card without a reading between Disarm and Arm doesn't lose it")
    func unreachableBetween() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_away")
        try home.draw(at: -600)
        try home.draw(at: -300, unreachable: true)
        home.set(ArmHoldHome.panel, "disarmed")
        try home.draw(at: 0)
        #expect(try home.tap("armAway", at: 5) == nil)
    }

    @Test("After a slow read it counts from when the new card is handed over")
    func slowRead() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: -600)
        home.set(ArmHoldHome.panel, "disarmed")
        try home.draw(at: 0, handedOver: 12)
        #expect(home.card.armDimmed == true)
        #expect(home.cards.last?.at == ArmHoldHome.at(12 + Self.holds))
        #expect(try home.tap("armHome", at: 12 + Self.holds - 0.1) == nil)
    }

    @Test("Arm that was there all along, or that comes back after a failed Arm, isn't held")
    func notHeld() throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        try home.draw(at: 0)
        #expect(home.card.armDimmed != true && home.cards.count == 1)
        let id = try #require(try home.tap("armHome", at: 0.1))
        try home.draw(at: 1)
        try home.end(id, error: "Action no longer available")
        try home.draw(at: 3)
        #expect(home.card.armDimmed != true)
        #expect(try home.tap("armHome", at: 4) != nil)
    }

    @Test("A Disarm tapped on a card drawn before this rule counts too")
    func firstDisarmAfterUpdate() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: -600, noted: false)
        let id = try #require(try home.tap("disarm", at: -3))
        home.set(ArmHoldHome.panel, "disarmed")
        try home.end(id)
        try home.draw(at: 0)
        #expect(try home.tap("armHome", at: 5) == nil)
    }

    @Test("Disarm that was only planned, behind a running Unlock, counts at once")
    func plannedDisarm() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: -600, noted: false)                   // a card from before this rule
        let id = try #require(try home.tap("unlock", at: -20, on: ArmHoldHome.lock))
        try home.draw(at: -19)
        #expect(home.card.actions.isEmpty && home.cards.last?.card.actions == [.disarm])
        home.set(ArmHoldHome.panel, "disarmed")
        home.set(ArmHoldHome.lock, "unlocked")
        try home.end(id)
        try home.draw(at: 0)                                    // before the deadline
        #expect(home.card.actions == [.armHome, .armAway])
        #expect(try home.tap("armHome", at: 5) == nil)
    }

    @Test("An Arm planned for later in the same timeline is held from then on")
    func plannedEntry() throws {
        let home = ArmHoldHome()
        home.set(ArmHoldHome.panel, "armed_home")
        try home.draw(at: -900)
        let disarm = home.card
        home.set(ArmHoldHome.panel, "disarmed")
        try home.draw(at: -600, noted: false)
        try home.store.noteAlarmKeys([(at: ArmHoldHome.at(0), card: disarm), (at: ArmHoldHome.at(5), card: home.card)], now: ArmHoldHome.at(0))
        #expect(try home.tap("armHome", at: 2) == nil)          // a newer timeline may come before it
        #expect(try home.tap("armHome", at: 5 + Self.holds - 0.1) == nil)
        #expect(try home.tap("armHome", at: 5 + Self.holds + Self.more) != nil)
    }

    @Test("Someone else arms right after: Disarm in Arm's place waits its own 8 s, not Arm's three minutes")
    func disarmFree() throws {
        let home = try disarmed(byThisCard: true)
        #expect(try home.tap("armHome", at: 5) == nil)
        home.set(ArmHoldHome.panel, "armed_away")               // someone else armed it
        try home.draw(at: 10)
        #expect(home.card.actions == [.disarm])
        #expect(try home.tap("disarm", at: 10.2) == nil)
        #expect(try home.tap("disarm", at: 17.9) == nil)
        #expect(try home.tap("disarm", at: 18) != nil)
    }

    @Test("Arm where Settings or Sign in stood waits 8 s, once; a tap in between makes it no longer", arguments: ["Signed out: sign in again", "Not found: check the entity"],
          ["armHome", "armAway"])
    func afterSettings(problem: String, key: String) throws {
        let home = ArmHoldHome()
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true, problem: problem)
        #expect(beaconNeedsSettings(home.card.error))
        try home.draw(at: 0)
        #expect(home.card.actions == [.armHome, .armAway])
        #expect(home.cards.allSatisfy { ($0.card.armDimmed == true) == ($0.at < ArmHoldHome.at(8)) } && home.cards.contains { $0.at == ArmHoldHome.at(8) })
        try home.draw(at: 3)                                    // drawn again: not anew
        for seconds in [3.1, 7.9] { #expect(try home.tap(key, at: seconds) == nil) }
        #expect(try home.tap(key, at: 8) != nil)
    }

    @Test("Disarm stood before Settings, or Arm's three minutes still run: they count as without it")
    func settingsShortensNothing() throws {
        let before = ArmHoldHome()
        before.set(ArmHoldHome.panel, "armed_home")
        try before.draw(at: -600)
        try before.draw(at: -60, unreachable: true, problem: "Signed out: sign in again")
        before.set(ArmHoldHome.panel, "disarmed")
        try before.draw(at: 0)
        #expect(try before.tap("armHome", at: Self.holds - 0.1) == nil)
        let during = try disarmed(byThisCard: true)
        try during.draw(at: 50, unreachable: true, problem: "Signed out: sign in again")
        try during.draw(at: 60)
        #expect(try during.tap("armHome", at: Self.holds - 0.1) == nil)
        #expect(try during.tap("armHome", at: Self.holds + Self.more) != nil)
    }

    @Test("Settings in the last seconds of Arm's three minutes: each held tap still adds its 30 s, so tapping on never arms")
    func settingsKeepsItLong() throws {
        let home = try disarmed(byThisCard: true), end = Self.holds
        try home.draw(at: end - 5, unreachable: true, problem: "Signed out: sign in again")
        try home.draw(at: end - 4)
        #expect(home.card.armDimmed == true)
        #expect(try home.tap("armHome", at: end - 3) == nil)
        #expect(try home.tap("armHome", at: end + 5) == nil)
        #expect(try home.tap("armHome", at: end + 5 + Self.more - 0.1) == nil)
        #expect(try home.tap("armHome", at: end + 5 + 2 * Self.more) != nil)
    }

    @Test("After Settings the front door's command runs first, so Arm is only planned: it still waits 8 s once it comes")
    func settingsBehindDoorCommand() throws {
        let home = ArmHoldHome(), panel = ArmHoldHome.panel
        home.set(ArmHoldHome.lock, "unlocked")
        try home.draw(at: -600)
        try home.draw(at: -60, unreachable: true, problem: "Signed out: sign in again")
        _ = try #require(try home.store.merge([panel: ArmHoldHome.reading(panel, "disarmed", at: -50)], expectedScope: "fixture", checkedAt: ArmHoldHome.at(-50)))
        let id = try #require(try home.store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: home.card.alarmRevision,
            entityID: ArmHoldHome.lock, action: "lock", now: ArmHoldHome.at(-10))?.alarmOperation?.id)
        try home.draw(at: -9)
        #expect(home.card.commandPending && home.cards.last?.card.actions == [.armHome, .armAway])
        home.set(ArmHoldHome.lock, "locked")
        try home.end(id)
        try home.draw(at: 0)
        #expect(home.card.actions == [.armHome, .armAway] && home.card.armDimmed == true)
        #expect(try home.tap("armHome", at: 7.9) == nil)
        #expect(try home.tap("armHome", at: 8) != nil)
    }

    @Test("Door and garage keys are free", arguments: ["unlock", "lock"])
    func doorsFree(action: String) throws {
        #expect(try disarmed(byThisCard: true).tap(action, at: 2, on: ArmHoldHome.lock) != nil)
        let home = try disarmed(byThisCard: true), before = try home.store.snapshot()
        #expect(try home.store.beginDoorOperation(expectedScope: before.scope, expectedRevision: before.doorActionRevision,
            entityID: ArmHoldHome.garage, action: "open", now: ArmHoldHome.at(2)) != nil)
    }

    @Test("Goodnight arms while the card's Arm keys are held")
    func goodnightFree() async throws {
        let home = try disarmed(byThisCard: true)
        #expect(try home.tap("armHome", at: 5) == nil)
        let sent = ArmHoldSent()
        let result = try await executeAlarmAction(entityID: ArmHoldHome.panel, action: "armHome", isCurrent: { true },
            read: { ArmHoldHome.reading(ArmHoldHome.panel, await sent.count > 0 ? "armed_home" : "disarmed", at: 6) },
            send: { _ in await sent.add() }, wait: {}, confirmationAttempts: 3)
        #expect(result == .confirmed)
        #expect(await sent.count == 1)
    }

    @Test("A clock set back doesn't block")
    func clockSetBack() throws {
        #expect(try disarmed(byThisCard: true).tap("armHome", at: -30) != nil)
    }

    // MARK: The look

    @Test("The Arm keys are dimmed as long as they are held, then bright by an entry of their own, all from one read")
    func dimmed() throws {
        let home = try disarmed(byThisCard: true)
        #expect(home.card.actions == [.armHome, .armAway])
        #expect(home.cards.map(\.at) == ([0] + KeyHold.redraws + [Self.holds]).map(ArmHoldHome.at))
        #expect(home.cards.dropLast().allSatisfy { $0.card.armDimmed == true })
        #expect(home.cards.last?.card.armDimmed != true)
        try home.draw(at: 50)
        #expect(home.cards.map(\.at) == [50, 60, 120, Self.holds].map(ArmHoldHome.at))
        try home.draw(at: Self.holds + 1)
        #expect(home.cards.count == 1 && home.card.armDimmed != true)
    }

    @Test("After a held tap the new timeline's bright entry has moved with it")
    func brightMoves() throws {
        let home = try disarmed(byThisCard: true)
        #expect(try home.tap("armHome", at: Self.holds - 5) == nil)
        try home.draw(at: Self.holds - 4)
        #expect(home.card.armDimmed == true)
        #expect(home.cards.last?.at == ArmHoldHome.at(Self.holds - 5 + Self.more))
    }

    @Test("Disarm on the card isn't dimmed by it, only for its own 8 s")
    func disarmBright() throws {
        let home = try disarmed(byThisCard: true)
        home.set(ArmHoldHome.panel, "armed_away")
        try home.draw(at: 10)
        #expect(home.cards.map(\.at) == [10, 12, 18].map(ArmHoldHome.at))
        #expect(home.cards.allSatisfy { $0.card.armDimmed != true && ($0.card.disarmDimmed == true) == ($0.at < ArmHoldHome.at(18)) })
    }

    @Test("A stored file from before this rule is still read, and a stored card too")
    func olderFile() throws {
        let home = try disarmed(byThisCard: false)
        try home.editFile { $0["armHold"] = nil }
        #expect(try home.tap("armHome", at: 5) != nil)
        var card = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(home.card)) as? [String: Any])
        card["armDimmed"] = nil
        #expect(try JSONDecoder().decode(AlarmSnapshot.self, from: JSONSerialization.data(withJSONObject: card)).armDimmed == nil)
    }
}

private actor ArmHoldSent {
    private(set) var count = 0
    func add() { count += 1 }
}

/// A made-up home with its stored state, drawn and tapped the way the Alarm widget does it.
final class ArmHoldHome {
    static let garage = "cover.garage", lock = "lock.front", panel = "alarm_control_panel.home"
    let store: HaStateStore
    private let url: URL
    private var states = [garage: "closed", lock: "locked", panel: "disarmed"]
    /// The last timeline handed over, and its first card.
    private(set) var cards: [(at: Date, card: AlarmSnapshot)] = []
    private(set) var card = AlarmSnapshot.sample
    var garageStops = true

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: Self.panel, lockId: Self.lock,
                              lockName: "Front Door", doorIdsJson: #"["cover.garage"]"#, doorsChosen: true, garageId: Self.garage)
        store = HaStateStore(directory: url, initialConfig: config, initialScope: "fixture")
    }
    deinit { do { try FileManager.default.removeItem(at: url) } catch { print("fixture not removed: \(error)") } }

    static func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + seconds) }

    static func reading(_ id: String, _ state: String, at seconds: TimeInterval, features: Int = 11) -> HaStateReading {
        let json = #"{"entity_id":"\#(id)","state":"\#(state)","attributes":{"supported_features":\#(features),"device_class":"garage"}}"#
        return HaStateReading(entityID: id, json: json, checkedAt: at(seconds))
    }
    func set(_ id: String, _ state: String) { states[id] = state }

    /// The provider: reads the home unless a command runs, then hands over its timeline (`handedOver`, after a slow read).
    /// `noted`: false for a card from before the rule.
    func draw(at seconds: TimeInterval, unreachable: Bool = false, problem: String = "Can't reach home", handedOver: TimeInterval? = nil, noted: Bool = true) throws {
        let now = Self.at(seconds), handed = Self.at(handedOver ?? seconds), before = try store.snapshot()
        if before.alarmOperation?.pending != true {
            _ = try store.merge(unreachable ? [:] : Dictionary(uniqueKeysWithValues: states.map { ($0, Self.reading($0, $1, at: seconds, features: $0 == Self.garage && !garageStops ? 3 : 11)) }),
                expectedScope: before.scope, expectedAlarmRevision: before.alarmRevision,
                failures: unreachable ? states.mapValues { _ in problem } : [:], checkedAt: now)
        }
        let context = try store.snapshot(), first = alarmStoredSnapshot(context, now: now)
        cards = alarmWidgetCards(first, context, now: now, handedOver: handed)
        if noted {
            let holds = try store.noteAlarmKeys(cards, now: handed)
            cards = alarmWidgetCards(first, context, holds: holds, now: now, handedOver: handed)
        }
        card = cards[0].card
    }

    /// A tap on this key of the card as drawn. The command's id; nil: nothing was sent.
    func tap(_ action: String, at seconds: TimeInterval, on id: String = panel, jammedRetry: Bool = false) throws -> String? {
        try store.beginAlarmOperation(expectedScope: card.requestScope, expectedRevision: card.alarmRevision,
            entityID: id, action: action, jammedRetry: jammedRetry, now: Self.at(seconds))?.alarmOperation?.id
    }
    func end(_ id: String, error: String? = nil) throws {
        _ = try #require(try store.finishAlarmOperation(expectedScope: card.requestScope, operationID: id, error: error))
    }

    /// As with a full disk: the stored file can be read, but not written. The store sets its folder's rights itself at every access, so the file is locked.
    func lockFile(_ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: url.appendingPathComponent("ha-state.json").path)
    }
    /// Changes the stored file as `edit` does.
    func editFile(_ edit: (inout [String: Any]) throws -> Void) throws {
        let file = url.appendingPathComponent("ha-state.json")
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        try edit(&stored)
        try JSONSerialization.data(withJSONObject: stored).write(to: file)
    }
}
