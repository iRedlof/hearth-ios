import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// "The alarm is still armed" is showing, and iOS is only now done with the Disarm's first notice: the one showing stays, with no
/// new delay (QA-421).
@Suite("A notice that is showing never leaves before the next one is there (QA-421)")
struct NoticeStaysTests {
    typealias House = GoodnightHouse
    private static let failed = "The alarm is still armed", asked = "Couldn't confirm the alarm is disarmed"

    /// How iOS is slow with the first notice: it has it at once and only its answer is late, or it takes it late, over the newer one.
    enum Slow: String, CaseIterable { case answersLate, takesLate }

    /// Whose notice tells the Disarm: its own, or Goodnight's, after an Arm of Hearth's own or with Goodnight's check waiting already.
    enum Told: String, CaseIterable { case byItsOwn, afterAnArm, byAWaitingCheck }

    /// iOS and its notices with one identifier. One due at once takes the place of the one showing and leaves one still to come waiting: Apple
    /// says that goes too, but a real one (Simulator, 12-25) kept it (QA-478).
    private final class Ios: @unchecked Sendable {
        private let lock = NSLock()
        private var (coming, showing): (String?, String?) = (nil, nil)
        private var (_handed, _done, _gaps, _cancels, _shown) = (0, 0, 0, 0, [String]())
        private var (holds, refusesFrom) = (false, Int.max)
        private let slow: Slow?
        /// As long as iOS is there, the records are.
        var folder: Folder?

        init(slow: Slow? = nil, showing: String? = nil) { self.slow = slow; self.showing = showing; holds = slow != nil }

        /// Still to come.
        var pending: String? { lock.withLock { coming } }
        var shown: String? { lock.withLock { showing } }
        /// Every one it showed, each of them an alert.
        var alerts: [String] { lock.withLock { _shown } }
        /// Handed to it, and answered by it.
        var handed: Int { lock.withLock { _handed } }
        var done: Int { lock.withLock { _done } }
        /// How often one that was showing was taken away.
        var gaps: Int { lock.withLock { _gaps } }
        func answers() { lock.withLock { holds = false } }
        /// Once one is showing, before Hearth hears of it.
        private var _onShown: (@Sendable () async -> Void)?
        func onShown(_ body: @escaping @Sendable () async -> Void) { lock.withLock { _onShown = body } }
        /// It refuses each one from the `number`th on.
        func refuses(from number: Int) { lock.withLock { refusesFrom = number } }

        func removeShown() { lock.withLock { if showing != nil { _gaps += 1 }; showing = nil } }
        func cancel() { lock.withLock { coming = nil; _cancels += 1 } }
        /// How often Hearth took back one still to come.
        var cancels: Int { lock.withLock { _cancels } }
        /// The one still to come has its time.
        func comesDue() { lock.withLock { if let coming { showing = coming; _shown.append(coming) }; coming = nil } }
        /// false: it refused.
        @discardableResult func add(_ words: String, _ after: TimeInterval?) async -> Bool {
            let number = lock.withLock { _handed += 1; return _handed }
            if number == 1, slow == .takesLate { await held() }
            lock.withLock {
                guard number < refusesFrom else { return }
                if after == nil { showing = words; _shown.append(words) } else { coming = words }
            }
            if number == 1, slow == .answersLate { await held() }
            if after == nil, let shows = lock.withLock({ _onShown }) { await shows() }
            return lock.withLock { _done += 1; return number < refusesFrom }
        }
        private func held() async { for _ in 0..<12_000 where lock.withLock({ holds }) { try? await Task.sleep(for: .milliseconds(5)) } }

        /// As the app hands them over (`HouseNotify.replace`).
        var alert: GoodnightAlert {
            var alert = GoodnightAlert(show: { notice, after in
                _ = await NoticeHandover.replace(after: after, denied: { false }, limit: .seconds(600), removeShown: { self.removeShown() },
                                                 cancel: { self.cancel() }) { await self.add(notice.title, after) }
            }, remove: { self.cancel(); self.removeShown() },
                                       later: .init(denied: { false }, clearShown: { self.removeShown() }, cancel: { self.cancel() }, add: { await self.add($0.title, $1) },
                                                    now: { await self.add($0.title, nil) }))
            alert.scheduleLimit = .seconds(600)
            return alert
        }
        /// The garages' notice, handed over the same way.
        var garages: GoodnightGarageAlert {
            var alert = GoodnightGarageAlert(show: { notice, after in
                _ = await NoticeHandover.replace(after: after, denied: { false }, limit: .seconds(600), removeShown: { self.removeShown() },
                                                 cancel: { self.cancel() }) { await self.add(notice.title, after) }
            }, remove: { self.cancel(); self.removeShown() },
                                             later: .init(denied: { false }, clearShown: { self.removeShown() }, cancel: { self.cancel() },
                                                          add: { await self.add($0.title, $1) }, now: { await self.add($0.title, nil) }))
            alert.limit = .seconds(600)
            return alert
        }
    }

