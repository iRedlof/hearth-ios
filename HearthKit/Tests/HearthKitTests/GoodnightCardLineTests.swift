import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

@Suite("The Alarm card says Goodnight stopped while a door is still to be looked at")
struct GoodnightCardLineTests {
    private static let line = "Goodnight stopped"

    /// The alarm is armed, and a Goodnight runs since 0.
    private func running(lock: String = "unlocked", garage: String = "open") throws -> Home {
        let home = Home()
        home.set(Home.panel, "armed_home"); home.set(Home.lock, lock); home.set(Home.garage, garage)
        try home.draw(at: -60)
        #expect(try home.store.beginGoodnightNotice("run", entityID: Home.panel, action: "armNight", startedAt: Home.at(0)))
        return home
    }
    /// The card's Disarm at 10 ends at 12 as `end`, and its card comes at 12.25.
    private func disarmed(_ home: Home, _ end: AlarmStepEnd = .confirmed) throws {
        let id = try #require(try home.tap("disarm", at: 10))
        home.set(Home.panel, "disarmed")
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: id, end: end, now: Home.at(12)))
        try home.draw(at: 12.25)
    }
    private func says(_ home: Home) -> Bool { home.card.railDetail.contains(Self.line) }

    // MARK: When it stands there

    @Test("On the very card that Disarm brings, in place of the time and read out, if the front door or the garage isn't secure",
          arguments: ["locked", "unlocked", "jammed", "unavailable"], ["closed", "open", "closing", "unavailable"])
    func atTheDisarm(lock: String, garage: String) throws {
        let home = try running(lock: lock, garage: garage)
        try disarmed(home)
        let isSecure = lock == "locked" && garage == "closed"
        #expect(home.card.stateWord == "Disarmed" && home.card.actions == [.armHome, .armAway])
        #expect((home.card.railDetail == Self.line) == !isSecure)
        #expect((home.card.railDetailSpoken == Self.line) == !isSecure)
    }

    @Test("It goes once the front door has read locked and the garage shut, and doesn't come back")
    func untilSecure() throws {
        let home = try running()
        try disarmed(home)
        home.set(Home.lock, "locked")
        try home.draw(at: 20)
        #expect(says(home))
        home.set(Home.garage, "closed")
        try home.draw(at: 30)
        #expect(!says(home))
        home.set(Home.lock, "unlocked")
        try home.draw(at: 40)
        #expect(!says(home))
    }

    @Test("It goes by itself 30 minutes after the Disarm")
    func halfAnHour() throws {
        let home = try running()
        try disarmed(home)
        try home.draw(at: 1_700)
        let end = Home.at(10 + 1_800)
        #expect(home.cards.contains { $0.at == end })
        #expect(home.cards.allSatisfy { ($0.card.railDetail == Self.line) == ($0.at < end) })
    }

    @Test("A new Goodnight takes it away")
    func nextGoodnight() throws {
        let home = try running()
        try disarmed(home)
        #expect(try home.store.beginGoodnightNotice("next", entityID: Home.panel, action: "armNight", startedAt: Home.at(20)))
        try home.draw(at: 21)
        #expect(!says(home))
    }

    @Test("A second Disarm while the run still goes on changes nothing: the first one's time counts, and doors seen secure since then stay so", arguments: [false, true])
    func secondDisarm(secure: Bool) throws {
        let home = try running()
        let first = try #require(try home.tap("disarm", at: 10))
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: first, end: .failed("x"), now: Home.at(12)))
        if secure { home.set(Home.lock, "locked"); home.set(Home.garage, "closed") }
        try home.draw(at: 13)
        let before = try #require(try home.store.snapshot().goodnightStopped)
        #expect(before.at == Home.at(10) && before.isOver == secure)
        let second = try #require(try home.tap("disarm", at: 15))
        #expect(try home.store.snapshot().goodnightStopped == before)
        home.set(Home.panel, "disarmed")
        _ = try #require(try home.store.finishAlarmStep(expectedScope: "fixture", operationID: second, end: .confirmed, now: Home.at(17)))
        try home.draw(at: 17.25)
        #expect(says(home) == !secure)
    }

    @Test("Goodnight's Arm had left before the Disarm: it wasn't stopped")
    func afterItsArm() throws {
        let home = try running()
        try home.store.changeGoodnightNotice("run") { $0.sent(at: Home.at(5), reading: nil) }
        try disarmed(home)
        #expect(!says(home))
    }

    // MARK: What comes first

    @Test("Never beside another state of the alarm", arguments: ["triggered", "pending", "arming", "armed_home", "armed_night", "unavailable"])
    func otherStates(state: String) throws {
        let home = try running()
        try disarmed(home)
        #expect(says(home))
        home.set(Home.panel, state)
        try home.draw(at: 20)
        #expect(home.cards.allSatisfy { !$0.card.railDetail.contains(Self.line) && !$0.card.railDetailSpoken.contains(Self.line) })
    }

    @Test("The words of a Disarm that failed come first", arguments: [AlarmStepEnd.noAnswer, .notSent, .failed("x")])
    func disarmFailed(end: AlarmStepEnd) throws {
        let home = try running()
        try disarmed(home, end)
        #expect(home.card.operation != nil && !says(home))
    }

    @Test("A command of the front door comes first, running or failed; once it is done the line is back while the garage is open")
    func besideTheLock() throws {
        let home = try running()
        try disarmed(home)
        func lock(at seconds: TimeInterval, _ outcome: WidgetHeldOutcome?) throws {
            let id = try #require(try home.tap("lock", at: seconds, on: Home.lock))
            try home.draw(at: seconds + 1)
            #expect(home.card.lockProgress != nil && !says(home))
            _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: id, outcome: outcome, heldSince: nil, now: Home.at(seconds + 2)))
            if outcome == nil { home.set(Home.lock, "locked") }
            try home.draw(at: seconds + 2.25)
        }
        try lock(at: 13, .refused)
        #expect(home.card.lockHeld != nil && !says(home))
        try lock(at: 20, nil)
        #expect(says(home))
    }

    @Test("The home can't be reached: that comes first")
    func unreachable() throws {
        let home = try running()
        try disarmed(home)
        try home.draw(at: 20, unreachable: true)
        #expect(!says(home))
        try home.draw(at: 30)
        #expect(says(home))
    }

    // MARK: What the run says at its end

    @Test("Disarmed at the keypad: the run's end brings it. A garage that isn't on the card counts as open until it reads shut")
    func atTheKeypad() throws {
        let home = try running(lock: "locked", garage: "closed"), other = "cover.cellar"
        _ = try #require(try home.store.editConfig(expectedScope: "fixture") { $0.doorIdsJson = #"["cover.garage","cover.cellar"]"# })
        home.set(Home.panel, "disarmed")
        try home.draw(at: 15)
        #expect(!says(home))
        try home.store.noteGoodnightStop("run", GoodnightStop(isCertain: true, doors: "x", garages: [other], lock: false), now: Home.at(20))
        try home.draw(at: 21)
        #expect(says(home))
        _ = try #require(try home.store.merge([other: Home.reading(other, "closed", at: 30)], expectedScope: "fixture", checkedAt: Home.at(30)))
        try home.draw(at: 31)
        #expect(!says(home))
    }

    @Test("The run's end keeps the time of the card's Disarm, and takes the line away if Goodnight wasn't stopped after all", arguments: [true, false])
    func runEnds(stopped: Bool) throws {
        let home = try running()
        try disarmed(home)
        try home.store.noteGoodnightStop("run", stopped ? GoodnightStop(isCertain: true, doors: "x") : nil, now: Home.at(14))
        #expect(try home.store.snapshot().goodnightStopped?.at == (stopped ? Home.at(10) : nil))
        try home.draw(at: 15)
        #expect(says(home) == stopped)
        try home.store.noteGoodnightStop("another", nil, now: Home.at(16))
        #expect(try (home.store.snapshot().goodnightStopped != nil) == stopped)
    }

    @Test("Once the run has said what it left, the line waits only for that, whatever stands open besides", arguments: [
        (true, [Home.garage], ["lock", "garage"]), (true, [], ["lock"]), (false, [Home.garage], ["garage"]), (false, [], []), (false, ["cover.elsewhere"], []),
    ] as [(Bool, [String], [String])])
    func onlyWhatWasLeft(lock: Bool, garages: [String], waitsFor: [String]) throws {
        let home = try running()
        try disarmed(home)
        #expect(says(home))
        try home.store.noteGoodnightStop("run", GoodnightStop(isCertain: true, doors: "x", garages: garages, lock: lock), now: Home.at(14))
        try home.draw(at: 15)
        #expect(says(home) == !waitsFor.isEmpty)
        if waitsFor.contains("lock") { home.set(Home.lock, "locked") }
        try home.draw(at: 20)
        #expect(says(home) == waitsFor.contains("garage"))
        if waitsFor.contains("garage") { home.set(Home.garage, "closed") }
        try home.draw(at: 30)
        #expect(!says(home))
    }

    @Test("iOS ended Hearth, so the run never said what it left: the line waits for the front door and the garage", arguments: [Home.lock, Home.garage])
    func neverSaid(first: String) throws {
        let home = try running()
        try disarmed(home)
        #expect(try home.store.snapshot().goodnightStopped?.garages == nil && home.store.snapshot().goodnightStopped?.lock == nil)
        func secure(_ id: String) { home.set(id, id == Home.lock ? "locked" : "closed") }
        secure(first)
        try home.draw(at: 200)
        #expect(says(home))
        secure(first == Home.lock ? Home.garage : Home.lock)
        try home.draw(at: 210)
        #expect(!says(home))
    }

    @Test("Without a front door chosen in Hearth it asks to check the doors")
    func noFrontDoor() throws {
        let home = Home()
        _ = try #require(try home.store.editConfig(expectedScope: "fixture") { $0.lockId = "" })
        home.set(Home.panel, "armed_home"); home.set(Home.garage, "open")
        try home.draw(at: -60)
        #expect(try home.store.beginGoodnightNotice("run", entityID: Home.panel, action: "armNight", startedAt: Home.at(0)))
        try disarmed(home)
        #expect(home.card.railDetail == Self.line + "\nCheck the doors")
        home.set(Home.garage, "closed")
        try home.draw(at: 20)
        #expect(!says(home))
    }

    @Test("A notice kept before it knew its garages is still read, and the others with it")
    func noticeWithoutGarages() throws {
        let home = try running()
        try home.store.changeGoodnightNotice("run") {
            $0.goodnightEnded(leftAt: nil, action: "armNight", stop: GoodnightStop(isCertain: true, doors: "x", garages: ["cover.cellar"]))
        }
        #expect(try home.store.snapshot().armNotices.first?.stop?.garages == ["cover.cellar"])
        try home.editFile { file in
            var notices = try #require(file["armNotices"] as? [[String: Any]])
            var stop = try #require(notices[0]["stop"] as? [String: Any])
            #expect(stop.removeValue(forKey: "garages") != nil)
            notices[0]["stop"] = stop
            file["armNotices"] = notices
        }
        let notices = try home.store.snapshot().armNotices
        #expect(notices.map(\.operationID) == ["run"] && notices.first?.stop == GoodnightStop(isCertain: true, doors: "x"))
    }

    @Test("A stored file without it, or with one that can't be read, keeps the home and says nothing", arguments: [false, true])
    func olderFile(unreadable: Bool) throws {
        let home = try running()
        try disarmed(home)
        try home.editFile { $0["goodnightStopped"] = unreadable ? "x" : nil }
        try home.draw(at: 20)
        #expect(home.card.stateWord == "Disarmed" && !says(home))
    }
}
