import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// "Couldn't confirm the alarm is disarmed" gets to iOS late, once the Disarm has ended (QA-443). The order decides here, never a
/// time: iOS holds each step until the test lets it go.
@Suite("A warning that comes late says nothing false, and none that is still wanted is lost (QA-443)")
struct LateWarningTests {
    private static let panel = "alarm_control_panel.home", t = Date(timeIntervalSince1970: 1_800_000_000)
    private static let asked = "Couldn't confirm the alarm is disarmed", failed = "The alarm is still armed", door = "Goodnight didn't finish"

    /// Where iOS holds the warning: before Hearth hands it over (as when that starts late), or while iOS takes it.
    enum Held: String, CaseIterable { case before, taking }
    /// What puts the warning up.
    enum Step: String, CaseIterable { case began, follows, followsAlone, waits }

    /// iOS and its notices with one identifier. One for later leaves a shown one alone, and one due at once leaves one still to come
    /// waiting (QA-478).
    private final class Ios: @unchecked Sendable {
        private let lock = NSLock()
        private var (coming, showing): (String?, String?) = (nil, nil)
        private var (_alerts, _handed, arrived, freeFrom) = ([String](), 0, 0, 1)
        private var _denied = false
        /// Notifications aren't allowed.
        var denied: Bool { get { lock.withLock { _denied } } set { lock.withLock { _denied = newValue } } }
        private var _onCancel: (@Sendable () -> Void)?
        let at: Held?
        /// Seconds Hearth has been paused, as the phone's clock says.
        private var _paused: TimeInterval = 0
        var paused: TimeInterval { get { lock.withLock { _paused } } set { lock.withLock { _paused = newValue } } }

        init(holds at: Held? = nil) { self.at = at; freeFrom = at == nil ? 1 : .max }
        var pending: String? { lock.withLock { coming } }
        var shown: String? { lock.withLock { showing } }
        var alerts: [String] { lock.withLock { _alerts } }
        /// Warnings for later that got to iOS.
        var handed: Int { lock.withLock { _handed } }
        var isHolding: Bool { held > 0 }
        /// How many it has held, let go or not.
        var held: Int { lock.withLock { arrived } }
        /// `number`: only that one and those that came after it.
        func letsGo(from number: Int = 1) { lock.withLock { freeFrom = number } }
        /// Right before it takes one back.
        func onCancel(_ body: @escaping @Sendable () -> Void) { lock.withLock { _onCancel = body } }
        /// The one still to come has its time.
        func comesDue() { lock.withLock { if let coming { showing = coming; _alerts.append(coming) }; coming = nil } }
        func takes(_ words: String) { lock.withLock { coming = words } }

        private func passes(_ here: Held) async {
            guard here == at else { return }
            let number = lock.withLock { arrived += 1; return arrived }
            for _ in 0..<12_000 where lock.withLock({ number < freeFrom }) { try? await Task.sleep(for: .milliseconds(5)) }
        }
        private func show(_ words: String, _ after: TimeInterval?) {
            lock.withLock {
                if after == nil { showing = words; _alerts.append(words) } else { (coming, showing) = (words, nil) }
            }
        }
        var alert: GoodnightAlert {
            var alert = GoodnightAlert(
                show: { self.show($0.title, $1) },
                remove: { self.lock.withLock { (self.coming, self.showing) = (nil, nil) } },
                later: .init(denied: { await self.passes(.before); return self.denied },
                             clearShown: { self.lock.withLock { self.showing = nil } },
                             cancel: {
                                 self.lock.withLock { self._onCancel }?()
                                 self.lock.withLock { self.coming = nil }
                             },
                             add: { notice, _ in
                                 self.lock.withLock { self._handed += 1 }
                                 await self.passes(.taking)
                                 self.takes(notice.title)
                             }))
            alert.scheduleLimit = .seconds(600)
            alert.wall = { Self.start.addingTimeInterval(self.paused) }
            return alert
        }
        private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private final class Folder: Sendable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("late-" + UUID().uuidString)
        deinit { try? FileManager.default.removeItem(at: url) }
    }
    private static func until(_ isSo: @Sendable () -> Bool) async {      // never for ever
        for _ in 0..<4_000 where !isSo() { try? await Task.sleep(for: .milliseconds(5)) }
    }
    private static let arm = HearthArm(id: "a", entityID: panel, target: "armed_night", sentAt: t)

