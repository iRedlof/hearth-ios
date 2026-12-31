import Foundation
import Testing
@testable import HearthKit

/// Which calendar events Travel days takes for a trip.
@Suite("A trip is an event with a place over two days or more")
struct TravelTripRuleTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()
    private static func at(_ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute, second: second))!
    }
    private static let now = at(2, 10)

    /// An all-day event as iOS gives it: it ends one second before midnight of its last day.
    private static func allDay(_ title: String, _ first: Int, _ last: Int, place: String? = nil, isDeclined: Bool = false,
                               isFree: Bool = false, isCancelled: Bool = false) -> LeaveByEvent {
        LeaveByEvent(title: title, startDate: at(first), endDate: at(last, 23, 59, 59), location: place, isAllDay: true,
                     isDeclined: isDeclined, isFree: isFree, isCancelled: isCancelled)
    }
    private static func trips(_ events: LeaveByEvent...) -> [Trip] { travelTrips(events: events, now: now, calendar: calendar) }

    @Test("A holiday or a birthday is no trip, for one day or for several, without a place", arguments: [
        allDay("Lantern Day", 4, 4), allDay("Robin's birthday", 4, 4), allDay("Harvest Week", 4, 6),
        allDay("Harvest Week", 4, 6, place: ""), allDay("Harvest Week", 4, 6, place: "  \n"),
    ])
    func withoutPlace(event: LeaveByEvent) {
        #expect(Self.trips(event).isEmpty)
    }

    @Test("One day with a place is no trip, whichever way its end is written")
    func oneDay() {
        #expect(Self.trips(Self.allDay("Lantern Day", 4, 4, place: "Town square")).isEmpty)
        // Some calendars end it at midnight of the next day.
        #expect(Self.trips(LeaveByEvent(title: "Lantern Day", startDate: Self.at(4), endDate: Self.at(5), location: "Town square", isAllDay: true)).isEmpty)
    }

    @Test("Two days or more with a place are a trip, announced at 8 PM the evening before")
    func realTrip() {
        let allDay = Self.trips(Self.allDay("Lake weekend", 5, 6, place: "Pine Lake"))
        #expect(allDay == [Trip(title: "Lake weekend", startDate: Self.at(5), notifyAt: Self.at(4, 20))])
        let timed = Self.trips(LeaveByEvent(title: "Workshop", startDate: Self.at(5, 9), endDate: Self.at(6, 17), location: "Harbor Hall"))
        #expect(timed == [Trip(title: "Workshop", startDate: Self.at(5, 9), notifyAt: Self.at(4, 20))])
    }

    @Test("An all-day event has the same number of days with both ends a calendar may write", arguments: [
        (4, 4, 0), (4, 5, 1), (4, 6, 1), (7, 7, 0), (7, 8, 1), (8, 8, 0), (8, 9, 1),
    ])
    func bothEnds(first: Int, last: Int, expected: Int) {
        // March 8 has 23 hours in New York.
        for end in [Self.at(last, 23, 59, 59), Self.at(last + 1)] {
            let event = LeaveByEvent(title: "Lake weekend", startDate: Self.at(first), endDate: end, location: "Pine Lake", isAllDay: true)
            #expect(Self.trips(event).count == expected)
        }
    }

    @Test("A dinner past midnight is no trip, also when another time zone moves it over midnight")
    func pastMidnight() {
        #expect(Self.trips(LeaveByEvent(title: "Late dinner", startDate: Self.at(4, 22), endDate: Self.at(5, 0, 30), location: "Harbor Hall")).isEmpty)
        var furtherEast = Self.calendar
        furtherEast.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let evening = LeaveByEvent(title: "Late dinner", startDate: Self.at(4, 20), endDate: Self.at(4, 23, 30), location: "Harbor Hall")
        #expect(travelTrips(events: [evening], now: Self.now, calendar: furtherEast).isEmpty)
    }

    @Test("The clock change makes one day 23 hours long, and two days stay two days")
    func clockChange() {
        // In New York the clocks go forward on March 8, 2026.
        #expect(Self.trips(Self.allDay("Lantern Day", 8, 8, place: "Town square")).isEmpty)
        #expect(Self.trips(Self.allDay("Lake weekend", 7, 8, place: "Pine Lake")).count == 1)
    }

    @Test("Declined and cancelled events are no trips, all-day or with times", arguments: [
        allDay("Lake weekend", 5, 6, place: "Pine Lake", isDeclined: true),
        allDay("Lake weekend", 5, 6, place: "Pine Lake", isCancelled: true),
        LeaveByEvent(title: "Workshop", startDate: at(5, 9), endDate: at(6, 17), location: "Harbor Hall", isDeclined: true),
        LeaveByEvent(title: "Workshop", startDate: at(5, 9), endDate: at(6, 17), location: "Harbor Hall", isCancelled: true),
    ])
    func notGoing(event: LeaveByEvent) {
        #expect(Self.trips(event).isEmpty)
    }

    @Test("An all-day trip marked free is still a trip, because calendars may set that mark by themselves; a free holiday is none")
    func freeAllDay() {
        #expect(Self.trips(Self.allDay("Lake weekend", 5, 6, place: "Pine Lake", isFree: true)).count == 1)
        #expect(Self.trips(Self.allDay("Lantern Day", 4, 4, isFree: true)).isEmpty)
        #expect(Self.trips(Self.allDay("Lantern Day", 4, 4, place: "Town square", isFree: true)).isEmpty)
    }

    @Test("An event with times that is marked free is no trip")
    func freeTimed() {
        #expect(Self.trips(LeaveByEvent(title: "Workshop", startDate: Self.at(5, 9), endDate: Self.at(6, 17), location: "Harbor Hall", isFree: true)).isEmpty)
    }

    @Test("A holiday beside a real trip: only the trip is announced")
    func onlyTheTrip() {
        let trips = Self.trips(Self.allDay("Lantern Day", 4, 4), Self.allDay("Lake weekend", 5, 6, place: "Pine Lake"))
        #expect(plannedNotifications(leaveBy: [], travel: trips).map(\.title) == ["Trip tomorrow: Lake weekend"])
    }

    @Test("Leave-by keeps its own rule: the new marks change nothing there")
    func leaveByUnchanged() {
        let event = LeaveByEvent(title: "Dentist", startDate: Self.at(4, 15), endDate: Self.at(4, 16), location: "Main Street",
                                 isDeclined: true, isFree: true, isCancelled: true)
        #expect(leaveByChecks(events: [event], minutesBefore: 20, now: Self.now, hasAlarm: true, hasLock: false, hasClimate: false).count == 1)
    }

    @Test("Taking back what starts with travel- leaves every Leave-by reminder, also for an event with the same or a like name")
    func leaveByReminderStays() {
        let trips = Self.trips(Self.allDay("Lake weekend", 5, 6, place: "Pine Lake"))
        let checks = ["Lake weekend", "travel-day"].map { LeaveByCheck(eventTitle: $0, notifyAt: Self.at(4, 9), items: [.lock]) }
        let both = plannedNotifications(leaveBy: checks, travel: trips)
        #expect(both.count == 3)
        #expect(both.filter { !$0.id.hasPrefix("travel-") } == plannedNotifications(leaveBy: checks, travel: []))
    }

    /// The page and the scheduler belong to the app, which this package can't run: their lines are read.
    @Test("Switching Travel days off takes back planned travel reminders at once, and only those")
    func switchedOff() throws {
        let page = try Self.source("Hearth/Settings/TravelDaysPage.swift")
        #expect(page.contains("HouseFeaturesStore.travelEnabled = newValue\n                                HouseScheduler.travelSwitched(on: newValue)\n"))
        let scheduler = try Self.source("Shared/HouseScheduler.swift")
        #expect(scheduler.contains(" else { await HouseNotify.cancelAll(prefix: \"travel-\") } }"))
    }

    @Test("A planning ends with a look at the switch: off by then, its travel reminders go again")
    func switchedOffMeanwhile() throws {
        let scheduler = try Self.source("Shared/HouseScheduler.swift")
        let end = try #require(scheduler.range(of: "HouseNotify.schedule(planned)\n")).upperBound
        #expect(scheduler[end...].prefix(400).contains("\n        if !HouseFeaturesStore.travelEnabled { await HouseNotify.cancelAll(prefix: \"travel-\") }\n    }\n"))
    }

    @Test("Switching Travel days on plans at once, also when iOS had to be asked first")
    func switchedOn() throws {
        let page = try Self.source("Hearth/Settings/TravelDaysPage.swift")
        #expect(page.contains("if granted {\n                                        HouseScheduler.travelSwitched(on: true)\n"))
        #expect(page.contains("notificationStatus = granted ? .authorized : .denied\n                                    if granted { HouseScheduler.travelSwitched(on: true) }"))
        #expect(try Self.source("Shared/HouseScheduler.swift").contains("work.run { if on { await performRefresh(now: Date()) } else "))
    }

    @Test("As long as no step runs into the limit, off and on again ends planned, and on and off again ends empty")
    @MainActor func offThenOn() async {
        // Only the order counts, never the time. The first step ends when this test releases it, once ten steps of another queue have
        // run: a second step that didn't wait would have run by then too. The limit is far beyond any hold-up of a full run.
        for planned in [true, false] {
            let list = PlannedList(), order = InOrder(limit: .seconds(3600)), other = InOrder()
            let (held, release) = AsyncStream.makeStream(of: Void.self)
            let first = order.run {
                for await _ in held {}
                await list.change(to: !planned)
            }
            let second = order.run { await list.change(to: planned) }
            for _ in 1...10 { await other.run {}.value }
            release.finish()
            await first.value
            await second.value
            #expect(await list.changes == [!planned, planned])
        }
    }

    @Test("A step that doesn't end holds the next one up only for the limit")
    @MainActor func stuckStep() async throws {
        // Never by the time it took: in a full run every test waits its turn. The first step ends only when it is released, by this
        // test at its end, or by the watchdog where nothing else goes on. The watchdog's minute is the one clock left: a run that
        // stands still for longer could turn this red without a fault.
        let order = InOrder(limit: .milliseconds(50)), watchdog = Watchdog()
        let (stuck, release) = AsyncStream.makeStream(of: Void.self)
        order.run { for await _ in stuck {} }
        let watch = Task {
            guard (try? await Task.sleep(for: .seconds(60))) != nil else { return }
            await watchdog.note()
            release.finish()
        }
        await order.run {}.value
        #expect(await watchdog.hadToRelease == false, "the next step ran only after the stuck one")
        watch.cancel()
        release.finish()
        // That the app's own timer sleeps for what it is given, only the text can say without a clock.
        #expect(try Self.source("HearthKit/Sources/HearthKit/InOrder.swift").contains("= { try? await Task.sleep(for: $0) }"))
    }

    @Test("Behind a step that doesn't end, the others still run one after the other")
    @MainActor func threeSteps() async {
        // No clock: this test ends the limits itself. The third step's limit may begin only once the second step has begun.
        let limits = Limits(), steps = Steps(), other = InOrder()
        let order = InOrder(limit: .seconds(7), sleep: { await limits.wait($0) })
        let (stuck, releaseFirst) = AsyncStream.makeStream(of: Void.self)
        let (held, releaseSecond) = AsyncStream.makeStream(of: Void.self)
        order.run { for await _ in stuck {} }
        order.run {
            await steps.note("second begins")
            for await _ in held {}
            await steps.note("second ends")
        }
        let third = order.run { await steps.note("third") }
        // Turns of another queue, not time: at most a thousand until a limit has begun, then ten in which a second one would.
        for _ in 1...1000 where limits.asked.isEmpty { await other.run {}.value }
        for _ in 1...10 { await other.run {}.value }
        #expect(limits.asked == [.seconds(7)], "one limit at a time, and the one that was given")
        limits.runOut()
        for _ in 1...1000 {
            guard await steps.list.isEmpty else { break }
            await other.run {}.value
        }
        for _ in 1...10 { await other.run {}.value }
        #expect(await steps.list == ["second begins"], "the first step is still stuck, and the third waits for the second")
        releaseSecond.finish()
        releaseFirst.finish()
        await third.value
        #expect(await steps.list == ["second begins", "second ends", "third"])
    }

    /// Limits that end when the test says so.
    @MainActor private final class Limits {
        private(set) var asked: [Duration] = []
        private var running: [AsyncStream<Void>.Continuation] = []
        func wait(_ limit: Duration) async {
            let (over, end) = AsyncStream.makeStream(of: Void.self)
            asked.append(limit)
            running.append(end)
            for await _ in over {}
        }
        func runOut() {
            running.forEach { $0.finish() }
            running = []
        }
    }

    private actor Steps {
        private(set) var list: [String] = []
        func note(_ step: String) { list.append(step) }
    }

    private actor Watchdog {
        private(set) var hadToRelease = false
        func note() { hadToRelease = true }
    }

    private actor PlannedList {
        private(set) var changes: [Bool] = []
        func change(to planned: Bool) { changes.append(planned) }
    }

    @Test("Every planning and every removal waits for the one before it")
    func planningUnderWay() throws {
        let scheduler = try Self.source("Shared/HouseScheduler.swift")
        #expect(scheduler.contains("func refreshScheduleIfNeeded() {\n        work.run { await performRefresh(now: Date()) }\n"))
        #expect(scheduler.contains("func travelSwitched(on: Bool) {\n        work.run {"))
        #expect(!scheduler.contains("Task {"))
    }

    @Test("The page says the rule in the words that stand beside it")
    func pageSaysTheRule() throws {
        #expect(try Self.source("Hearth/Settings/TravelDaysPage.swift").contains("HearthFootnote(travelTripDefinition, icon: \"calendar\")"))
    }

    @Test("The calendar's marks reach the rule")
    func marksAreRead() throws {
        let access = try Self.source("Shared/CalendarAccess.swift")
        #expect(access.contains("isDeclined: ekEvent.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false"))
        #expect(access.contains("isFree: ekEvent.availability == .free"))
        #expect(access.contains("isCancelled: ekEvent.status == .canceled"))
    }

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
