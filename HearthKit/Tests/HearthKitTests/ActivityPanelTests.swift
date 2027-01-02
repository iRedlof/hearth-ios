import Testing
import Foundation
@testable import HearthKit

private let unreachable = "Can't reach Home Assistant"

@Suite("Activity two-panel")
struct ActivityPanelTests {
    private let now = Date(timeIntervalSince1970: 1_793_354_400)   // 2026-10-30 10:00 UTC
    private let utc = TimeZone(identifier: "UTC") ?? .gmt
    private let posix = Locale(identifier: "en_US_POSIX")

    private func item(_ minutesAgo: Double, _ kind: ActivityKind, _ name: String, _ action: String,
                      by: String? = nil) -> ActivityItem {
        ActivityItem(at: now.addingTimeInterval(-minutesAgo * 60), kind: kind, text: "\(name) \(action)", by: by,
                     entityId: "x.\(name)", name: name, action: action, eventKey: "\(name)|\(action)")
    }
    private var five: [ActivityItem] {
        [item(5, .garage, "Garage", "closed", by: "Ring Armed & Home routine"), item(30, .alarm, "Home Alarm", "disarmed"),
         item(60, .lock, "Front Door", "unlocked"), item(105, .door, "Back Door", "opened"),
         item(150, .charge, "Tesla", "plugged in")]
    }
    private func panel(_ snap: ActivitySnapshot) -> ActivityPanel {
        activityPanel(snap, now: now, zone: utc, locale: posix)
    }

