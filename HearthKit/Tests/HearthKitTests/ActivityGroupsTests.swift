import Testing
import Foundation
@testable import HearthKit

/// The Activity widget's rows: one per device, and nothing jammed or opened last hides behind a bare number.
@Suite("Activity, one row per device")
struct ActivityGroupsTests {
    private let now = Date(timeIntervalSince1970: 1_793_354_400)   // 2026-10-30 10:00 UTC
    private let utc = TimeZone(identifier: "UTC") ?? .gmt
    private let posix = Locale(identifier: "en_US_POSIX")

    private func item(_ minutesAgo: Double, _ kind: ActivityKind, _ name: String, _ action: String,
                      by: String? = nil) -> ActivityItem {
        ActivityItem(at: now.addingTimeInterval(-minutesAgo * 60), kind: kind, text: "\(name) \(action)", by: by,
                     entityId: "x.\(name)", name: name, action: action, eventKey: "\(minutesAgo)|\(name)|\(action)")
    }
    private func groups(_ items: [ActivityItem]) -> [ActivityGroupRow] {
        activityGroups(items, now: now, zone: utc, locale: posix)
    }
    /// The count under the first `limit` rows.
    private func more(_ rows: [ActivityGroupRow], after limit: Int) -> [String] {
        activityMoreLabels(panelPage(rows, limit: limit), all: rows)
    }
    /// On the rail in every home below.
    private var newest: ActivityItem { item(1, .garage, "Garage", "closed") }

    @Test("Repeats become one counted row that also says what happened last")
    func repeats() {
        let rows = groups([newest, item(10, .door, "Side Door", "closed"), item(12, .door, "Side Door", "opened"),
                           item(40, .door, "Side Door", "opened"), item(90, .lock, "Front Door", "locked", by: "Night routine")])
        #expect(rows.map(\.name) == ["Side Door", "Front Door"])
        #expect(rows[0].lines == ["Opened 2 times · shut 9:50 AM"])
        #expect(rows[0].shortest == "Shut 9:50 AM")
        #expect(rows[1].lines == ["Locked 8:30 AM · by Night routine", "Locked 8:30 AM"])
    }

    @Test("Jammed first, then opened last, then the newest, whatever their times")
    func order() {
        let rows = groups([newest, item(2, .alarm, "Home Alarm", "disarmed"), item(3, .lock, "Gate", "locked"),
                           item(50, .door, "Tool Room", "opened"), item(60, .door, "Side Door", "opened"),
                           item(300, .lock, "Front Door", "jammed")])
        #expect(rows.map(\.name) == ["Front Door", "Tool Room", "Side Door", "Home Alarm", "Gate"])
        #expect(rows.map(\.standing) == [.jammed, .open, .open, .rest, .rest])
        #expect(rows.map(\.urgent) == [true, false, false, false, false])
    }

    @Test("An alarm still going off stands above a jam, so the first row always shows it")
    func goingOff() {
        let rows = groups([newest, item(2, .lock, "Front Door", "jammed"), item(9, .alarm, "Home Alarm", "alarm triggered")])
        #expect(rows.map(\.standing) == [.goingOff, .jammed])
        #expect(rows.first?.name == "Home Alarm")
    }

    @Test("A jam that is the newest event keeps its red row")
    func newestJam() {
        let rows = groups([item(1, .lock, "Front Door", "jammed"), item(3, .lock, "Front Door", "unlocked"),
                           item(9, .door, "Side Door", "closed")])
        #expect(rows.map(\.name) == ["Front Door", "Side Door"])
        #expect(rows.first?.urgent == true && rows.first?.lines == ["Jammed 9:59 AM"])
        #expect(groups([item(1, .lock, "Front Door", "jammed")]).map(\.urgent) == [true])
    }

    @Test("A solved jam shows both events in time order, not in red, and counts as nothing")
    func solvedJam() {
        let rows = groups([newest, item(5, .alarm, "Home Alarm", "disarmed"),
                           item(20, .lock, "Front Door", "locked"), item(22, .lock, "Front Door", "jammed")])
        #expect(rows.map(\.name) == ["Home Alarm", "Front Door"])
        #expect(rows.last?.lines == ["Jammed 9:38 AM · locked 9:40 AM"])
        #expect(rows.last?.shortest == "Jammed 9:38 AM · locked 9:40 AM")
        #expect(rows.last?.standing == .rest)
        #expect(more(rows, after: 1) == ["+1 more"])
    }

