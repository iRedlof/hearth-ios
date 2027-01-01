import Foundation
import Testing
@testable import HearthKit

/// The Alarm card's next reading while the panel is arming, whoever armed it (QA-718).
@Suite("While the panel is arming the card reads again soon, but not without an end")
struct AlarmArmingReadTests {
    private static let panel = "alarm_control_panel.home"
    private static let armed = Date(timeIntervalSince1970: 1_800_000_000)
    private static let config = HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: panel)

    private static func at(_ seconds: TimeInterval) -> Date { armed.addingTimeInterval(seconds) }

    /// The card's stored panel; `changed`: its last change, in seconds after the Arm by the phone's clock.
    private static func context(_ state: String = "arming", changed: TimeInterval = 0, failed: Bool = false,
                                notices: [ArmNotice] = []) -> HaStoreSnapshot {
        context(state, lastChanged: at(changed).ISO8601Format(), failed: failed, notices: notices)
    }
    private static func context(_ state: String, lastChanged: String?, failed: Bool = false,
                                notices: [ArmNotice] = [], exitDelay: TimeInterval? = nil) -> HaStoreSnapshot {
        let since = lastChanged.map { #""last_changed":"\#($0)","# } ?? ""
        let json = #"{"entity_id":"\#(panel)","state":"\#(state)",\#(since)"attributes":{"supported_features":7\#(exitDelay.map { ",\"exit_delay\":\($0)" } ?? "")}}"#
        return HaStoreSnapshot(config: config, scope: "fixture",
            readings: [panel: HaStateReading(entityID: panel, json: json, checkedAt: at(7))],
            failures: failed ? [panel: HaStateFailure(message: "Can't reach home", checkedAt: at(67))] : [:], armNotices: notices)
    }
    /// Seconds after the Arm; nil: the ordinary refresh.
    private static func next(_ context: HaStoreSnapshot, at seconds: TimeInterval) -> TimeInterval? {
        alarmProgressTimeline(context, now: at(seconds)).reloadAt?.timeIntervalSince(armed)
    }

    @Test("Read 7 s after Goodnight's Arm, the card reads again after a minute: just after a 60 s exit delay")
    func afterGoodnight() {
        #expect(Self.next(Self.context(), at: 7) == 67)
    }

    @Test("The panel says how long its exit delay is: the card reads just after its end, and a minute later if it is still arming",
          arguments: [(30.0, 7.0, 32.0), (30, 32, 92), (120, 7, 67), (120, 67, 122)] as [(TimeInterval, TimeInterval, TimeInterval)])
    func afterExitDelay(delay: TimeInterval, now: TimeInterval, next: TimeInterval) {
        #expect(Self.next(Self.context("arming", lastChanged: Self.at(0).ISO8601Format(), exitDelay: delay), at: now) == next)
    }

    @Test("A panel that stays on arming: a few early readings in three hours, whatever the home's clock says",
          arguments: [(0.0, 5), (240, 9), (3600, 5), (-240, 1), (-3600, 0)] as [(TimeInterval, Int)])
    func ends(clockAhead: TimeInterval, early: Int) {
        let context = Self.context(changed: clockAhead)
        var now: TimeInterval = 7, count = 0
        while now < 3 * 3600 {
            if let next = Self.next(context, at: now) {
                count += 1
                now = next
            } else {
                now += 15 * 60          // the ordinary refresh
            }
        }
        #expect(count == early)
    }

    @Test("The home's clock an hour ahead: the ordinary refresh")
    func hourAhead() {
        #expect(Self.next(Self.context(changed: 3600), at: 7) == nil)
    }

    @Test("After a failed reading it reads again after a minute, within the same 5 minutes",
          arguments: [(67.0, 127.0), (299, 359), (300, nil), (900, nil)] as [(TimeInterval, TimeInterval?)])
    func failedReading(now: TimeInterval, next: TimeInterval?) {
        #expect(Self.next(Self.context(failed: true), at: now) == next)
    }

    @Test("Any other state: the ordinary refresh", arguments: ["armed_night", "armed_away", "disarmed", "pending", "unavailable"])
    func otherStates(state: String) {
        #expect(Self.next(Self.context(state), at: 7) == nil)
    }

    @Test("No last change, or one that is no time: the ordinary refresh", arguments: [nil, "", "yesterday"] as [String?])
    func unknownChange(lastChanged: String?) {
        #expect(Self.next(Self.context("arming", lastChanged: lastChanged), at: 7) == nil)
    }

    @Test("An earlier reading for an owed Arm notice still wins")
    func noticeWins() {
        let arm = AlarmOperation(entityID: Self.panel, action: "armAway", startedAt: Self.armed)
        #expect(Self.next(Self.context(notices: [ArmNotice(arm, exitDelay: nil)]), at: 7) == 41)
    }
}
