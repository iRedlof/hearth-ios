import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A Disarm that got no answer, or never left, turned its key into "Check again" for as long as the alarm stayed on:
/// no reading gave it back (QA-500). Nothing here may send anything without a new tap (F-63).
/// Takes turns: every drawn card reads and writes the whole store file several times, and there are hundreds.
@Suite("A Disarm with no answer gets its key back once a later reading shows the alarm still on (QA-500)", .takesTurns(within: .seconds(30)))
struct DisarmComesBackTests {
    /// How a Disarm ends without anyone knowing whether the alarm heard it, or without leaving at all.
    enum Way: String, CaseIterable, Sendable {
        case timedOut, connectionLost, serverError, refusedThenChanged, refusedThenUnread, late, waitedForHearthsArm, iosEndedHearth
        var neverLeft: Bool { self == .late || self == .waitedForHearthsArm }
        /// Beside the returned Disarm, and what VoiceOver reads there.
        var warning: String { neverLeft ? "Disarm wasn't sent" : "No answer yet" }
        var spoken: String { neverLeft ? warning : "No answer from the alarm yet." }
        /// While the card has no Disarm.
        var unread: String { neverLeft ? "Disarm wasn't sent" : "No answer from the alarm" }
    }
    static let on = ["armed_home", "armed_away", "armed_night", "armed_vacation", "armed_custom_bypass", "arming", "pending", "triggered", "disarming"]
    private static let tapped: TimeInterval = 0, ended: TimeInterval = 30
    private static let unconfirmed = "Couldn't confirm · Refresh to check"
    private static let panel = AlarmKeyHome.panel, scope = "fixture"