    @Test("The device on the rail isn't told twice; its count, or a jam before, is told")
    func railDevice() {
        let shut = item(1, .garage, "Garage", "closed"), door = item(9, .door, "Side Door", "closed")
        #expect(groups([shut, item(5, .garage, "Garage", "opened"), door]).map(\.name) == ["Side Door"])
        let twice = groups([shut, item(5, .garage, "Garage", "opened"), door, item(20, .garage, "Garage", "opened")])
        #expect(twice.map(\.name) == ["Garage", "Side Door"])
        #expect(twice.first?.lines == ["Opened 2 times · shut 9:59 AM"])
        let jam = groups([item(1, .lock, "Front Door", "locked"), item(3, .lock, "Front Door", "jammed"), door])
        #expect(jam.map(\.name) == ["Front Door", "Side Door"])
        #expect(jam.first?.urgent == false)
    }

    @Test("The count names what it hides: jammed and open, then only jammed where there is no room")
    func moreNames() {
        let jams = [item(2, .lock, "Front Door", "jammed"), item(3, .lock, "Gate", "jammed")]
        let open = item(50, .door, "Tool Room", "opened"), quiet = item(4, .alarm, "Home Alarm", "disarmed")
        let rows = groups([newest, open, quiet] + jams)
        #expect(more(rows, after: 1) == ["+3 more · 1 jammed, 1 open", "+3 more · 1 jammed"])
        #expect(more(rows, after: 2) == ["+2 more · 1 open"])
        #expect(more(rows, after: 3) == ["+1 more"])
        #expect(more(rows, after: 4).isEmpty)
        let two = groups([newest, item(50, .door, "Tool Room", "opened"), item(60, .door, "Side Door", "opened"),
                          item(70, .garage, "Shed", "opened"), quiet])
        #expect(more(two, after: 1) == ["+3 more · 2 open"])
    }

    @Test("A door opened and shut again inside the hidden rows doesn't count as open")
    func shutAgain() {
        let rows = groups([newest, item(2, .alarm, "Home Alarm", "disarmed"), item(8, .door, "Tool Room", "closed"),
                           item(9, .door, "Tool Room", "opened"), item(20, .door, "Side Door", "closed"),
                           item(30, .door, "Side Door", "opened"), item(40, .door, "Side Door", "opened")])
        #expect(rows.map(\.name) == ["Home Alarm", "Tool Room", "Side Door"])
        #expect(more(rows, after: 1) == ["+2 more"])
        // Opened once more: it counts again.
        let opened = groups([newest, item(2, .lock, "Front Door", "jammed"), item(7, .door, "Tool Room", "opened"),
                             item(8, .door, "Tool Room", "closed"), item(9, .door, "Tool Room", "opened")])
        #expect(more(opened, after: 1) == ["+1 more · 1 open"])
    }

    @Test("Whatever number of rows fits, every jammed or opened row is shown or counted")
    func neverHidden() {
        let rows = groups([newest, item(2, .alarm, "Home Alarm", "disarmed"), item(3, .lock, "Front Door", "jammed"),
                           item(4, .lock, "Gate", "jammed"), item(50, .door, "Tool Room", "opened"),
                           item(60, .door, "Side Door", "opened"), item(70, .charge, "Car", "plugged in"),
                           item(80, .lock, "Back Gate", "unlocked"), item(90, .carLock, "Van", "unlocked")])
        for limit in 1...rows.count {
            let shown = rows.prefix(limit), label = more(rows, after: limit).first ?? ""
            for (standing, word) in [(ActivityStanding.jammed, "jammed"), (.open, "open"), (.unlocked, "unlocked")] {
                let hidden = rows.filter { $0.standing == standing }.count - shown.filter { $0.standing == standing }.count
                #expect(label.contains("\(hidden) \(word)") == (hidden > 0), "\(limit) rows: \(label)")
            }
        }
    }

