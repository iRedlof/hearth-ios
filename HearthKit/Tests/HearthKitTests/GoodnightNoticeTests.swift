import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The words of Goodnight's notification (F-61b): what to check if iOS ends the run, and what failed when
/// nobody saw the answer.
@Suite("Goodnight's notification names what to check (QA-204)")
struct GoodnightNoticeTests {
    typealias House = GoodnightHouse
    private static let may = "Goodnight may not have finished", finish = "Goodnight didn't finish", arm = "Goodnight didn't arm the alarm"

    /// The last notification, and every one before it.
    private final class Shown: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [GoodnightNotice?] = []
        private var due: [TimeInterval?] = []
        var all: [GoodnightNotice?] { lock.withLock { stored } }
        var times: [TimeInterval?] { lock.withLock { due } }
        var alert: GoodnightAlert {
            GoodnightAlert(show: { notice, after in self.add(notice, after) }, remove: { self.add(nil, nil) })
        }
        private func add(_ notice: GoodnightNotice?, _ after: TimeInterval?) { lock.withLock { stored.append(notice); due.append(after) } }
    }

    /// `seen` false: the answer comes too late to be seen.
    private static func goodnight(_ house: House, ha: HaConfig? = nil, seen: Bool = true) async -> Shown {
        let (shown, ha, config) = (Shown(), ha ?? house.haConfig(), GoodnightConfig(enabled: true))
        if !seen { house.closing = 3; let before = house.before; house.before = { if $0 == 0 { house.pass(40) }; await before?($0) } }
        let clock = house.clock()
        _ = await shown.alert.covering(clock, home: "home", store: nil, steps: GoodnightRuntime.steps(config: config, haConfig: ha)) {
            await house.run(config, ha: ha, clock: clock, ours: $0, open: $1)
        }
        return shown
    }

    // MARK: - If iOS ends the run

    /// The garage gets its own name once it is read, and each name goes once its step is seen done. The time it is due stays the same.
    @Test func eachNameGoesAsItsStepSucceeds() async {
        let shown = await Self.goodnight(House())
        #expect(shown.all == [GoodnightNotice(title: Self.may, body: "Check the garage, Test Door and the alarm."),
                              GoodnightNotice(title: Self.may, body: "Check Test garage, Test Door and the alarm."),
                              GoodnightNotice(title: Self.may, body: "Check Test garage and the alarm."),
                              GoodnightNotice(title: Self.may, body: "Check Test garage."), nil, nil])
        let due = shown.times.compactMap { $0 }
        #expect(due[0] == GoodnightAlert.delay && zip(due, due.dropFirst()).allSatisfy { $0 > $1 }, "still \(GoodnightAlert.delay) s after the action")
    }

    /// "the garage" only for one Home Assistant has no name for, or before it is read.
    @Test func aGarageWithoutANameIsTheGarage() async {
        let house = House([(id: House.garage, state: "open", more: #","device_class":"garage","supported_features":15"#)])
        house.status = ["/api/services/cover/close_cover": 400]
        let shown = await Self.goodnight(house, ha: house.haConfig(lock: "", panel: ""), seen: false)
        #expect(shown.all == [GoodnightNotice(title: Self.may, body: "Check the garage."), GoodnightNotice(title: Self.finish, body: "Garage didn't close.")])
    }

    @Test(arguments: [(["the garage"], "Check the garage."), (["the garage", "Test Door"], "Check the garage and Test Door."),
                      (["A", "B", "Test Door"], "Check A, B and Test Door."),
                      (["A", "B", "Test Door", "the alarm"], "Check the doors and the alarm."), (["A", "B", "C", "Test Door"], "Check the doors.")])
    func moreThanThreeAreNotListed(open: [String], body: String) {
        #expect(GoodnightNotice.pending(open) == GoodnightNotice(title: Self.may, body: body))
    }

    /// Lights only: nothing to schedule. No name for a step the run doesn't have.
    @Test func onlyTheRunsOwnStepsAreNamed() async {
        let house = House([House.light("test_lamp")])
        #expect(await Self.goodnight(house, ha: house.haConfig(garage: nil, lock: "", panel: "")).all.allSatisfy { $0 == nil })
        let door = House([(id: House.door, state: "unlocked", more: "")])
        #expect(await Self.goodnight(door, ha: door.haConfig(garage: nil, panel: "")).all.first
            == GoodnightNotice(title: Self.may, body: "Check Test Door."))
    }

    /// The names Home Assistant gives the garages, once they are read; one that isn't a garage goes.
    @Test func severalGaragesGoByName() async {
        let blind = (id: "cover.test_blind", state: "open", more: #","device_class":"blind""#)
        let house = House([House.cover("cover.test_a", "open", name: "Left bay"), House.cover("cover.test_b", "open", name: "Right bay"), blind])
        let shown = await Self.goodnight(house, ha: house.haConfig(doors: ["cover.test_a", "cover.test_b", "cover.test_blind"], garage: nil, lock: "", panel: ""))
        #expect(shown.all.first == GoodnightNotice(title: Self.may, body: "Check Test A, Test B and Test Blind."))
        #expect(shown.all.contains(GoodnightNotice(title: Self.may, body: "Check Left bay and Right bay.")))
    }

    // MARK: - What failed, unseen

    @Test func aFailureNamesItselfAndLightsAloneNeverDo() async {
        let garage = House(); garage.status = ["/api/services/cover/close_cover": 400]
        #expect(await Self.goodnight(garage, seen: false).all.last == GoodnightNotice(title: Self.finish, body: "Test garage didn't close."))
        let lights = House(); lights.ignored = ["light.test_lamp", "light.test_spot"]
        #expect(await Self.goodnight(lights, seen: false).all.last == .some(nil))
        let both = House(); both.ignored = ["light.test_spot"]; both.status = garage.status
        #expect(await Self.goodnight(both, seen: false).all.last
            == GoodnightNotice(title: Self.finish, body: "Test garage didn't close. Some lights weren't turned off."))
    }

    /// The alarm alone: its own title, unless it is armed or nobody knows.
    @Test(arguments: [("armed_home", arm, "The alarm was already armed Home, so it wasn't changed to Night."),
                      ("triggered", arm, "The alarm is going off, so Goodnight didn't change it."),
                      ("unavailable", arm, "Check the alarm.")])
    func anAlarmLeftAsItWasSaysWhy(state: String, title: String, body: String) async {
        let house = House()
        house.set(House.panel, state)
        #expect(await Self.goodnight(house, seen: false).all.last == GoodnightNotice(title: title, body: body))
    }

    @Test func anUnconfirmedArmAndOneInAnotherModeDidntFinish() async {
        for (ends, title, body) in [("armed_away", Self.finish, "The alarm is armed Away, not Night."), ("disarmed", "Couldn't confirm the alarm armed", "Check the alarm.")] {
            let house = House(); house.endsAs = ends
            #expect(await Self.goodnight(house, seen: false).all.last == GoodnightNotice(title: title, body: body))
        }
    }

    @Test func aSeenAnswerLeavesNoNotice() async {
        let house = House(); house.status = ["/api/services/cover/close_cover": 400]
        #expect(await Self.goodnight(house).all.last == .some(nil))
    }
}