    /// Never for ever.
    private static func until(_ isSo: @Sendable () -> Bool) async {
        for _ in 0..<4_000 where !isSo() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private struct Ended {
        let house: House
        /// Has the notice that tells the Disarm.
        let ios: Ios
        /// A Disarm from the card.
        let card: @Sendable () -> CardDisarm
    }
    private final class Folder: Sendable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("stays-" + UUID().uuidString)
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    /// The card's Disarm, 8 s from the tap to its end, and with `slow` iOS is still busy with its first notice then.
    private static func disarmed(_ slow: Slow?, _ told: Told, works: Bool) async throws -> Ended {
        let house = House([(id: House.panel, state: "armed_night", more: #","supported_features":7"#)]), folder = Folder()
        let store = HaStateStore(directory: folder.url, initialConfig: house.haConfig(garage: nil, lock: ""), initialScope: "scope")
        let runs = GoodnightRunStore(directory: folder.url), ownRuns = GoodnightRunStore(directory: folder.url.appendingPathComponent("Disarm"))
        let (own, goodnights) = (Ios(slow: told == .byItsOwn ? slow : nil), Ios(slow: told == .byItsOwn ? nil : slow))
        let telling = told == .byItsOwn ? own : goodnights
        telling.folder = folder
        switch told {
        case .byItsOwn: break
        case .afterAnArm:
            #expect(try store.claimHearthArm("a", entityID: House.panel, target: "armed_night", since: House.tap, now: House.tap))
            try store.endHearthArm("a", .unknown)
        case .byAWaitingCheck:
            let id = try #require(try runs.begin(now: House.tap)).id
            let arm = GoodnightArm(entityID: House.panel, target: "armed_night", sentAt: House.tap)
            _ = try runs.end(id, check: GoodnightArmCheck(arm, home: "home", untold: nil, now: House.tap), confirmed: false, now: House.tap)
        }
        let make: @Sendable () -> CardDisarm = {
            CardDisarm(store: store, alert: goodnights.alert, runs: runs, home: "home",
                       alone: .init(entityID: House.panel, alert: own.alert, runs: ownRuns), now: { house.clock().now })
        }
        let card = make()
        if slow != nil { card.alertsHave = .milliseconds(20) } else { card.alertsHave = .seconds(600) }
        card.began()
        #expect(try await (card.lateArm(House.panel) != nil) == (told == .afterAnArm))
        await until { telling.handed == 1 }
        card.saw(house.alarmReading)
        house.pass(8)
        card.sent()
        if works { house.set(House.panel, "disarmed") }
        card.saw(house.alarmReading)
        await card.ended(confirmed: works)
        if slow != nil { #expect(telling.done == (works ? 0 : 1), "iOS isn't done with the first one yet") }
        #expect(telling.shown == (works ? nil : failed) && telling.pending == nil)
        return Ended(house: house, ios: telling, card: make)
    }

    @Test(arguments: Slow.allCases, Told.allCases) func aFailureThatIsShowingStays(slow: Slow, told: Told) async throws {
        let ended = try await Self.disarmed(slow, told, works: false), ios = ended.ios
        ios.answers()
        await Self.until { ios.done == 3 }      // the first one, the failure, and the first one put right
        #expect(ios.gaps == 0, "it never left")
        #expect(ios.shown == Self.failed && ios.pending == nil, "and has no new delay: \(ios.pending ?? "-")")
    }

    @Test(arguments: Slow.allCases, Told.allCases) func refusedTheNextTimeItStays(slow: Slow, told: Told) async throws {
        let ended = try await Self.disarmed(slow, told, works: false), ios = ended.ios
        ios.refuses(from: 3)
        ios.answers()
        await Self.until { ios.done == 3 }
        #expect(ios.gaps == 0 && ios.shown == Self.failed)
        #expect(ios.alerts == [Self.failed])
    }

    /// An iOS that isn't slow is handed two, and alerts once.
    @Test(arguments: Told.allCases) func usuallyItIsToldOnce(told: Told) async throws {
        let ended = try await Self.disarmed(nil, told, works: false)
        #expect(ended.ios.alerts == [Self.failed] && ended.ios.handed == 2)
    }

    /// The next Disarm has a notice of its own to wait for: that the one before was told makes it due no sooner.
    @Test(arguments: Told.allCases) func theNextDisarmsNoticeIsStillForLater(told: Told) async throws {
        let ended = try await Self.disarmed(nil, told, works: false), ios = ended.ios
        ended.house.pass(5)
        let card = ended.card()
        card.began()
        _ = try await card.lateArm(House.panel)
        await Self.until { ios.pending != nil }
        #expect(ios.pending == Self.asked && ios.alerts == [Self.failed])
    }

    /// One that worked still takes them all away, however late the first one came.
    @Test(arguments: Slow.allCases, Told.allCases) func aDisarmThatWorkedLeavesNone(slow: Slow, told: Told) async throws {
        let ended = try await Self.disarmed(slow, told, works: true), ios = ended.ios
        ios.answers()
        await Self.until { ios.done == 1 && ios.pending == nil }
        #expect(ios.shown == nil && ios.pending == nil && ios.alerts.isEmpty)
    }

    /// Nothing said how the Disarm ended, its notice showed at its time, and a reading counted it as shown. iOS answers for it only
    /// now: it isn't told again.
    @Test func oneThatShowedAtItsTimeIsntToldAgain() async throws {
        let ios = Ios(slow: .answersLate), folder = Folder()
        ios.folder = folder
        let runs = GoodnightRunStore(directory: folder.url), alert = ios.alert
        let check = try #require(alert.recordDisarm(House.panel, home: "home", store: runs, now: House.tap))
        let first = Task { await alert.schedule(check, runs, now: House.tap) }
        await Self.until { ios.pending != nil }
        #expect(ios.pending == Self.asked && ios.alerts.isEmpty)
        alert.disarmSent(before: "armed_night", store: runs, now: House.tap.addingTimeInterval(1))
        #expect(await alert.disarmEnded(nil, after: nil, store: runs, now: House.tap.addingTimeInterval(90)) == .told)
        ios.comesDue()
        await alert.settle(by: nil, home: "home", store: runs, now: House.tap.addingTimeInterval(130))
        let counted = try #require(try runs.check())
        #expect(counted.shown && counted.disarm?.isGoing == true)
        ios.answers()
        await first.value
        #expect(ios.alerts == [Self.asked] && ios.handed == 1, "\(ios.alerts)")
        #expect(ios.shown == Self.asked && ios.gaps == 0)
    }

    /// iOS may end Hearth at any moment: while it asks and right before iOS gets the new one, the old one is still showing.
    @Test func endedInBetweenOneIsStillThere() async {
        let ios = Ios(showing: "old"), during = Ios(showing: nil)
        let handed = await NoticeHandover.replace(after: nil, denied: { await during.add(ios.shown ?? "none", nil); return false }, limit: .seconds(600),
                                                  removeShown: { ios.removeShown() }, cancel: { ios.cancel() }) {
            await during.add(ios.shown ?? "none", nil)
            await ios.add("new", nil)
        }
        #expect(handed && during.alerts == ["old", "old"], "\(during.alerts)")
        #expect(ios.shown == "new" && ios.alerts == ["new"], "and it is told once")
    }

    /// As before: one for later takes the old one away first, and with notifications not allowed the old one goes too.
    @Test(arguments: [false, true]) func oneForLaterAndOneNotAllowedStillTakeTheOldOneAway(denied: Bool) async {
        let ios = Ios(showing: "old")
        let handed = await NoticeHandover.replace(after: denied ? nil : 120, denied: { denied }, limit: .seconds(600), removeShown: { ios.removeShown() },
                                                  cancel: { ios.cancel() }) { await ios.add("new", 120) }
        #expect(handed != denied && ios.shown == nil && ios.pending == (denied ? nil : "new"))
    }

    // MARK: - The one still to come goes once the last word is showing (QA-478)

    /// The failure is the last word: "Couldn't confirm" never comes two minutes later in its place.
    @Test(arguments: Told.allCases) func theBackupNeverFollowsTheFailure(told: Told) async throws {
        let ios = try await Self.disarmed(nil, told, works: false).ios
        ios.comesDue()
        #expect(ios.alerts == [Self.failed] && ios.shown == Self.failed)
    }

    /// A Disarm of its own on record, its warning with iOS.
    private static func warned(_ ios: Ios) async throws -> GoodnightRunStore {
        let folder = Folder()
        ios.folder = folder
        let runs = GoodnightRunStore(directory: folder.url), alert = ios.alert
        let check = try #require(alert.recordDisarm(House.panel, home: "home", store: runs, now: House.tap))
        await alert.schedule(check, runs, now: House.tap)
        alert.disarmSent(before: "armed_night", store: runs, now: House.tap.addingTimeInterval(1))
        #expect(ios.pending == asked)
        return runs
    }
    private static func fails(_ ios: Ios, _ runs: GoodnightRunStore) async {
        let now = House.tap.addingTimeInterval(20)
        #expect(await ios.alert.disarmEnded(.on("armed_night", before: "armed_night", at: now), after: nil, store: runs, now: now) == .told)
    }

    /// iOS refuses the failure: the warning is all the person will get, so it stays.
    @Test func theBackupStaysWhenTheFailureIsRefused() async throws {
        let ios = Ios(), runs = try await Self.warned(ios)
        ios.refuses(from: 2)
        await Self.fails(ios, runs)
        #expect(ios.alerts.isEmpty && ios.pending == Self.asked)
        ios.comesDue()
        #expect(ios.alerts == [Self.asked])
    }

    /// A newer Disarm puts up its own warning, with the same id, while iOS takes the older one's failure: that warning stays.
    @Test func aNewerDisarmsBackupStays() async throws {
        let ios = Ios(), runs = try await Self.warned(ios)
        ios.onShown {
            _ = try? runs.disarmAlone(House.panel, home: "home", now: House.tap.addingTimeInterval(21))
            await ios.add(Self.asked, 120)
        }
        await Self.fails(ios, runs)
        #expect(ios.alerts == [Self.failed] && ios.pending == Self.asked)
        #expect(ios.cancels == 0, "never taken away, not even for a moment")
    }

    /// Nobody saw how Goodnight ended: its notice says it, and "may not have finished" doesn't come after it.
    @Test func goodnightsBackupNeverFollowsItsResult() async throws {
        let ios = Ios(), folder = Folder(), house = House(), clock = house.clock(), ha = house.haConfig(), runs = GoodnightRunStore(directory: folder.url)
        ios.folder = folder
        house.ignored = [House.door]
        house.before = { if $0 == 0 { house.pass(40) } }
        _ = await ios.alert.covering(clock, home: "home", store: runs, steps: GoodnightRuntime.steps(config: GoodnightConfig(enabled: true), haConfig: ha)) { ours, open in
            await house.run(ha: ha, clock: clock, ours: ours, open: open)
        }
        #expect(ios.shown == GoodnightNotice.didntFinish && ios.pending == nil, "still to come: \(ios.pending ?? "-")")
        ios.comesDue()
        #expect(ios.alerts == [GoodnightNotice.didntFinish])
    }

    /// Goodnight's garage read open after its minute: "Can't confirm the garage closed" doesn't follow. Closed again meanwhile, the
    /// newer Close's own stays.
    @Test(arguments: [false, true]) func theGaragesBackupNeverFollowsTheirResult(again: Bool) async throws {
        let ios = Ios(), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), alert = ios.garages, later = House.tap.addingTimeInterval(70)
        ios.folder = folder
        #expect(await alert.watch(home: "home", store: runs).began(House.garage, House.tap))
        #expect(ios.pending == GarageSafetyText.unconfirmed)
        if again {
            ios.onShown {
                _ = try? runs.changeGarages(home: "home") { $0.doors = [.init(id: House.garage, since: later)] }
                await ios.add(GarageSafetyText.unconfirmed, 180)
            }
        }
        let open = HaStateReading(entityID: House.garage, json: #"{"entity_id":"\#(House.garage)","state":"open"}"#, checkedAt: later)
        await alert.settle(by: [House.garage: open], home: "home", store: runs, now: later)
        #expect(ios.alerts == [GarageSafetyText.didntClose])
        #expect(ios.pending == (again ? GarageSafetyText.unconfirmed : nil))
        if again { #expect(ios.cancels == 0) }
    }

    /// What becomes of the second garage once the first was read open.
    enum Second: String, CaseIterable { case neverRead, closed, open }

    /// Two garages, and only one is read: "Garage didn't close" is told, and "Can't confirm" still waits, as it is the only word about the
    /// other. It goes once that one is read too, whatever it says, and the first isn't told again.
    @Test(arguments: Second.allCases) func theBackupWaitsForEveryGarage(second: Second) async throws {
        let ios = Ios(), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), alert = ios.garages, other = "cover.test_other"
        ios.folder = folder
        for id in [House.garage, other] { #expect(await alert.watch(home: "home", store: runs).began(id, House.tap)) }
        func read(_ id: String, _ state: String, at seconds: TimeInterval) async {
            let now = House.tap.addingTimeInterval(seconds)
            let reading = HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)"}"#, checkedAt: now)
            await alert.settle(by: [id: reading], home: "home", store: runs, now: now)
        }
        await read(House.garage, "open", at: 70)
        #expect(ios.alerts == [GarageSafetyText.didntClose] && ios.pending == GarageSafetyText.unconfirmed)
        await read(House.garage, "open", at: 80)
        #expect(ios.pending == GarageSafetyText.unconfirmed, "the same one again says nothing about the other")
        switch second {
        case .neverRead:
            ios.comesDue()
            #expect(ios.alerts == [GarageSafetyText.didntClose, GarageSafetyText.unconfirmed])
        case .closed, .open:
            await read(other, second.rawValue, at: 100)
            #expect(ios.pending == nil)
            #expect(ios.alerts == [GarageSafetyText.didntClose] && ios.shown == GarageSafetyText.didntClose)
        }
    }

    /// How "Garage didn't close" about the first garage got lost: iOS refused it, it ended Hearth between the record and the notice, or it
    /// is still taking it as the second garage is read.
    enum Lost: String, CaseIterable { case refused, ended, stillTaking }

    private static func reading(_ id: String, _ state: String, at seconds: TimeInterval) -> [String: HaStateReading] {
        [id: HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)"}"#, checkedAt: House.tap.addingTimeInterval(seconds))]
    }

    /// The record says that the first garage is open, and iOS doesn't have that notice. With the last garage read, it is told after all, or
    /// "Can't confirm" still waits if iOS refuses again (`refuses`): one too many is fine, none isn't.
    @Test(arguments: Lost.allCases, [Second.closed, .open]) func anOpenGarageIsNeverLeftUntold(lost: Lost, second: Second) async throws {
        for refuses in [false, true] {
            let ios = Ios(), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), alert = ios.garages, other = "cover.test_other"
            ios.folder = folder
            for id in [House.garage, other] { #expect(await alert.watch(home: "home", store: runs).began(id, House.tap)) }
            #expect(ios.handed == 1 && ios.pending == GarageSafetyText.unconfirmed)
            let first = Self.reading(House.garage, "open", at: 70), last = Self.reading(other, second.rawValue, at: 100)
            let (early, late) = (House.tap.addingTimeInterval(70), House.tap.addingTimeInterval(100))
            if refuses || lost == .refused { ios.refuses(from: 2) }
            switch lost {
            case .refused:
                await alert.settle(by: first, home: "home", store: runs, now: early)
                #expect(ios.handed == 2 && ios.alerts.isEmpty && ios.pending == GarageSafetyText.unconfirmed)
                if !refuses { ios.refuses(from: .max) }
                await alert.settle(by: last, home: "home", store: runs, now: late)
            case .ended:
                #expect(try runs.changeGarages(home: "home") { $0 = $0.settled(by: first, now: early) })
                await alert.settle(by: last, home: "home", store: runs, now: late)
            case .stillTaking:
                ios.onShown {
                    ios.onShown {}      // once
                    await alert.settle(by: last, home: "home", store: runs, now: late)
                }
                await alert.settle(by: first, home: "home", store: runs, now: early)
            }
            if refuses {
                #expect(ios.alerts.isEmpty && ios.pending == GarageSafetyText.unconfirmed)
                ios.comesDue()
                #expect(ios.alerts == [GarageSafetyText.unconfirmed])
            } else {
                #expect(ios.alerts == Array(repeating: GarageSafetyText.didntClose, count: lost == .stillTaking ? 2 : 1))
                #expect(ios.shown == GarageSafetyText.didntClose && ios.pending == nil)
            }
        }
    }

    /// A record from before says nothing about iOS, and once no garage is open the next one is told anew.
    @Test func whatIosHasIsKeptOnlyWhileAGarageIsOpen() async throws {
        let old = #"{"home":"home","doors":[{"id":"cover.test","since":0,"isOpen":true}]}"#
        let check = try JSONDecoder().decode(GoodnightGarageCheck.self, from: Data(old.utf8))
        #expect(check.hasOpen && check.told == nil)

        let ios = Ios(), folder = Folder(), runs = GoodnightRunStore(directory: folder.url), alert = ios.garages
        ios.folder = folder
        for round in [0.0, 200] {
            #expect(await alert.watch(home: "home", store: runs).began(House.garage, House.tap.addingTimeInterval(round)))
            #expect(try runs.garages()?.told == nil)
            await alert.settle(by: Self.reading(House.garage, "open", at: round + 70), home: "home", store: runs, now: House.tap.addingTimeInterval(round + 70))
            #expect(try runs.garages()?.told == true)
        }
        #expect(ios.alerts == [GarageSafetyText.didntClose, GarageSafetyText.didntClose] && ios.pending == nil)
    }
}