    @Test("An unlocked lock stands above every quiet device, and the count names it")
    func unlocked() {
        let rows = groups([newest, item(2, .alarm, "Home Alarm", "disarmed"), item(3, .lock, "Gate", "locked"),
                           item(50, .door, "Tool Room", "opened"), item(60, .lock, "Front Door", "unlocked"),
                           item(300, .lock, "Shed", "jammed")])
        #expect(rows.map(\.name) == ["Shed", "Tool Room", "Front Door", "Home Alarm", "Gate"])
        #expect(rows.map(\.standing) == [.jammed, .open, .unlocked, .rest, .rest])
        #expect(rows[2].urgent == false)
        #expect(more(rows, after: 1) == ["+4 more · 1 open, 1 unlocked", "+4 more · 1 open"])
        #expect(more(rows, after: 2) == ["+3 more · 1 unlocked"])
        #expect(more(rows, after: 3) == ["+2 more"])
    }

    @Test("The count names an alarm still going off first, and gets shorter from the end")
    func moreInOrder() {
        let rows = groups([newest, item(2, .lock, "Front Door", "unlocked"), item(3, .door, "Side Door", "opened"),
                           item(4, .lock, "Gate", "jammed"), item(5, .alarm, "Home Alarm", "alarm triggered"),
                           item(6, .alarm, "Shed Alarm", "alarm triggered")])
        #expect(more(rows, after: 1) == ["+4 more · 1 going off, 1 jammed, 1 open, 1 unlocked",
                                         "+4 more · 1 going off, 1 jammed, 1 open", "+4 more · 1 going off, 1 jammed",
                                         "+4 more · 1 going off"])
        #expect(more(Array(rows.prefix(2)), after: 1) == ["+1 more · 1 going off"])
    }

    @Test("A door opened once and shut again, with nothing else, still says that it was open")
    func openedAndShutAlone() {
        for kind in [ActivityKind.door, .garage] {
            let rows = groups([item(1, kind, "Side Door", "closed"), item(3, kind, "Side Door", "opened")])
            #expect(rows.map(\.name) == ["Side Door"])
            #expect(rows.map(\.lines) == [["Opened 9:57 AM · shut 9:59 AM"]])
            #expect(rows.map(\.shortest) == ["Shut 9:59 AM"])
            #expect(rows.map(\.standing) == [.rest])
        }
        // Still open, or never seen open: the rail has said it all.
        #expect(groups([item(1, .door, "Side Door", "opened")]).isEmpty)
        #expect(groups([item(1, .door, "Side Door", "closed")]).isEmpty)
    }

    @Test("Yesterday is written out; a device without a verb says it changed")
    func words() {
        let rows = groups([newest, item(11 * 60, .door, "Side Door", "closed"),
                           ActivityItem(at: now.addingTimeInterval(-600), kind: .charge, text: "Car", by: nil)])
        #expect(rows.map(\.lines) == [["Changed 9:50 AM"], ["Shut yesterday 11:00 PM"]])
    }

    /// One point per character: the choice of the line alone.
    @Test("A line that fits is whole; one that needs more than its lines gives way to the last event")
    func eventLine() throws {
        let rows = groups([newest, item(10, .door, "Side Door", "closed"), item(12, .door, "Side Door", "opened"),
                           item(40, .door, "Side Door", "opened"), item(90, .lock, "Front Door", "locked", by: "Night routine")])
        let door = try #require(rows.first), lock = try #require(rows.last)
        let line = { (row: ActivityGroupRow, width: CGFloat) in
            activityEventLine(row, width: width, lines: 2, measure: { CGFloat($0.count) })
        }
        #expect(line(door, 40) == "Opened 2 times · shut 9:50 AM")
        #expect(line(door, 18) == "Opened 2 times · shut 9:50 AM")     // on two lines
        #expect(line(door, 13) == "Shut 9:50 AM")
        #expect(line(lock, 40) == "Locked 8:30 AM · by Night routine")
        #expect(line(lock, 20) == "Locked 8:30 AM")
    }

    @Test("The short notice is only for a home that can't be reached")
    func shortNotice() {
        #expect(activityShortNotice("Can't reach Home Assistant · last checked 8:00 AM") == "Can't reach home")
        #expect(activityShortNotice("Sign in again") == "Sign in again")
    }
}
