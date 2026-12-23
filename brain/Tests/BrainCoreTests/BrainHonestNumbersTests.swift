import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-181 (production, 2026-12-21 UTC): CHARGING at 18:06:40, every detail reply an error, and the
/// surfaces said "Reading pending" until the refused sign-in at 18:15:10 (the widget for longer).
/// Now the approved words come with the first error reply, or with the second reply in a row that has
/// no numbers and no error, and the widget is pushed once as they come and once as they go.
@Suite struct BrainHonestNumbersTests {
    typealias S = BrainStaleChargingSessionTests
    typealias R = BrainLiveReadsTests
    static let error = S.Detail.Mode.reply(200, #"{"charging_status":{"session_id":\#(R.sessionId),"error_message":"x"}}"#)

    static let phone = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)
    static func widgets(_ h: RuntimeHarness) async -> Int { await BrainWidgetPushTests.widgetPushes(h) }

    /// Charging since just now, its first detail read answered by `first`.
    static func charging(_ first: S.Detail.Mode) async throws -> (h: RuntimeHarness, detail: S.Detail) {
        let detail = S.Detail()
        detail.set(first)
        let h = try await S.charging(detail, phone: phone)
        await S.untilDetailReads(h, 1)
        await h.runFor(10)
        return (h, detail)
    }

    static func pending(_ h: RuntimeHarness) async throws -> Bool {
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        return !view.chargingNumbersUnavailable && view.display.portNote == nil && view.state.charging?.energyKwh == nil
    }

    @Test func anErrorReplyIsSaidAtOnce() async throws {
        let (h, _) = try await Self.charging(Self.error)
        defer { h.cleanup() }
        #expect(h.stub.count(.chargingDetail) == 1)
        #expect(try await S.unavailableShown(h))
        #expect(try await S.lastLiveContent(h).portNote?.text == StaleNumbersPolicy.unavailableLine)
        #expect(try await S.lastLiveContent(h).phase == .charging)
    }

