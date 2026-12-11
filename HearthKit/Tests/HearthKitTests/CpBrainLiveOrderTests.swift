import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The phone keeps the brain's time for the Live Activity's state (`phone.updatedAt`, brain 0.3.2)
/// with each answer, so its own update of that state carries the time the brain's push of it
/// carries (`CpLiveContent.updatedAt`), and ActivityKit orders the two by the brain alone.
@Suite struct CpBrainLiveOrderTests {
    typealias F = CpBrainFixture
    static let updatedAt = F.t0.addingTimeInterval(-42)

    static func body(_ state: CpState, updatedAt: Date?) throws -> Data {
        let view = CpBrainPhoneView(state: state, display: F.iPhoneDisplay(state, now: F.t0), observedAt: F.t0,
                                    updatedAt: updatedAt)
        return try F.brainBody(now: F.t0, phone: try F.phoneJson(view))
    }

    static func store() -> CpBrainViewStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-live-order-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return F.viewStore(url)
    }

    @Test func theAnswersBrainTimeIsKeptForTheLiveActivity() async throws {
        let store = Self.store()
        _ = await F.read(try Self.body(F.offered, updatedAt: Self.updatedAt), store: store)
        let record = try #require(store.current(scope: F.scope, since: nil))
        #expect(record.liveUpdatedAt == Self.updatedAt)
        // A failed read after it keeps the time: the activity is then marked stale with it.
        try store.markFailed(scope: F.scope, at: F.t0.addingTimeInterval(5))
        #expect(store.current(scope: F.scope, since: nil)?.liveUpdatedAt == Self.updatedAt)
    }

    @Test func theLiveActivityFollowsTheBrainsStateTime() async throws {
        let store = Self.store()
        _ = await F.read(try Self.body(F.offered, updatedAt: Self.updatedAt), store: store)
        #expect(try #require(store.current(scope: F.scope, since: nil)).liveStateTime == Self.updatedAt)
    }

    /// Brain 0.3.1 sends no state time: the phone orders its update by the answer's own brain time
    /// (0.3.1 stamps its pushes with the brain's clock at sending), never the phone's now.
    @Test func aBrainBefore032IsOrderedByTheAnswersTime() async throws {
        let store = Self.store()
        _ = await F.read(try Self.body(F.offered, updatedAt: nil), store: store)
        let record = try #require(store.current(scope: F.scope, since: nil))
        #expect(record.liveUpdatedAt == nil)
        #expect(record.liveStateTime == F.t0, "the answer's `now`")
    }

    /// A record written by TestFlight 72 (no `liveUpdatedAt`) still reads, with none.
    @Test func aRecordFromBeforeTheTimeStillDecodes() throws {
        let record = F.record(F.offered)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        json.removeValue(forKey: "liveUpdatedAt")
        let old = try JSONDecoder().decode(CpBrainViewRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.liveUpdatedAt == nil)
        #expect(old.state == record.state)
    }
}

/// Marking a shown activity stale, and keeping one of two, by the brain's time when the content
/// carries one.
@Suite struct CpLiveAdoptionBrainTimeTests {
    typealias F = CpBrainFixture

    static func content(checkedAt: Date?, updatedAt: Date?) -> CpLiveContent {
        CpLiveContent(phase: .held, word: "On hold", site: "Work", autoOn: true, checkedAt: checkedAt, updatedAt: updatedAt)
    }

    @Test func aStateTheBrainGaveAfterTheCachedAnswerIsNotMarkedStale() {
        let cached = F.record(F.offered, brainNow: F.t0)
        let pushed = Self.content(checkedAt: F.t0.addingTimeInterval(-60), updatedAt: F.t0.addingTimeInterval(4))
        #expect(!CpLiveAdoption.marksStale(shown: pushed, cached: cached), "a 0.3.2 push after the answer")
        let fromTheAnswer = Self.content(checkedAt: F.t0, updatedAt: cached.liveStateTime)
        #expect(CpLiveAdoption.marksStale(shown: fromTheAnswer, cached: cached), "the answer's own state goes stale")
    }

    @Test func contentWithoutABrainTimeIsMarkedByItsReadingAsBefore() {
        let cached = F.record(F.offered, brainNow: F.t0)
        #expect(CpLiveAdoption.marksStale(shown: Self.content(checkedAt: F.t0, updatedAt: nil), cached: cached))
        #expect(!CpLiveAdoption.marksStale(shown: Self.content(checkedAt: F.t0 + 5, updatedAt: nil), cached: cached))
        #expect(CpLiveAdoption.marksStale(shown: Self.content(checkedAt: nil, updatedAt: nil), cached: cached))
        #expect(!CpLiveAdoption.marksStale(shown: Self.content(checkedAt: F.t0, updatedAt: F.t0), cached: nil))
    }

    @Test func ofTwoActivitiesTheNewerBrainStateIsKept() {
        let older = CpLiveAdoption.Shown.order(id: "a", hasPushToken: true,
                                               content: Self.content(checkedAt: F.t0 + 30, updatedAt: F.t0 + 1))
        let newer = CpLiveAdoption.Shown.order(id: "b", hasPushToken: true,
                                               content: Self.content(checkedAt: F.t0, updatedAt: F.t0 + 9))
        #expect(CpLiveAdoption.duplicates(showing: [older, newer]) == ["a"])
    }
}

/// The brain push-starts a run's activity when the Join came from a widget or a Live Activity key,
/// or no token came within 10 s (`LivePushStartPolicy`); should the app's own start
/// land too, one of the two is ended (`CpLiveAdoption.duplicates`), whichever order they came in.
@Suite struct CpLivePushStartDuplicateTests {
    typealias F = CpBrainFixture

    static func content(updatedAt: Date) -> CpLiveContent {
        CpLiveContent(phase: .inLine, word: "In line", place: 5, site: "Work", autoOn: true, checkedAt: F.t0,
                      updatedAt: updatedAt)
    }

    @Test(arguments: [true, false])
    func aPushStartAndALocalStartLeaveOne(_ pushStartFirst: Bool) {
        let pushStarted = CpLiveAdoption.Shown.order(id: "push", hasPushToken: true, content: Self.content(updatedAt: F.t0 + 3))
        let local = CpLiveAdoption.Shown.order(id: "local", hasPushToken: true, content: Self.content(updatedAt: F.t0))
        let shown = pushStartFirst ? [pushStarted, local] : [local, pushStarted]
        #expect(CpLiveAdoption.duplicates(showing: shown) == ["local"], "the brain's newer state is kept")
        // A local start still waiting for its token: the one the brain can update stays.
        let tokenless = CpLiveAdoption.Shown.order(id: "local", hasPushToken: false, content: Self.content(updatedAt: F.t0 + 9))
        #expect(CpLiveAdoption.duplicates(showing: [tokenless, pushStarted]) == ["local"])
    }
}
