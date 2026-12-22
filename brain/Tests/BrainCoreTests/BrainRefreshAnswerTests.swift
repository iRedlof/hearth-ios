import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-29: a refresh within 20 s of the run's last reading pulls nothing (`LiveReadPolicy.refreshGap`),
/// and looked unanswered. The snapshot's `refreshed` now answers it from that reading.
@Suite struct BrainRefreshAnswerTests {
    typealias R = BrainLiveReadsTests

    /// The saved site's two plugs, free.
    static let plugs = BrainPlugCheckTests.allFree.replacingOccurrences(of: ":101,", with: ":13104611,")
        .replacingOccurrences(of: ":102,", with: ":16235001,")

    /// A run in a hold whose map was read `seconds` ago. `checked`: its plugs were checked just before
    /// that; otherwise not for longer than a check's cooldown.
    static func readAgo(_ seconds: TimeInterval, plugsFail: Bool = false, checked: Bool = false) async throws
        -> (h: RuntimeHarness, readAt: Date) {
        let h = try await BrainRunPushTests.phoneRun()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 1800)))
        h.stub.setDefault(.stations, plugsFail ? .http(503, body: "") : .http(200, body: Self.plugs))
        // The join's own plug read failed (no reply set yet); past its cooldown a check reads again.
        await h.runFor(plugsFail ? 31 : PlugCheckPolicy.cooldown + 31)
        if checked || plugsFail {
            h.clock.advance(25)
            let first = try await R.checkPlugs(h)
            #expect((first.note == PlugCheckNotes.failed) == plugsFail, "\(first.note)")
            await h.runtime.tick()
        } else {
            let last = await h.runtime.lastMapReadAt
            for _ in 0..<120 where await h.runtime.lastMapReadAt == last {
                h.clock.advance(1)
                await h.runtime.tick()
            }
        }
        let readAt = h.clock.now()
        #expect(await h.runtime.lastMapReadAt == readAt)
        h.clock.advance(seconds)
        return (h, readAt)
    }

    static func refreshed(_ h: RuntimeHarness) async -> RefreshAnswer? { await h.runtime.snapshot().refreshed }

    /// The plugs are read anew, and nothing else is asked: the run's reading is the answer.
    @Test func aRefreshSoonAfterAReadingIsAnsweredFromIt() async throws {
        let (h, readAt) = try await Self.readAgo(12)
        defer { h.cleanup() }
        let requests = h.stub.requests.count, plugs = h.stub.count(.stations)
        let row = try await R.checkPlugs(h)
        await h.runtime.tick()
        #expect(h.stub.requests.count == requests + 1 && h.stub.count(.stations) == plugs + 1, "the plugs alone")
        #expect(await Self.refreshed(h) == RefreshAnswer(requestId: row.id, readAt: readAt, note: "Updated just now"))
    }

    @Test func aRefreshThatReadsIsNotAnsweredFromTheOldReading() async throws {
        let (h, _) = try await Self.readAgo(5)
        defer { h.cleanup() }
        _ = try await R.checkPlugs(h)
        #expect(await Self.refreshed(h) != nil)
        h.clock.advance(16)
        _ = try await R.checkPlugs(h)
        #expect(await Self.refreshed(h) == nil, "21 s after the reading: a real read, and the old answer is gone")
    }

    @Test func anAnswerLeavesOnceItsReadingIsAMinuteOld() async throws {
        let (h, _) = try await Self.readAgo(12)
        defer { h.cleanup() }
        _ = try await R.checkPlugs(h)
        h.clock.advance(47)
        #expect(await Self.refreshed(h) != nil, "59 s")
        h.clock.advance(1)
        #expect(await Self.refreshed(h) == nil, "60 s is no longer just now")
    }

    /// Old counts are never "Updated just now", whatever the check answers with (#313's follow-up).
    @Test func countsTheCheckDidNotReadAreNotUpdatedJustNow() async throws {
        let (h, _) = try await Self.readAgo(12, checked: true)
        defer { h.cleanup() }
        #expect(try await R.checkPlugs(h).note == PlugCheckNotes.justNow)
        #expect(await Self.refreshed(h) == nil)
    }

    /// A reply that names none of the site's plugs brought no counts.
    @Test func aCheckThatFoundNoneOfTheSitesPlugsIsNotUpdatedJustNow() async throws {
        let (h, _) = try await Self.readAgo(12)
        defer { h.cleanup() }
        h.stub.setDefault(.stations, .http(200, body: BrainPlugCheckTests.allFree))
        #expect(try await R.checkPlugs(h).note == "Checked")
        #expect(await Self.refreshed(h) == nil)
    }

    /// Blocked, then held back: the counts from before, right after a good reading of the run.
    @Test func aCheckHeldBackByTheLimitIsNotUpdatedJustNow() async throws {
        let (h, _) = try await Self.readAgo(12, checked: true)
        defer { h.cleanup() }
        h.stub.setDefault(.stations, .http(403, body: StubBodies.dataDomeBlock))
        h.clock.advance(PlugCheckPolicy.cooldown + 10)
        #expect(try await R.checkPlugs(h).note == PlugCheckNotes.limited)
        try await Self.expectOldCounts(h, PlugCheckNotes.limitedShowing)
    }

    @Test func aCheckPastTheHoursLimitIsNotUpdatedJustNow() async throws {
        let (h, _) = try await Self.readAgo(12, checked: true)
        defer { h.cleanup() }
        for _ in 0..<PublicMapPolicy.hourlyCalls {
            h.clock.advance(PlugCheckPolicy.cooldown + 1)
            _ = try await R.checkPlugs(h)
        }
        try await Self.expectOldCounts(h, PlugCheckNotes.budgetSpent)
    }

    /// Past the cooldown, 12 s after a good reading of the run: `note`, and nothing says it was updated.
    static func expectOldCounts(_ h: RuntimeHarness, _ note: String) async throws {
        h.clock.advance(PlugCheckPolicy.cooldown + 1)
        await h.runtime.tick()
        h.clock.advance(12)
        let reads = h.stub.count(.userStatus)
        let row = try await R.checkPlugs(h)
        #expect(row.note.hasPrefix(note) && row.outcome == "finished", "\(row.note)")
        await h.runtime.tick()
        #expect(h.stub.count(.userStatus) == reads, "the run had just read")
        #expect(await refreshed(h) == nil)
    }

    /// `lastMapReadAt` is stamped as a read starts: one that failed updated nothing.
    @Test func aFailedReadIsNeverUpdatedJustNow() async throws {
        let (h, readAt) = try await Self.readAgo(1)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(503, body: ""))
        for _ in 0..<120 where await h.runtime.lastMapReadAt == readAt {
            h.clock.advance(1)
            await h.runtime.tick()
        }
        h.clock.advance(3)
        #expect(try await R.checkPlugs(h).outcome == "finished", "the plugs were read")
        #expect(await Self.refreshed(h) == nil)
    }

    /// The run's reading was good but the refresh's own plug read failed: the row says it couldn't be
    /// read, so nothing beside it may say it was updated (found by the gate probes).
    @Test func aRefreshWhosePlugReadFailedIsNotUpdatedJustNow() async throws {
        let (h, _) = try await Self.readAgo(12, plugsFail: true)
        defer { h.cleanup() }
        let requests = h.stub.requests.count
        let row = try await R.checkPlugs(h)
        #expect(row.note == PlugCheckNotes.failed)
        #expect(h.stub.requests.count == requests, "answered by the last attempt")
        #expect(await Self.refreshed(h) == nil)
        #expect(!h.logs.lines.contains { $0.contains(PlugCheckNotes.failed) && $0.contains(RefreshAnswer.justNow) })
    }

    @Test func withNoRunARefreshIsThePlugChecksOwn() async throws {
        let phase = try PhoneStub.phase("not-queued")
        let h = try await PhoneStub.prepare(phase, stub: PhoneStub.stub(phase), run: false)
        defer { h.cleanup() }
        _ = try await R.checkPlugs(h)
        _ = try await R.checkPlugs(h)
        #expect(await Self.refreshed(h) == nil)
    }

    /// The cadence: a refresh every 10 s for 10 minutes makes the requests it made before `refreshed`.
    @Test func refreshesEveryTenSecondsReadNoMoreThanBefore() async throws {
        let (h, _) = try await Self.readAgo(0, plugsFail: true) // as measured before
        defer { h.cleanup() }
        let reads = h.stub.count(.userStatus), all = h.stub.requests.count
        for _ in 0..<60 {
            await h.runFor(10)
            _ = try await R.checkPlugs(h)
            await h.runtime.tick()
        }
        print("QA29 ten minutes: status=\(h.stub.count(.userStatus) - reads) all=\(h.stub.requests.count - all)")
        #expect(h.stub.count(.userStatus) - reads == Self.statusBefore)
        #expect(h.stub.requests.count - all == Self.allBefore)
    }
    /// Measured on the code before `refreshed` (2026-12-22).
    static let statusBefore = 30, allBefore = 37

    @Test func theSnapshotSaysItOnTheWire() throws {
        let id = try #require(UUID(uuidString: "A0000000-0000-4000-8000-000000000029"))
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let answer = RefreshAnswer(requestId: id, readAt: Date(timeIntervalSince1970: 1_796_749_200), note: "Updated just now")
        let data = try BrainJSON.encoder(timeZone: zone).encode(RefreshAnswerJSON(answer))
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(json == ["id": "a0000000-0000-4000-8000-000000000029", "readAt": "2026-12-08T09:00:00-08:00",
                         "note": "Updated just now"])
    }
}