    @Test(arguments: [S.emptyDetail, "{}", #"{"charging_status":{"session_id":987654,"error":null,"error_message":""}}"#])
    func theFirstReplyWithoutNumbersOrAnErrorIsStillPending(body: String) async throws {
        let (h, detail) = try await Self.charging(.reply(200, body))
        defer { h.cleanup() }
        #expect(try await Self.pending(h), "one such reply is how a healthy charge can start")
        detail.set(.numbers(0.4))
        await S.untilDetailReads(h, 2)
        await h.runFor(10)
        #expect(try await !S.unavailableShown(h))
        #expect(try await S.lastLiveContent(h).kwh == 0.4)
    }

    @Test func theSecondInARowIsSaid() async throws {
        let (h, _) = try await Self.charging(.empty)
        defer { h.cleanup() }
        #expect(try await Self.pending(h))
        await S.untilDetailReads(h, 2)
        await h.runFor(10)
        #expect(try await S.unavailableShown(h))
    }

    /// A failed read between them says nothing about the numbers: the next one is still the second.
    @Test func aFailedReadBetweenDoesNotStartAgain() async throws {
        let (h, detail) = try await Self.charging(.empty)
        defer { h.cleanup() }
        detail.next(.reply(500, "{}"))
        await S.untilDetailReads(h, 3)
        await h.runFor(10)
        #expect(try await S.unavailableShown(h))
    }

    @Test func numbersBetweenStartAgain() async throws {
        let (h, detail) = try await Self.charging(.empty)
        defer { h.cleanup() }
        detail.next(.numbers(1))
        await S.untilDetailReads(h, 3)
        await h.runFor(10)
        #expect(try await Self.pending(h), "the first without numbers since; the old 1 kWh is gone too")
    }

    /// Never old numbers beside the words.
    @Test func anErrorAfterGoodNumbersDropsThem() async throws {
        let (h, detail) = try await Self.charging(.numbers(3))
        defer { h.cleanup() }
        detail.set(Self.error)
        await S.untilDetailReads(h, 2)
        await h.runFor(10)
        #expect(try await S.unavailableShown(h))
        let content = try await S.lastLiveContent(h)
        #expect(content.kwh == nil && content.sessionKw == nil && content.phase == .charging)
    }

    /// A charge with no run signs in for nothing (as before), but says it as honestly.
    @Test func aChargeWithNoRunSaysItToo() async throws {
        let phase = try PhoneStub.phase("charging")
        let stub = PhoneStub.stub(phase)
        stub.setDefault(.chargingDetail, .http(200, body: #"{"error":{"code":401}}"#))
        let h = try await PhoneStub.prepare(phase, stub: stub, run: false)
        defer { h.cleanup() }
        let logins = stub.count(.login)
        await h.runFor(1200)
        #expect(try await S.unavailableShown(h))
        #expect(stub.count(.login) == logins)
        #expect(await S.watchLines(h).isEmpty)
    }

    /// `"error": null` beside numbers: nothing went wrong, and the numbers are shown.
    @Test(arguments: ["error", "error_message"]) func aNullErrorIsNoError(key: String) async throws {
        let body = R.detail(kwh: 3.2).replacingOccurrences(of: #""power_kw""#, with: #""\#(key)":null,"power_kw""#)
        let (h, _) = try await Self.charging(.reply(200, body))
        defer { h.cleanup() }
        #expect(try await !S.unavailableShown(h))
        #expect(try await S.lastLiveContent(h).kwh == 3.2)
    }

    // MARK: - The widget: once as the words come, once as they go

    @Test func theWidgetIsPushedOncePerChangeNeverPerRead() async throws {
        let (h, detail) = try await Self.charging(.numbers(1))
        defer { h.cleanup() }
        await h.runFor(900)
        let before = await Self.widgets(h)
        detail.set(Self.error)
        await h.runFor(400)
        #expect(await Self.widgets(h) == before + 1, "the words came")
        let reads = h.stub.count(.chargingDetail)
        await h.runFor(1800)
        #expect(h.stub.count(.chargingDetail) >= reads + 10)
        #expect(await Self.widgets(h) == before + 1, "and nothing for each read")
        detail.set(.numbers(2))
        await h.runFor(400)
        #expect(await Self.widgets(h) == before + 2, "the words went")
        await h.runFor(1800)
        #expect(await Self.widgets(h) == before + 2)
    }

    /// Replies that alternate on every read: one pair of pushes, then at most one pair in 30 min, and
    /// the widget is never left with words that are not true.
    @Test func repliesThatAlternateDoNotPushOnEveryRead() async throws {
        let (h, detail) = try await Self.charging(.numbers(1))
        defer { h.cleanup() }
        await h.runFor(900)
        let start = await Self.widgets(h), began = h.clock.now()
        var changes = 0, pushedAt: [TimeInterval] = []
        for read in 0..<48 {
            detail.set(read.isMultiple(of: 2) ? Self.error : .numbers(Double(read)))
            let before = await Self.widgets(h)
            await S.untilDetailReads(h, h.stub.count(.chargingDetail) + 1)
            await h.runFor(10)
            #expect(try await S.unavailableShown(h) == read.isMultiple(of: 2), "the view is right after every read")
            changes += 1
            let now = await Self.widgets(h)
            pushedAt += Array(repeating: h.clock.now().timeIntervalSince(began), count: now - before)
            if try await !S.unavailableShown(h) {
                let left = await h.runtime.widgetMoment?.numbersUnavailable
                #expect(left == false, "never left with words that went")
            }
        }
        let sent = await Self.widgets(h) - start
        #expect(changes == 48 && sent == pushedAt.count)
        #expect(sent >= 4 && sent.isMultiple(of: 2), "pairs: \(sent)")
        for (index, at) in pushedAt.enumerated() where index >= 2 && index.isMultiple(of: 2) {
            #expect(at - pushedAt[index - 1] >= WidgetNumbersPolicy.gap - 30, "a new pair 30 min after the last: \(pushedAt)")
        }
    }

    /// Held back, still true after 30 min: pushed then, once.
    @Test func wordsHeldBackGoOnceTheGapIsOver() async throws {
        let (h, detail) = try await Self.charging(.numbers(1))
        defer { h.cleanup() }
        await h.runFor(900)
        for mode in [Self.error, .numbers(2)] {
            detail.set(mode)
            await h.runFor(400)
        }
        let before = await Self.widgets(h)
        detail.set(Self.error)
        await h.runFor(900)
        #expect(await Self.widgets(h) == before, "no push of its own")
        #expect(try await S.unavailableShown(h), "said everywhere it is read")
        await h.runFor(1200)
        #expect(await Self.widgets(h) == before + 1, "still true: the widgets hear of it")
        detail.set(.numbers(3))
        await h.runFor(400)
        #expect(await Self.widgets(h) == before + 2)
    }

    /// Words another change carried to the widgets inside the 30 min are pushed away as they go.
    @Test func wordsAnotherPushCarriedAreTakenBack() async throws {
        let (h, detail) = try await Self.charging(.numbers(1))
        defer { h.cleanup() }
        await h.runFor(900)
        for mode in [Self.error, .numbers(2)] {
            detail.set(mode)
            await h.runFor(400)
        }
        detail.set(Self.error)
        await h.runFor(400)
        let before = await Self.widgets(h)
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        #expect(try await h.phoneCommand(.autoOn).outcome == "finished")
        await h.runFor(400)
        #expect(await Self.widgets(h) > before, "Auto changed: pushed, with the words")
        let carried = await Self.widgets(h)
        #expect(await h.runtime.widgetMoment?.numbersUnavailable == true)
        detail.set(.numbers(3))
        await h.runFor(400)
        #expect(await Self.widgets(h) == carried + 1, "the words went")
    }

    // MARK: - Words held back, but drawn on a phone all the same

    /// A charge whose words came and went, and came again inside the 30 min: held back.
    private static func heldBack() async throws -> (h: RuntimeHarness, detail: S.Detail) {
        let (h, detail) = try await charging(.numbers(1))
        await h.runFor(900)
        for mode in [error, .numbers(2), error] {
            detail.set(mode)
            await h.runFor(400)
        }
        #expect(try await S.unavailableShown(h))
        #expect(await h.runtime.widgetMoment?.numbersUnavailable == false, "held back")
        return (h, detail)
    }

    /// The widget's own read drew them, however often: one push as they go, and no second one.
    @Test(arguments: [1, 5]) func heldWordsAPhoneReadAreTakenBackOnce(reads: Int) async throws {
        let (h, detail) = try await Self.heldBack()
        defer { h.cleanup() }
        let before = await Self.widgets(h)
        for _ in 0..<reads {
            #expect(await h.runtime.snapshot(client: .iphone).phone?.chargingNumbersUnavailable == true)
            await h.runFor(30)
        }
        #expect(await Self.widgets(h) == before, "the words' coming is still held back")
        detail.set(.numbers(3))
        await h.runFor(400)
        #expect(await Self.widgets(h) == before + 1, "the words went")
        _ = await h.runtime.snapshot(client: .iphone)
        await h.runFor(900)
        #expect(await Self.widgets(h) == before + 1, "once")
    }

    /// The owner taps refresh while they are held back: the phone reads the brain again and draws them.
    @Test func heldWordsARefreshDrewAreTakenBackOnce() async throws {
        let (h, detail) = try await Self.heldBack()
        defer { h.cleanup() }
        let before = await Self.widgets(h)
        #expect(try await BrainLiveReadsTests.checkPlugs(h).source == "iphone")
        await h.runFor(30)
        #expect(await h.runtime.snapshot(client: .iphone).phone?.chargingNumbersUnavailable == true)
        #expect(await Self.widgets(h) == before, "still held back")
        detail.set(.numbers(3))
        await h.runFor(400)
        #expect(await Self.widgets(h) == before + 1, "the words went")
        await h.runFor(900)
        #expect(await Self.widgets(h) == before + 1, "once")
    }

    /// The push for a command's result makes the widget draw them (Auto off when it is off already: the
    /// moment is the same), whether or not its read is seen: taken back once they go.
    @Test func heldWordsAResultsPushCarriedAreTakenBackOnce() async throws {
        let (h, detail) = try await Self.heldBack()
        defer { h.cleanup() }
        let before = await Self.widgets(h)
        #expect(try await h.phoneCommand(.autoOff).outcome == "finished")
        await h.runFor(60)
        #expect(await h.runtime.widgetMoment?.numbersUnavailable == false, "not pushed for the words")
        #expect(await Self.widgets(h) == before + 1, "the result's own push")
        detail.set(.numbers(3))
        await h.runFor(400)
        #expect(await Self.widgets(h) == before + 2, "the words went")
        await h.runFor(900)
        #expect(await Self.widgets(h) == before + 2, "once")
    }

    /// No phone drew them (nobody read, or only the dashboard): nothing to take back.
    @Test(arguments: [nil, SnapshotClient.dashboard]) func heldWordsNoPhoneDrewNeedNoPush(client: SnapshotClient?) async throws {
        let (h, detail) = try await Self.heldBack()
        defer { h.cleanup() }
        let before = await Self.widgets(h)
        _ = await h.runtime.snapshot(client: client)
        detail.set(.numbers(3))
        await h.runFor(900)
        #expect(await Self.widgets(h) == before)
    }

    /// Replies that alternate while a phone reads after each one: never more than one push per spell of the
    /// words, and never words left on the widget.
    @Test func alternatingRepliesAPhoneReadsPushOncePerSpell() async throws {
        let (h, detail) = try await Self.heldBack()
        defer { h.cleanup() }
        let start = await Self.widgets(h)
        for spell in 1...8 {
            _ = await h.runtime.snapshot(client: .iphone)
            for mode in [S.Detail.Mode.numbers(Double(spell + 2)), Self.error] {
                detail.set(mode)
                await S.untilDetailReads(h, h.stub.count(.chargingDetail) + 1)
                await h.runFor(10)
                _ = await h.runtime.snapshot(client: .iphone)
                #expect(await Self.widgets(h) == start + spell, "spell \(spell): one, as its words went")
            }
        }
    }

    // MARK: - 2026-12-21, in its real order

    /// CHARGING 18:06:40; error replies; the stale sign-in refused by DataDome (403) at the fourth
    /// (18:15:10); the detail's 401 at 19:42:40, the account host's at 19:43:40; signed in 19:49:12; numbers at
    /// 19:50:40. The words from the first reply to the numbers, the charge and its site right all along.
    @Test func theChargeOf21DecemberIsHonestThroughout() async throws {
        let detail = S.Detail()
        detail.set(Self.error)
        let h = try await S.charging(detail, phone: Self.phone)
        defer { h.cleanup() }
        let logins = h.stub.count(.login), start = h.clock.now()
        h.stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock)])
        await S.untilDetailReads(h, 1)
        await h.runFor(10)
        let widgetsAtStart = await Self.widgets(h)
        func honest(_ when: String) async throws {
            #expect(try await S.unavailableShown(h), "\(when)")
            let content = try await S.lastLiveContent(h)
            #expect(content.phase == .charging && content.kwh == nil && content.sessionKw == nil, "\(when)")
            #expect(content.site == BrainActionsTests.location.title, "\(when)")
            #expect(content.portNote?.text.hasPrefix(StaleNumbersPolicy.unavailableLine) == true, "\(when)")
        }
        try await honest("18:07, the first reply")
        await S.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1, "the one stale sign-in, refused")
        try await honest("18:15, the sign-in refused")
        while h.clock.now() < start + 5760 { await h.runFor(30) }
        try await honest("19:42, before the 401s")
        #expect(h.stub.count(.login) == logins + 1, "none after the refusal")
        let reads = h.stub.count(.chargingDetail)
        detail.set(.reply(401, "{}"))
        await S.untilDetailReads(h, reads + 1)
        detail.set(.numbers(10.4))
        let places = h.stub.count(.inlineStatus)
        h.stub.script(.inlineStatus, [.http(401, body: "{}")])
        for _ in 0..<60 where h.stub.count(.inlineStatus) == places { await h.runFor(10) }
        try await honest("19:43, refused by both hosts")
        #expect(await Self.widgets(h) == widgetsAtStart, "nothing changed on the widget until now")
        for _ in 0..<240 where try await S.unavailableShown(h) { await h.runFor(10) }
        await h.runFor(10)
        #expect(try await S.lastLiveContent(h).kwh == 10.4)
        #expect(try await !S.unavailableShown(h))
        #expect(h.stub.count(.login) == logins + 2, "the 401's own sign-in")
        await h.runFor(600)
        let sent = await Self.widgets(h) - widgetsAtStart
        #expect(sent == 1, "the words went: \(sent)")
    }
}