    /// An armed home whose Disarm was tapped at 0 and ended at 30 in `way` (91 if iOS ended Hearth).
    private func failed(_ way: Way, from state: String = "armed_away") async throws -> (home: AlarmKeyHome, id: String) {
        let home = AlarmKeyHome()
        home.set(Self.panel, state)
        if way == .waitedForHearthsArm { try hearthsArm(home, at: -1) }
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: Self.tapped)), store = home.store
        #expect(home.key(.panel) == "disarm")
        let at = AlarmKeyHome.at
        switch way {
        case .late, .waitedForHearthsArm:
            // 10 s for Hearth's own Arm, then a read of over 5 s: past the 15 s from the tap.
            #expect(try store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: at(15.2), preflightEnded: at(15.1)) == .late(.hardCap))
            _ = try store.finishAlarmNotSent(expectedScope: Self.scope, operationID: id, now: at(Self.ended))
            return (home, id)
        case .timedOut: #expect(widgetSendFailure(URLError(.timedOut)) == .deliveryUnknown)
        case .connectionLost: #expect(widgetSendFailure(URLError(.networkConnectionLost)) == .deliveryUnknown)
        case .serverError: #expect(widgetSendFailure(HaError("Bad gateway", code: 502)) == .deliveryUnknown)
        case .refusedThenChanged: try await refused(state, then: state == "pending" ? "triggered" : "pending")
        case .refusedThenUnread: try await refused(state, then: nil)
        case .iosEndedHearth: break
        }
        #expect(try store.claimLockStepDispatch(expectedScope: Self.scope, operationID: id, now: at(1)) == .claimed)
        try store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
        _ = try store.observeAlarmOperation(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 20))
        if way == .iosEndedHearth {
            #expect(try store.expireAlarmOperation(now: at(91)).alarmOperation?.pending == false)
        } else {
            _ = try store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: Self.unconfirmed, now: at(Self.ended))
        }
        return (home, id)
    }

    /// Home Assistant answers the Disarm 401, and the panel then reads `then` (nil: it can't be read).
    private func refused(_ state: String, then: String?) async throws {
        let sent = Sent()
        let result = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true },
            read: {
                guard let shown = await sent.count > 0 ? then : state else { throw URLError(.timedOut) }
                return HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"\#(shown)","attributes":{}}"#, checkedAt: .now)
            },
            send: { _ in await sent.add(); throw HaError(HaClientText.notSent, code: 401) }, wait: {})
        #expect(result == .refusedUnconfirmed)
    }

    private func hearthsArm(_ home: AlarmKeyHome, at seconds: TimeInterval) throws {
        #expect(try home.store.claimHearthArm("arm", entityID: Self.panel, target: "armed_night", since: AlarmKeyHome.at(seconds - 1), now: AlarmKeyHome.at(seconds)))
        try home.store.endHearthArm("arm", .unknown)
    }

    private actor Sent {
        private(set) var count = 0
        func add() { count += 1 }
    }

    /// A tap on the returned key, as the card's runtime runs it: the panel reads `shown` before anything is sent, and
    /// `after` once a Disarm got there. How many were sent, and how it ended.
    private func tapsDisarm(_ home: AlarmKeyHome, at seconds: TimeInterval, panel shown: String) async throws -> (sent: Int, ending: AlarmActionResult) {
        let id = try #require(try home.tap(.panel, at: seconds)), sent = Sent()
        let ending = try await executeAlarmAction(entityID: Self.panel, action: "disarm", isCurrent: { true },
            read: {
                let state = await sent.count > 0 ? "disarmed" : shown
                return HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"\#(state)","attributes":{}}"#, checkedAt: AlarmKeyHome.at(seconds))
            },
            send: { _ in await sent.add() }, wait: {})
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: nil, now: AlarmKeyHome.at(seconds + 1))
        return (await sent.count, ending)
    }

    private func operation(_ home: AlarmKeyHome) throws -> AlarmOperation? { try home.store.snapshot().alarmOperation }
    private func title(_ home: AlarmKeyHome) -> String? { home.card.alarmKeyTitle(for: "disarm") }
    private func expectOnlyChecks(_ home: AlarmKeyHome, _ id: String) throws {
        #expect(home.key(.panel) == "" && !home.card.actions.contains(.armHome))
        #expect(try operation(home)?.id == id, "the warning stays")
    }

    // MARK: Every way in, every state

    @Test("Still on: Disarm is back, the warning stays, nothing is sent until a new tap", arguments: Way.allCases)
    func comesBack(way: Way) async throws {
        #expect(TakesTurns.held && TakesTurns.measured, "every case takes a turn, and the 30 s count")
        let (home, id) = try await failed(way)
        var unanswered: [String: Any] = [:]
        try home.editFile { unanswered = $0 }
        for state in Self.on {
            let which: Comment = "\(way) \(state)"
            try home.editFile { $0 = unanswered }       // each state from the same fresh, unanswered Disarm; one home for all, as 72 were slow
            home.set(Self.panel, state)
            try home.draw(at: 100)
            #expect(home.key(.panel) == "disarm" && title(home) == nil, which)
            #expect(home.card.actions == [.disarm] && home.card.actionSlots == [.disarm], which)
            #expect(home.card.commandFeedback == way.warning && home.card.railDetailSpoken == way.spoken, "\(way) \(state): \"Check again\" beside Disarm would be wrong")
            let waiting = try #require(try operation(home), which)
            #expect(waiting.id == id && !waiting.pending, "\(way) \(state): nothing began by itself")
            let again = try home.tap(.panel, at: 102)
            #expect(try again != nil && again != id && operation(home)?.pending == true, which)
            #expect(try home.tap(.panel, at: 104) == nil, "\(way) \(state): one tap, one Disarm")
            await TakesTurns.stepAside()
        }
    }

    @Test("A refresh, the app or a planned read brings it back without a tap on the key", arguments: ["", "panel"])
    func anyRead(place: String) async throws {
        let (home, _) = try await failed(.timedOut)
        try home.draw(at: 100, unreachable: true)
        #expect(home.key(.panel) == "")
        try home.refresh(named: place, at: 104)
        _ = try home.store.merge([Self.panel: home.reading(Self.panel, at: 106)], expectedScope: Self.scope)    // not by the widget
        try home.draw(at: 107, reads: false)
        #expect(home.key(.panel) == "disarm")
    }

    @Test("iOS ended Hearth during it: the first look at the card ends it, and that look's own reading brings Disarm back")
    func endedByTheLook() async throws {
        let home = AlarmKeyHome()
        home.set(Self.panel, "armed_away")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
        _ = try home.store.expireAlarmOperation(now: AlarmKeyHome.at(91))
        try home.draw(at: 91)
        #expect(home.key(.panel) == "disarm" && title(home) == nil)
        #expect(try operation(home)?.id == id)
    }

    // MARK: (a) The Disarm that waited for Hearth's own Arm

    @Test("Hearth's own Arm may still land: \"disarmed\" isn't believed yet, armed gives the key back")
    func hearthsOwnArm() async throws {
        for lands in [true, false] {
            let (home, id) = try await failed(.waitedForHearthsArm)
            home.set(Self.panel, "disarmed")
            try home.draw(at: 40)       // 41 s after that Arm: it may land until 60
            #expect(try operation(home)?.id == id && home.card.commandFeedback != nil)
            #expect(home.key(.panel) == "armHome")
            if lands { home.set(Self.panel, "armed_night") }
            try home.draw(at: 70)
            #expect(home.key(.panel) == (lands ? "disarm" : "armHome"))
            #expect(try (operation(home) == nil) != lands)
        }
    }

    // MARK: iOS ended Hearth during it

    @Test("Cut off by iOS, a Disarm or an Arm: nothing until 90 s are over, then a good reading brings Disarm back, and only a tap sends",
          arguments: ["disarm", "armHome"], [false, true])
    func cutOff(action: String, uncertain: Bool) async throws {
        let home = AlarmKeyHome(), store = home.store
        home.set(Self.panel, action == "disarm" ? "armed_away" : "disarmed")
        try home.draw(at: -600)
        #expect(home.key(.panel) == action)
        let id = try #require(try home.tap(.panel, at: 0))
        if uncertain { try store.markLockSendUncertain(expectedScope: Self.scope, operationID: id) }
        for early in [60.0, 90] {       // 90 s are not over at 90; the panel isn't read while it runs, so its state can't matter yet
            #expect(try store.expireAlarmOperation(now: AlarmKeyHome.at(early)).alarmOperation?.pending == true)
            try home.draw(at: early)
            #expect(home.key(.panel) == "" && home.card.alarmKeyTitle(for: action) == "Working…")
        }
        var running: [String: Any] = [:]
        try home.editFile { running = $0 }
        for state in ["armed_away", "pending", "triggered"] {
            let which: Comment = "\(action) \(uncertain) \(state)"
            try home.editFile { $0 = running }      // each state from the same command, still running at 90
            #expect(try operation(home)?.id == id && operation(home)?.pending == true, which)
            home.set(Self.panel, state)
            _ = try store.expireAlarmOperation(now: AlarmKeyHome.at(91))
            try home.draw(at: 91)
            #expect(home.key(.panel) == "disarm", which)
            #expect(title(home) == (action == "disarm" && !uncertain ? "Try again" : nil), which)
            #expect(try operation(home)?.id == id, "\(action) \(uncertain) \(state): nothing began by itself")
            let again = try #require(try home.tap(.panel, at: 93), which)
            #expect(try again != id && operation(home)?.action == "disarm", which)
            #expect(try home.tap(.panel, at: 95) == nil, "\(action) \(uncertain) \(state): one tap, one Disarm")
            await TakesTurns.stepAside()
        }
    }

    // MARK: "Disarming"

    @Test("\"Disarming\" shows the keys it shows without a failed Disarm, and Disarm is there however it ends, unless off", arguments: Way.allCases)
    func disarming(way: Way) async throws {
        let (home, id) = try await failed(way), plain = AlarmKeyHome()
        func alike(_ state: String, at: TimeInterval, _ which: Comment) throws {
            for house in [home, plain] {
                house.set(Self.panel, state)
                try house.draw(at: at)
            }
            #expect(home.key(.panel) == "disarm" && title(home) == nil, which)
            #expect(home.card.actions == plain.card.actions && home.card.actionSlots == plain.card.actionSlots, which)
            #expect(home.card.stateWord == plain.card.stateWord && home.card.tone == plain.card.tone && home.card.glyph == plain.card.glyph, which)
            #expect(try operation(home)?.id == id && home.card.commandFeedback == way.warning, which)
        }
        try alike("disarming", at: 100, "\(way) disarming")
        var after: [[String: Any]] = []
        for house in [home, plain] { try house.editFile { after.append($0) } }
        for next in ["armed_away", "arming", "pending", "triggered"] {
            try home.editFile { $0 = after[0] }     // each from the same "disarming" card
            try plain.editFile { $0 = after[1] }
            try alike(next, at: 110, "\(way) disarming, then \(next)")
            await TakesTurns.stepAside()
        }
    }

    // MARK: A Lock or Unlock after it (QA-504)

    @Test("A Lock or Unlock takes only the words away: the state, Disarm and what is owed about the Disarm stay", arguments: ["lock", "unlock"])
    func lockAfterIt(action: String) async throws {
        let (home, _) = try await failed(.timedOut)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("disarm-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let runs = GoodnightRunStore(directory: folder)
        let owed = try runs.disarmAlone(Self.panel, home: "home", now: AlarmKeyHome.at(0))
        home.set(AlarmKeyHome.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: 100)
        let word = home.card.stateWord
        let id = try #require(try home.tap(.door, at: 102))
        try home.draw(at: 102.1)
        #expect(home.card.stateWord == word && home.card.actionSlots == [.disarm])
        home.set(AlarmKeyHome.lock, action + "ed")
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: nil, now: AlarmKeyHome.at(105))
        try home.draw(at: 106)
        #expect(home.card.stateWord == word && home.key(.panel) == "disarm" && title(home) == nil)
        #expect(home.card.commandFeedback == nil, "the words are gone")
        #expect(try runs.check() == owed)
        #expect(try home.tap(.panel, at: 108) != nil)
        // The code that runs a Lock or Unlock never touches the Disarm's own notice.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for file in ["LockStepRuntime", "LockSafety"] {
            let text = try String(contentsOf: root.appendingPathComponent("Shared/\(file).swift"), encoding: .utf8)
            #expect(!text.contains("GoodnightShared") && !text.contains("GoodnightAlert"))
        }
    }

    // MARK: (b) A card already stuck by TestFlight 101

    /// Written by 101's own code (a4756484), see `Fixtures/README.txt`: the Disarm began at 0 and got no answer, or never left.
    private func from101(_ way: Way) throws -> AlarmKeyHome {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/ha-state-101-\(way == .late ? "not-sent" : "no-answer").json")
        let record = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let home = AlarmKeyHome()
        _ = try home.store.snapshot()
        try home.draw(at: -900)
        try home.editFile { $0 = record }
        let kept = try #require(try operation(home))
        #expect(kept.action == "disarm" && !kept.pending && kept.endedAt == nil)
        #expect(kept.startedAt == AlarmKeyHome.at(0) && (way == .late ? kept.notSent : kept.sendUncertain) == true)
        return home
    }

    @Test("A record from TestFlight 101: a reading counts from the last moment that Disarm could still run", arguments: [Way.timedOut, .late], ["armed_away", "pending", "triggered"])
    func stuckSince101(way: Way, state: String) throws {
        let home = try from101(way), id = try #require(try operation(home)).id
        home.set(Self.panel, state)
        try home.draw(at: 100)      // 90 s for the command, 10 s for its last request
        try expectOnlyChecks(home, id)
        try home.draw(at: 100.5)
        #expect(home.key(.panel) == "disarm" && title(home) == nil)
        #expect(home.card.commandFeedback == way.warning && home.card.railDetailSpoken == way.spoken)
        #expect(try operation(home)?.id == id)
        #expect(try home.tap(.panel, at: 102) != nil)
    }

    @Test("A record from TestFlight 101 goes for good once the alarm reads disarmed", arguments: [Way.timedOut, .late])
    func disarmedSince101(way: Way) throws {
        let home = try from101(way)
        home.set(Self.panel, "disarmed")
        try home.draw(at: 101)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 200)
        #expect(try operation(home) == nil)
        #expect(home.key(.panel) == "disarm" && home.card.commandFeedback == nil)
    }

    @Test("A Disarm cut off today and the one from TestFlight 101 give the same card", arguments: ["armed_away", "pending", "triggered"])
    func sameCardAs101(state: String) throws {
        let old = try from101(.timedOut), new = AlarmKeyHome()
        new.set(Self.panel, "armed_away")
        try new.draw(at: -600)
        let id = try #require(try new.tap(.panel, at: 0))
        try new.store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
        _ = try new.store.expireAlarmOperation(now: AlarmKeyHome.at(91))
        for home in [old, new] { home.set(Self.panel, state) }
        for (at, works) in [(95.0, false), (100.5, true)] {
            for home in [old, new] { try home.draw(at: at, unreachable: !works) }
            #expect(old.key(.panel) == new.key(.panel) && title(old) == title(new))
            #expect(old.card.actions == new.card.actions && old.card.actionSlots == new.card.actionSlots)
            #expect(old.card.stateWord == new.card.stateWord && old.card.commandFeedback == new.card.commandFeedback)
        }
        #expect(new.key(.panel) == "disarm" && old.card.railDetailSpoken == new.card.railDetailSpoken)
    }

    // MARK: A Disarm that arrives late

    @Test("It switched the alarm off after Disarm came back: a tap finds it off and sends nothing", arguments: Way.allCases)
    func alreadyOff(way: Way) async throws {
        let (home, _) = try await failed(way)
        try home.draw(at: 100)
        #expect(home.key(.panel) == "disarm")
        let tap = try await tapsDisarm(home, at: 102, panel: "disarmed")
        #expect(tap == (0, .confirmed))
        home.set(Self.panel, "disarmed")
        try home.draw(at: 104)
        #expect(home.key(.panel) == "armHome")
    }

    @Test("It switched the alarm off and someone armed it again: a tap sends exactly one Disarm", arguments: [false, true])
    func armedAgain(readBetween: Bool) async throws {
        let (home, _) = try await failed(.timedOut)
        if readBetween {
            home.set(Self.panel, "disarmed")
            try home.draw(at: 100)
        }
        home.set(Self.panel, "armed_home")
        try home.draw(at: 200)
        let tap = try await tapsDisarm(home, at: 202, panel: "armed_home")
        #expect(tap == (1, .confirmed))
    }

    // MARK: What gives nothing back

    @Test("A reading that began before the Disarm ended, or as it ended, gives nothing back, though it is saved after it",
          arguments: [Way.timedOut, .refusedThenChanged, .late], [20.5, 29.9, 30])
    func begunBefore(way: Way, begun: TimeInterval) async throws {
        let (home, id) = try await failed(way)
        _ = try #require(try home.store.merge([Self.panel: home.reading(Self.panel, at: begun)], expectedScope: Self.scope))
        try home.draw(at: 31, reads: false)
        try expectOnlyChecks(home, id)
        #expect(title(home) == "Check again")
    }

    @Test("A reading that began just after its end does", arguments: Way.allCases)
    func begunAfter(way: Way) async throws {
        let (home, _) = try await failed(way), end = way == .iosEndedHearth ? 90 : Self.ended
        _ = try home.store.merge([Self.panel: home.reading(Self.panel, at: end)], expectedScope: Self.scope)
        try home.draw(at: end + 0.05, reads: false)
        #expect(home.key(.panel) == "")
        _ = try home.store.merge([Self.panel: home.reading(Self.panel, at: end + 0.1)], expectedScope: Self.scope)
        try home.draw(at: end + 0.2, reads: false)
        #expect(home.key(.panel) == "disarm")
    }

    @Test("A read that fails, or a panel that isn't there, gives nothing back; the next good one does", arguments: Way.allCases)
    func failedRead(way: Way) async throws {
        let (home, id) = try await failed(way)
        try home.draw(at: 100, unreachable: true)
        try expectOnlyChecks(home, id)
        for state in ["unknown", "unavailable"] {
            home.set(Self.panel, state)
            try home.draw(at: 110)
            try expectOnlyChecks(home, id)
        }
        home.set(Self.panel, "armed_away")
        try home.draw(at: 120)
        #expect(home.key(.panel) == "disarm")
        try home.draw(at: 130, unreachable: true)
        try expectOnlyChecks(home, id)      // as on any card
        #expect(home.card.commandFeedback == way.unread)
        try home.draw(at: 140)
        #expect(home.key(.panel) == "disarm")
    }

    @Test("A reading over 15 minutes old gives nothing back")
    func oldReading() async throws {
        let (home, id) = try await failed(.timedOut)
        try home.draw(at: 100)
        #expect(home.key(.panel) == "disarm")
        try home.draw(at: 100 + 901, reads: false)
        try expectOnlyChecks(home, id)
        #expect(home.card.commandFeedback == Way.timedOut.unread)
    }

    @Test("While it runs its key sends nothing, and no second one gets in")
    func stillRunning() async throws {
        let home = AlarmKeyHome()
        home.set(Self.panel, "armed_away")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        try home.store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
        _ = try home.store.observeAlarmOperation(expectedScope: Self.scope, operationID: id, reading: home.reading(Self.panel, at: 50))
        try home.draw(at: 60)
        #expect(home.key(.panel) == "" && title(home) == "Working…")
        let now = try home.store.snapshot()
        #expect(try home.store.beginAlarmOperation(expectedScope: now.scope, expectedRevision: now.alarmRevision, entityID: Self.panel,
                                                   action: "disarm", now: AlarmKeyHome.at(60)) == nil)
    }

    // MARK: Disarmed after all

    @Test("Read as disarmed: the warning goes for good, also when the alarm is armed elsewhere later", arguments: Way.allCases)
    func disarmed(way: Way) async throws {
        let (home, _) = try await failed(way)
        home.set(Self.panel, "disarmed")
        try home.draw(at: 100)
        #expect(home.key(.panel) == "armHome" && home.card.commandFeedback == nil)
        #expect(try operation(home) == nil)
        for (index, state) in ["triggered", "armed_away"].enumerated() {
            home.set(Self.panel, state)
            try home.draw(at: 200 + Double(index) * 100)
            #expect(home.key(.panel) == "disarm" && title(home) == nil && home.card.commandFeedback == nil)
        }
    }

    @Test("\"disarmed\" from before it ended doesn't take the warning away")
    func disarmedBefore() async throws {
        let (home, id) = try await failed(.timedOut)
        home.set(Self.panel, "disarmed")
        _ = try home.store.merge([Self.panel: home.reading(Self.panel, at: 29)], expectedScope: Self.scope)
        #expect(try operation(home)?.id == id)
    }

    // MARK: The double-tap rule

    @Test("Disarm in the place of a tapped \"Check again\" waits its second, never while the alarm goes off", arguments: ["armed_away", "pending", "triggered"])
    func doubleTap(state: String) async throws {
        let (home, id) = try await failed(.timedOut)
        home.set(Self.panel, state)
        try home.draw(at: 100, unreachable: true)
        try home.checkAgain(.panel, at: 105)
        try home.draw(at: 105.3)
        #expect(home.key(.panel) == "disarm")
        let early = try home.tap(.panel, at: 105.6)
        #expect((early != nil) == (state == "triggered"))
        guard early == nil else { return }
        #expect(try operation(home)?.id == id)
        #expect(try home.tap(.panel, at: 106.4) != nil)
    }

    // MARK: What stays as it is

    @Test("An Arm with no answer, or never sent, still only checks", arguments: [false, true])
    func armUnchanged(neverLeft: Bool) throws {
        let home = AlarmKeyHome()
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        if neverLeft { _ = try home.store.finishAlarmNotSent(expectedScope: Self.scope, operationID: id, now: AlarmKeyHome.at(30)) } else {
            try home.store.markLockSendUncertain(expectedScope: Self.scope, operationID: id)
            _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: Self.unconfirmed, now: AlarmKeyHome.at(30))
        }
        try home.draw(at: 100)
        #expect(home.key(.panel) == "" && home.card.alarmKeyTitle(for: "armHome") == "Check again")
        #expect(home.card.commandFeedback == (neverLeft ? "Arm wasn't sent · Check again" : "No answer from the alarm"))
        #expect(try operation(home)?.id == id)
    }

    @Test("A Disarm that plainly failed still says \"Try again\"")
    func plainFailure() throws {
        let home = AlarmKeyHome()
        home.set(Self.panel, "armed_away")
        try home.draw(at: -600)
        let id = try #require(try home.tap(.panel, at: 0))
        _ = try home.store.finishAlarmOperation(expectedScope: Self.scope, operationID: id, error: Self.unconfirmed, now: AlarmKeyHome.at(30))
        try home.draw(at: 100)
        #expect(home.key(.panel) == "disarm" && title(home) == "Try again" && home.card.commandFeedback == "Didn't disarm")
    }
}
