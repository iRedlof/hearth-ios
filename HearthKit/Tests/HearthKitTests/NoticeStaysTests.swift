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

    /// iOS and its notices with one identifier. As Apple describes it: a new one takes the place of one still to come and of one showing.
    private final class Ios: @unchecked Sendable {
        private let lock = NSLock()
        private var (coming, showing): (String?, String?) = (nil, nil)
        private var (_handed, _done, _gaps, _shown) = (0, 0, 0, [String]())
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
        /// It refuses each one from the `number`th on.
        func refuses(from number: Int) { lock.withLock { refusesFrom = number } }

        func removeShown() { lock.withLock { if showing != nil { _gaps += 1 }; showing = nil } }
        func cancel() { lock.withLock { coming = nil } }
        /// The one still to come has its time.
        func comesDue() { lock.withLock { if let coming { showing = coming; _shown.append(coming) }; coming = nil } }
        func add(_ words: String, _ after: TimeInterval?) async {
            let number = lock.withLock { _handed += 1; return _handed }
            if number == 1, slow == .takesLate { await held() }
            lock.withLock {
                guard number < refusesFrom else { return }
                if after == nil { (showing, coming) = (words, nil); _shown.append(words) } else { coming = words }
            }
            if number == 1, slow == .answersLate { await held() }
            lock.withLock { _done += 1 }
        }
        private func held() async { for _ in 0..<12_000 where lock.withLock({ holds }) { try? await Task.sleep(for: .milliseconds(5)) } }

        /// As the app hands them over (`HouseNotify.replace`).
        var alert: GoodnightAlert {
            var alert = GoodnightAlert(show: { notice, after in
                _ = await NoticeHandover.replace(after: after, denied: { false }, limit: .seconds(600), removeShown: { self.removeShown() },
                                                 cancel: { self.cancel() }) { await self.add(notice.title, after) }
            }, remove: { self.cancel(); self.removeShown() },
                                       later: .init(denied: { false }, clearShown: { self.removeShown() }, cancel: { self.cancel() }, add: { await self.add($0.title, $1) }))
            alert.scheduleLimit = .seconds(600)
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
}