    @Test("The rail is the latest event; the body has a row per other device, what was opened last first")
    func ready() {
        let result = panel(ActivitySnapshot(items: five, checkedAt: "10:00 AM"))
        // A garage or door that closed is "shut", on one sub-line with its time; then who did it.
        #expect(result.rail == PanelRail(icon: "door.garage.closed", word: "Garage",
                                         detail: "shut · 9:55 AM\nby Ring Armed & Home routine", tone: .unknown))
        #expect(result.rows.map(\.name) == ["Back Door", "Front Door", "Home Alarm", "Tesla"])
        #expect(result.rows.map(\.lines) == [["Opened 8:15 AM"], ["Unlocked 9:00 AM"], ["Disarmed 9:30 AM"], ["Plugged in 7:30 AM"]])
        #expect(result.rows.map(\.icon) == ["door.left.hand.open", "lock.open.fill", "shield.fill", "bolt.fill"])
        #expect(result.prompt == nil)
        #expect(result.note == nil)
        #expect(result.checked == "10:00 AM")
        // One left over is shown instead of a "+1 more" line; "+N more" is for two or more.
        let page = panelRowPage(result.rows, limit: 3)
        #expect(page.shown.count == 4)
        #expect(page.moreLabel == nil)
        #expect(panelRowPage(result.rows, limit: 2).moreLabel == "+2 more")
    }

    @Test("Activity only informs: its rail is always neutral")
    func neutral() {
        #expect(panel(ActivitySnapshot(items: [item(5, .alarm, "Home Alarm", "triggered")], checkedAt: "")).rail.tone == .unknown)
    }

    @Test("Rows have distinct identities even when events share a key")
    func identities() {
        let twins = [item(5, .garage, "Garage", "closed"), item(6, .garage, "Garage", "opened"), item(6, .garage, "Garage", "opened"),
                     item(7, .door, "Back Door", "opened"), item(7, .door, "Back Door", "opened")]
        let rows = panel(ActivitySnapshot(items: twins, checkedAt: "")).rows
        #expect(rows.count == 2 && Set(rows.map(\.id)).count == 2)
    }

    @Test("One event alone says nothing else happened")
    func single() {
        let result = panel(ActivitySnapshot(items: [five[0]], checkedAt: "10:00 AM"))
        #expect(result.rail.word == "Garage")
        #expect(result.rows.isEmpty)
        #expect(result.note == "Nothing else recent")
        #expect(result.prompt == nil)
    }

    @Test("Events older than a day are left out")
    func window() {
        let old = item(25 * 60, .lock, "Front Door", "locked")
        let result = panel(ActivitySnapshot(items: [five[0], old], checkedAt: "10:00 AM"))
        #expect(result.rows.isEmpty)
        let quiet = panel(ActivitySnapshot(items: [old], checkedAt: "10:00 AM", state: .empty))
        #expect(quiet.rail == PanelRail(icon: "clock.arrow.circlepath", word: "Quiet",
                                        detail: "No events in the last 24 hours", tone: .unknown))
        // Said once, on the rail: the body stays empty.
        #expect(quiet.prompt == nil)
        #expect(quiet.note == nil)
    }

    @Test("Unreachable keeps the last-known events and says why")
    func failed() {
        let result = panel(ActivitySnapshot(items: five, checkedAt: "8:00 AM", state: .failed, error: unreachable))
        #expect(result.rail.word == "Garage")
        #expect(result.rail.tone == .unknown)
        // The time moves into the reason line, so it never reads as a fresh check.
        #expect(result.notice == "\(unreachable) · last checked 8:00 AM")
        #expect(result.rows.count == 4)
        #expect(result.checked == nil)
        let nothing = panel(ActivitySnapshot(items: [], checkedAt: "", state: .failed, error: unreachable))
        #expect(nothing.rail == PanelRail(icon: "clock.arrow.circlepath", word: "Can't read", detail: "Home is unreachable", tone: .unknown))
        #expect(nothing.prompt == PanelPrompt(message: unreachable, action: nil))
    }

    @Test("Not set up and loading")
    func prompts() {
        let setup = panel(ActivitySnapshot(items: [], checkedAt: "", state: .setup))
        #expect(setup.rail == panelConnectRail(icon: "clock.arrow.circlepath"))
        #expect(setup.prompt == PanelPrompt(message: "Connect Home Assistant", action: .connect, keyOnly: true))
        #expect(panel(.loading).rail == panelCheckingRail(icon: "clock.arrow.circlepath"))
    }

    @Test("An older cached event with one label still splits into name and action")
    func legacy() {
        let legacy = ActivityItem(at: now.addingTimeInterval(-300), kind: .lock, text: "Front Door locked", by: nil)
        let earlier = ActivityItem(at: now.addingTimeInterval(-600), kind: .door, text: "Back Door closed", by: nil)
        let result = panel(ActivitySnapshot(items: [legacy, earlier], checkedAt: ""))
        #expect(result.rail.word == "Front Door")
        #expect(result.rail.detail == "locked · 9:55 AM")
        #expect(result.rows.map(\.name) == ["Back Door"] && result.rows.map(\.lines) == [["Shut 9:50 AM"]])
    }

    @Test("A lock that was unlocked last has the open lock, in its row and on the rail; any other the closed one")
    func unlockedGlyph() {
        let glyphs = { (kind: ActivityKind, action: String) -> [String] in
            let lock = self.item(5, kind, "Gate", action)
            let row = self.panel(ActivitySnapshot(items: [self.item(1, .alarm, "Home Alarm", "disarmed"), lock], checkedAt: "")).rows
            return row.map(\.icon) + [self.panel(ActivitySnapshot(items: [lock], checkedAt: "")).rail.icon]
        }
        #expect(glyphs(.lock, "unlocked") == ["lock.open.fill", "lock.open.fill"])
        #expect(glyphs(.lock, "open") == ["lock.open.fill", "lock.open.fill"])
        #expect(glyphs(.lock, "locked") == ["lock.fill", "lock.fill"])
        #expect(glyphs(.lock, "jammed") == ["lock.fill", "lock.fill"])
        #expect(glyphs(.carLock, "unlocked") == ["car.fill", "car.fill"])
    }

    @Test("Each kind of event has its glyph")
    func icons() {
        #expect(activityIcon(.alarm) == "shield.fill")
        #expect(activityIcon(.lock) == "lock.fill")
        #expect(activityIcon(.carLock) == "car.fill")
        #expect(activityIcon(.garage) == "door.garage.closed")
        #expect(activityIcon(.door) == "door.left.hand.closed")
        #expect(activityIcon(.charge) == "bolt.fill")
    }
}