    /// Goodnight ended 12 s ago, and nobody saw that a door wasn't locked.
    private static func untold(_ runs: GoodnightRunStore) throws {
        let id = try #require(try runs.begin(now: t)).id
        let left = GoodnightNotice(title: GoodnightNotice.didntFinish, body: "Door wasn't locked.")
        _ = try runs.end(id, check: nil, untold: "Door wasn't locked.", left: left, confirmed: true, now: t)
    }
    /// The warning after Hearth's own Arm, on its way to iOS and held there. Goodnight's notice has the door's words to give back.
    private static func onItsWay(_ ios: Ios, _ runs: GoodnightRunStore) async throws -> Task<Void, Never> {
        try untold(runs)
        let recorded = ios.alert.disarmFollows(arm, home: "home", store: runs, now: t.addingTimeInterval(12))
        #expect(recorded.tells)
        let task = Task { await recorded.show() }
        await until { ios.isHolding }
        #expect(ios.isHolding && ios.pending == nil)
        ios.alert.disarmSent(before: "armed_night", store: runs, now: t.addingTimeInterval(13))
        return task
    }

    /// The Disarm worked and ended first: the door is told once, and no warning is left or comes later.
    @Test(arguments: Held.allCases) func afterADisarmThatWorkedItNeverComes(held: Held) async throws {
        let ios = Ios(holds: held), folder = Folder(), runs = GoodnightRunStore(directory: folder.url)
        defer { ios.letsGo() }
        let task = try await Self.onItsWay(ios, runs)
        await ios.alert.disarmEnded(.off(Self.t.addingTimeInterval(14)), after: nil, store: runs, now: Self.t.addingTimeInterval(14))
        #expect(ios.alerts == [Self.door] && ios.shown == Self.door)
        ios.letsGo()
        await task.value
        #expect(ios.handed == (held == .before ? 0 : 1), "one that starts late isn't handed over at all")
        #expect(ios.pending == nil, "it never comes")
        #expect(ios.alerts == [Self.door] && ios.shown == Self.door, "told once, and it stays: \(ios.alerts)")
    }

    /// The same for each step that puts it up, with nothing else to tell.
    @Test(arguments: Step.allCases, Held.allCases) func everyStepAsks(step: Step, held: Held) async throws {
        let ios = Ios(holds: held), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), alert = ios.alert, t = Self.t
        defer { ios.letsGo() }
        let show: @Sendable () async -> Void
        switch step {
        case .began:
            let id = try #require(try runs.begin(now: t)).id
            _ = try runs.end(id, check: GoodnightArmCheck(GoodnightArm(entityID: Self.panel, target: "armed_night", sentAt: t), home: "home", untold: nil, now: t),
                             confirmed: false, now: t)
            show = alert.disarmBegan(store: runs, now: t.addingTimeInterval(12)).show
        case .follows: show = alert.disarmFollows(Self.arm, home: "home", store: runs, now: t.addingTimeInterval(12)).show
        case .followsAlone:
            _ = try #require(alert.recordDisarm(Self.panel, home: "home", store: runs, now: t.addingTimeInterval(12)))
            show = alert.disarmFollows(Self.arm, home: "home", alone: true, store: runs, now: t.addingTimeInterval(12)).show
        case .waits:
            _ = try #require(alert.recordDisarm(Self.panel, home: "home", store: runs, now: t.addingTimeInterval(12)))
            show = { await alert.disarmWaits(nil, store: runs, now: t.addingTimeInterval(12)) }
        }
        let task = Task { await show() }
        await Self.until { ios.isHolding }
        #expect(ios.isHolding)
        await alert.disarmEnded(.off(t.addingTimeInterval(14)), after: nil, store: runs, now: t.addingTimeInterval(14))
        ios.letsGo()
        await task.value
        #expect(ios.handed == (held == .before ? 0 : 1))
        #expect(ios.pending == nil && ios.shown == nil && ios.alerts.isEmpty)
    }

    /// Nothing confirmed the Disarm: the warning still comes, however late iOS is. One that failed is told, and that stays.
    @Test(arguments: Held.allCases, [false, true]) func oneStillWantedComes(held: Held, fails: Bool) async throws {
        let ios = Ios(holds: held), folder = Folder(), runs = GoodnightRunStore(directory: folder.url)
        defer { ios.letsGo() }
        let task = try await Self.onItsWay(ios, runs), now = Self.t.addingTimeInterval(14)
        let end = fails ? GoodnightDisarm.on("armed_night", before: "armed_night", at: now) : nil
        #expect(await ios.alert.disarmEnded(end, after: nil, store: runs, now: now) == .told)
        ios.letsGo()
        await task.value
        if fails { #expect(ios.shown == Self.failed && ios.pending == nil) } else {
            #expect(ios.pending == Self.asked && ios.alerts.isEmpty)
            ios.comesDue()
            #expect(ios.alerts == [Self.asked])
        }
    }

    /// Disarm proven, armed again, and the next Disarm gets no answer or fails, all before iOS has the first one's warning: what the
    /// next one has to say comes, whatever happens to the first one's.
    @Test(arguments: Held.allCases, [false, true]) func aNewerDisarmsWarningComes(held: Held, fails: Bool) async throws {
        let ios = Ios(holds: held), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), t = Self.t
        defer { ios.letsGo() }
        let first = try await Self.onItsWay(ios, runs), alert = ios.alert
        await alert.disarmEnded(.off(t.addingTimeInterval(14)), after: nil, store: runs, now: t.addingTimeInterval(14))
        let again = HearthArm(id: "b", entityID: Self.panel, target: "armed_night", sentAt: t.addingTimeInterval(20)), now = t.addingTimeInterval(32)
        let recorded = alert.disarmFollows(again, home: "home", store: runs, now: now)
        #expect(recorded.tells)
        let next = Task { await recorded.show() }
        await Self.until { ios.held == 2 }
        #expect(ios.held == 2)
        alert.disarmSent(before: "armed_night", store: runs, now: now)
        #expect(await alert.disarmEnded(fails ? .on("armed_night", before: "armed_night", at: now) : nil, after: nil, store: runs, now: now) == .told)
        ios.letsGo(from: 2)
        await next.value
        ios.letsGo()        // the old one comes last, over the newer one's
        await first.value
        if fails { #expect(ios.shown == Self.failed && ios.pending == nil) } else { #expect(ios.pending == Self.asked) }
        #expect(!ios.alerts.contains(Self.asked), "not before its time")
    }

    /// A newer Disarm at the very moment the old warning is taken back: it can put up its own only after that, so its own stays.
    @Test func theOneTakenBackIsNeverANewerDisarms() async throws {
        final class Newer: @unchecked Sendable {
            private let lock = NSLock()
            private var stored = false
            var isUp: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
        }
        let ios = Ios(holds: .taking), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), newer = Newer(), t = Self.t
        defer { ios.letsGo() }
        let task = try await Self.onItsWay(ios, runs)
        await ios.alert.disarmEnded(.off(t.addingTimeInterval(14)), after: nil, store: runs, now: t.addingTimeInterval(14))
        ios.onCancel {
            DispatchQueue.global().async {
                _ = try? runs.disarmAlone(Self.panel, home: "home", now: t.addingTimeInterval(40))     // on record first, then to iOS
                ios.takes(Self.asked)
                newer.isUp = true
            }
            for _ in 0..<200 where !newer.isUp { usleep(5_000) }
            #expect(!newer.isUp, "the record is still locked")
        }
        ios.letsGo()
        await task.value
        await Self.until { newer.isUp }
        #expect(newer.isUp && ios.pending == Self.asked, "the newer Disarm's warning stays")
        #expect(try runs.check() != nil)
    }

    /// The same as the failure is told: the warning is taken back under the record's lock, so a newer Disarm's comes after that (QA-478).
    @Test func theOneTakenBackAfterAFailureIsNeverANewerDisarms() async throws {
        final class Newer: @unchecked Sendable {
            private let lock = NSLock()
            private var (stored, asked) = (false, 0)
            var isUp: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
            /// 1 for the first who asks.
            var turn: Int { lock.withLock { asked += 1; return asked } }
            var turns: Int { lock.withLock { asked } }
        }
        let ios = Ios(), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), newer = Newer(), t = Self.t, alert = ios.alert
        let check = try #require(alert.recordDisarm(Self.panel, home: "home", store: runs, now: t))
        await alert.schedule(check, runs, now: t)
        alert.disarmSent(before: "armed_night", store: runs, now: t.addingTimeInterval(1))
        #expect(ios.pending == Self.asked)
        ios.onCancel {
            guard newer.turn == 1 else { return }
            DispatchQueue.global().async {
                _ = try? runs.disarmAlone(Self.panel, home: "home", now: t.addingTimeInterval(40))     // on record first, then to iOS
                ios.takes(Self.asked)
                newer.isUp = true
            }
            for _ in 0..<200 where !newer.isUp { usleep(5_000) }
            #expect(!newer.isUp, "the record is still locked")
        }
        let now = t.addingTimeInterval(20)
        #expect(await alert.disarmEnded(.on("armed_night", before: "armed_night", at: now), after: nil, store: runs, now: now) == .told)
        #expect(newer.turns == 1, "the older one's warning was taken back, once")
        await Self.until { newer.isUp }
        // The newer one may be on record before the failure asks again: it then takes the shown failure away, as its own Disarm is going.
        #expect(ios.alerts == [Self.failed] && ios.pending == Self.asked, "the newer Disarm's warning stays")
    }

    /// iOS paused Hearth until after the warning's time: it is showing by then, so it goes all the same, and what nobody was told stays.
    @Test(arguments: [false, true]) func oneThatShowedDuringAPauseGoes(door: Bool) async throws {
        let ios = Ios(holds: .taking), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), t = Self.t
        defer { ios.letsGo() }
        let task: Task<Void, Never>
        if door { task = try await Self.onItsWay(ios, runs) } else {
            let recorded = ios.alert.disarmFollows(Self.arm, home: "home", store: runs, now: t.addingTimeInterval(12))
            task = Task { await recorded.show() }
            await Self.until { ios.isHolding }
        }
        await ios.alert.disarmEnded(.off(t.addingTimeInterval(14)), after: nil, store: runs, now: t.addingTimeInterval(14))
        ios.takes(Self.asked)      // iOS has it, and only its answer finds Hearth paused
        ios.comesDue()
        #expect(ios.shown == Self.asked)
        ios.paused = 300
        ios.letsGo()
        await task.value
        #expect(ios.shown == (door ? Self.door : nil) && ios.pending == nil, "\(ios.alerts)")
    }

    /// The record can't be read, its lock can't be opened or its file is damaged or gone: nobody knows, so the warning comes, and
    /// nothing that is showing goes.
    @Test(arguments: Held.allCases, ["lock", "damaged", "gone"]) func inDoubtItStays(held: Held, record: String) async throws {
        let ios = Ios(holds: held), folder = Folder(), runs = GoodnightRunStore(directory: folder.url)
        defer { ios.letsGo() }
        let task = try await Self.onItsWay(ios, runs), files = FileManager.default
        await ios.alert.show(GoodnightNotice(title: Self.failed, body: "Check the alarm."), nil)
        let lock = folder.url.appendingPathComponent("goodnight-run.lock"), file = folder.url.appendingPathComponent("goodnight-run.json")
        switch record {
        case "lock":
            try files.removeItem(at: lock)
            try files.createDirectory(at: lock, withIntermediateDirectories: false)
        case "damaged": try Data("{".utf8).write(to: file)
        default: try files.removeItem(at: file)
        }
        #expect(throws: (any Error).self) { try runs.whileUp(now: Self.t) { _ in } }
        ios.letsGo()
        await task.value
        #expect(ios.pending == Self.asked && ios.shown == Self.failed)
    }

    /// Notifications aren't allowed: the warning isn't handed over. While the record waits for it, an older one goes too, so that it
    /// doesn't come once they are allowed again. A newer notice stays, and so does everything if the record can't be read.
    enum Record: String, CaseIterable { case waits, changed, unreadable }
    @Test(arguments: Record.allCases) func notAllowedItIsntHandedOver(record: Record) async throws {
        let ios = Ios(holds: .before), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), now = Self.t.addingTimeInterval(14)
        defer { ios.letsGo() }
        ios.denied = true
        let task = try await Self.onItsWay(ios, runs)
        switch record {
        case .waits: break
        case .changed: #expect(await ios.alert.disarmEnded(.on("armed_night", before: "armed_night", at: now), after: nil, store: runs, now: now) == .told)
        case .unreadable: try FileManager.default.removeItem(at: folder.url.appendingPathComponent("goodnight-run.json"))
        }
        await ios.alert.show(GoodnightNotice(title: "Showing", body: ""), nil)
        ios.takes("To come")
        ios.letsGo()
        await task.value
        #expect(ios.handed == 0)
        #expect(ios.pending == (record == .waits ? nil : "To come") && ios.shown == (record == .waits ? nil : "Showing"))
    }

    /// A Goodnight began meanwhile. Its own notice is up under its id, so a warning with that id that starts late isn't handed over,
    /// and one iOS takes late is replaced by the run's. A warning of the Disarm's own is on another record, and comes.
    @Test(arguments: Held.allCases) func aGoodnightThatBeganKeepsItsNotice(held: Held) async throws {
        let ios = Ios(holds: held), own = Ios(holds: held), folder = Folder(), t = Self.t
        let runs = GoodnightRunStore(directory: folder.url), ownRuns = GoodnightRunStore(directory: folder.url.appendingPathComponent("Disarm"))
        defer { ios.letsGo(); own.letsGo() }
        let task = try await Self.onItsWay(ios, runs), now = t.addingTimeInterval(20)
        let check = try #require(own.alert.recordDisarm(Self.panel, home: "home", store: ownRuns, now: t.addingTimeInterval(12)))
        let ownTask = Task { await own.alert.schedule(check, ownRuns, now: t.addingTimeInterval(12)) }
        await Self.until { own.isHolding }
        let id = try #require(try runs.begin(now: now)).id
        #expect(try runs.shows(id, open: ["Door"], dueAt: now.addingTimeInterval(200), now: now))
        await ios.alert.show(try #require(GoodnightNotice.pending(["Door"])), 200)
        ios.letsGo(); own.letsGo()
        await task.value
        await ownTask.value
        #expect(ios.handed == (held == .before ? 0 : 1))
        #expect(ios.pending == GoodnightNotice.pending(["Door"])?.title && ios.alerts.isEmpty)
        #expect(own.pending == Self.asked)
    }

    /// With a notice of its own the Disarm leaves the door's alone, for as long as that is news. Without one it borrows Goodnight's.
    @Test(arguments: [(12.0, true, false), (12, false, true), (700, true, true)]) func theDoorsNoticeIsLeftAlone(after: TimeInterval, hasOwn: Bool, borrows: Bool) throws {
        let folder = Folder(), runs = GoodnightRunStore(directory: folder.url), now = Self.t.addingTimeInterval(after)
        try Self.untold(runs)
        let check = try runs.disarmFollows(Self.arm, home: "home", hasOwn: hasOwn, now: now)
        #expect((check != nil) == borrows)
        #expect(try (runs.check() != nil) == borrows)
    }
}
