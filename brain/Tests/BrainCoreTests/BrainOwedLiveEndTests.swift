import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-49 (sandbox E2E 0.3.31): a Live Activity the brain started by push whose activity token had
/// not come could not be ended; the end was dropped with no line and no retry. Now the end is said
/// once, owed per install, and paid by the loop (ruling F-69) only when nothing newer can be the
/// activity it would end: no run, nothing live in the latest reading, exactly one token, and no
/// activity started after the debt. It is cleared only once delivered, lapses after 8 h, never goes
/// to another install, and a new run on the phone clears it.
///
/// These use only APIs that exist before the fix, so they run (and fail) on main too.
@Suite struct BrainOwedLiveEndTests {
    static let owedFile = "owed-live-end.json"
    static let eightHours: TimeInterval = 8 * 3600
    /// Past the brain's next not-queued read (every 300 s with no run): a token registered with no
    /// `activityStartedAt` is paid only on a reading after it (F-73).
    static let pastTheNextRead: TimeInterval = 310

    /// A phone with alerts and push-to-start, no activity token yet.
    static func startable(_ id: String = PushFixtures.deviceA) -> PushDevice {
        PushFixtures.device(id, alert: id == PushFixtures.deviceA ? PushFixtures.alert : PushFixtures.token("e"),
                            start: id == PushFixtures.deviceA ? PushFixtures.start : PushFixtures.token("f", length: 160),
                            activities: [])
    }

    /// A widget Join from `phone`, started by push; then, with `restart`, a brain restart; then a
    /// Leave before the activity token came. The harness returned is the one now running.
    static func pushStartedThenLeft(_ h: RuntimeHarness, phone: String = PushFixtures.deviceA,
                                    restart: Bool = false) async throws -> RuntimeHarness {
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        #expect(try await h.phoneCommand(.join, from: phone, via: .widget).outcome == "finished")
        await h.runFor(60)
        let startToken = phone == PushFixtures.deviceA ? PushFixtures.start : PushFixtures.token("f", length: 160)
        #expect(await h.pushesSent().contains { $0.token == startToken }, "started by push")
        let now = restart ? try await h.restarted() : h
        if restart { await now.runtime.tick() }
        // The Leave's preflight still sees the place in line; its re-read, and every read after, none.
        now.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting), .http(200, body: StubBodies.idle)])
        now.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        _ = try await now.phoneCommand(.leave, from: phone)
        await now.runFor(31)
        #expect(await now.runtime.runRecord == nil, "the Leave ended the run")
        return now
    }

    static func make(phones: [PushDevice] = [startable()]) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes, run: false)
        try await h.setUpPushes(phones)
        return h
    }

    static func ends(_ h: RuntimeHarness) async -> [SentPush] {
        await h.pushesSent().filter { $0.event == "end" }
    }

    static func owedExists(_ h: RuntimeHarness) -> Bool {
        FileManager.default.fileExists(atPath: h.file(owedFile).path)
    }

    /// `device` registers an activity token (and its activity's start, when given), then the loop
    /// looks; with `read`, the clock then passes the next ChargePoint read.
    static func registers(_ h: RuntimeHarness, _ tokens: [String] = [PushFixtures.activity],
                          device: String = PushFixtures.deviceA, startedAt: Date? = nil,
                          read: Bool = false) async throws {
        let base = startable(device)
        try await h.runtime.pushes.register(PushDevice(deviceId: device, environment: base.environment, scope: base.scope,
                                                       alertToken: base.alertToken, pushToStartToken: base.pushToStartToken,
                                                       activityTokens: tokens, registeredAt: h.clock.now(),
                                                       activityStartedAt: startedAt))
        await h.runtime.tick()
        if read { await h.runFor(pastTheNextRead) }
    }

    static func lines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries.filter { $0.push == "liveEnd" }
    }

    // MARK: - The happy path

    @Test func aPushStartedActivityLeftBeforeItsTokenIsEndedOnceWhenTheTokenComes() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        #expect(await Self.ends(h).isEmpty, "nothing to end it with yet")
        let skip = try #require(await Self.lines(h).last { $0.outcome == "skipped" })
        #expect(skip.note == "no activity token")
        #expect(Self.owedExists(h), "owed, on disk")
        try await Self.registers(h, read: true)
        let ends = await Self.ends(h)
        #expect(ends.count == 1)
        #expect(ends.first?.token == PushFixtures.activity)
        #expect(ends.first?.aps["dismissal-date"] as? Int == 0, "gone at once (F-68)")
        #expect(!Self.owedExists(h), "delivered: paid")
        try await Self.registers(h, read: true)
        #expect(await Self.ends(h).count == 1, "never twice")
    }

    /// Review 3: the end keeps the brain time of when it became owed, so it can never overtake a
    /// newer update the phone showed since (ActivityKit keeps the newer).
    @Test func theEndKeepsTheTimeItBecameOwed() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        let owedAt = Int(h.clock.now().timeIntervalSince1970)
        await h.runFor(1800)
        try await Self.registers(h, read: true)
        let end = try #require(await Self.ends(h).first)
        let stamp = try #require(end.aps["timestamp"] as? Int)
        #expect(stamp <= owedAt, "stamped when owed, not when sent")
        #expect(stamp < Int(h.clock.now().timeIntervalSince1970) - 1000)
    }

    // MARK: - Never a newer, wanted activity (F-69)

    /// The ChargePoint app joins with no brain run: the app's activity token registers while the
    /// reading shows the owner in line. No end; the debt is dropped as a newer activity's.
    @Test func aChargePointAppJoinWithNoRunIsNeverEnded() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        #expect(Self.owedExists(h))
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(400)
        #expect(await h.runtime.runRecord == nil, "joined in ChargePoint's app: seen, not owned")
        try await Self.registers(h)
        await h.runFor(600)
        // Regression (the first-round fix, 96caae3, sent this end and dismissed the wanted card).
        #expect(await Self.ends(h).isEmpty, "the in-line card is never dismissed")
        #expect(!h.apns.sent.contains { $0.event == "end" && $0.token == PushFixtures.activity })
        #expect(await Self.lines(h).contains { $0.note == "owed end cleared · a newer activity" })
        #expect(!Self.owedExists(h))
    }

    @Test func anActivityStartedAfterTheDebtIsNeverEnded() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        await h.runFor(120)
        try await Self.registers(h, startedAt: h.clock.now() - 10) // started by the app, after the debt
        await h.runFor(600)
        // Regression (the first-round fix, 96caae3, ended the app's new activity here).
        #expect(await Self.ends(h).isEmpty)
        #expect(!h.apns.sent.contains { $0.event == "end" && $0.token == PushFixtures.activity })
        #expect(await Self.lines(h).contains { $0.note == "owed end cleared · a newer activity" })
    }

    @Test func aRegistrationHoldingAnOldAndANewTokenEndsNothing() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        try await Self.registers(h, [PushFixtures.activity, PushFixtures.otherActivity])
        #expect(await Self.ends(h).isEmpty, "which token is the old activity's cannot be told")
        #expect(!Self.owedExists(h))
    }

    // MARK: - Delivery, lapse, restart, phones

    /// Review 2: a 410 before delivery keeps the debt (the token goes); the next token pays it.
    @Test func aFailedEndKeepsTheDebtForTheNextToken() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        h.apns.reply(.status(410, reason: "Unregistered"))
        try await Self.registers(h, read: true)
        _ = await h.pushesSent()
        #expect(Self.owedExists(h), "not delivered: still owed")
        try await Self.registers(h, [PushFixtures.otherActivity])
        await h.runFor(400) // the next try waits out the 1 min backoff (at the loop's next step)
        _ = await h.pushesSent()
        let delivered = await h.apns.sent.filter { $0.event == "end" && $0.token == PushFixtures.otherActivity }
        #expect(delivered.count == 1)
        #expect(!Self.owedExists(h))
    }

    @Test func noTokenEverSendsNothingAndTheDebtLapsesAfterEightHours() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        await h.runFor(Self.eightHours + 120)
        #expect(await Self.ends(h).isEmpty)
        #expect(!Self.owedExists(h), "lapsed")
        #expect(await Self.lines(h).contains { $0.note == "owed end cleared · lapsed after 8 h" })
        try await Self.registers(h, read: true)
        #expect(await Self.ends(h).isEmpty, "a token after the lapse ends nothing")
    }

    @Test func aNewRunOnThePhoneClearsTheDebtAndIsNotEnded() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        #expect(Self.owedExists(h), "owed before the new run")
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        #expect(try await h.phoneCommand(.join).outcome == "finished")
        #expect(await h.runtime.runRecord != nil)
        #expect(!Self.owedExists(h), "cleared by the new run")
        try await Self.registers(h, [PushFixtures.otherActivity])
        await h.runFor(60)
        let sent = await h.pushesSent()
        #expect(!sent.contains { $0.event == "end" }, "the new run is not ended")
        #expect(sent.contains { $0.token == PushFixtures.otherActivity && $0.event == "update" })
    }

    /// Review 5: a restart between the push-start and the end still owes it (`livePushed`).
    @Test func aRestartBetweenThePushStartAndTheEndStillOwesIt() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make(), restart: true)
        defer { h.cleanup() }
        #expect(Self.owedExists(h), "owed though the restart forgot what it pushed")
        try await Self.registers(h, read: true)
        #expect(await Self.ends(h).count == 1)
    }

    @Test func theDebtSurvivesARestartAndGoesOnlyToItsOwnInstall() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make(phones: [Self.startable(),
                                                                                Self.startable(PushFixtures.deviceB)]))
        defer { h.cleanup() }
        let again = try await h.restarted()
        await again.runtime.tick()
        try await Self.registers(again, [PushFixtures.otherActivity], device: PushFixtures.deviceB)
        #expect(await Self.ends(again).isEmpty, "never sent to another install")
        try await Self.registers(again, read: true)
        let ends = await Self.ends(again)
        #expect(ends.count == 1 && ends.first?.token == PushFixtures.activity)
    }

    /// Review 4: one debt per install; paying one keeps the other.
    @Test func twoPhonesEachKeepTheirOwnDebt() async throws {
        let base = try await Self.make(phones: [Self.startable(), Self.startable(PushFixtures.deviceB)])
        let h = try await Self.pushStartedThenLeft(base)
        defer { h.cleanup() }
        _ = try await Self.pushStartedThenLeft(h, phone: PushFixtures.deviceB)
        let owed = try String(decoding: Data(contentsOf: h.file(Self.owedFile)), as: UTF8.self)
        #expect(owed.contains(PushFixtures.deviceA) && owed.contains(PushFixtures.deviceB), "two debts")
        try await Self.registers(h, read: true)
        #expect(await Self.ends(h).count == 1)
        #expect(Self.owedExists(h), "the other phone's debt stays")
        try await Self.registers(h, [PushFixtures.otherActivity], device: PushFixtures.deviceB, read: true)
        #expect(await Self.ends(h).count == 2)
        #expect(!Self.owedExists(h))
    }

    /// Review 6: two registrations close together queue one end.
    @Test func twoRegistrationsCloseTogetherQueueOneEnd() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        let base = Self.startable()
        let device = PushDevice(deviceId: base.deviceId, environment: base.environment, scope: base.scope,
                                alertToken: base.alertToken, pushToStartToken: base.pushToStartToken,
                                activityTokens: [PushFixtures.activity], registeredAt: h.clock.now())
        try await h.runtime.pushes.register(device)
        try await h.runtime.pushes.register(device)
        await h.runtime.tick()
        await h.runtime.tick()
        await h.runFor(Self.pastTheNextRead)
        #expect(await Self.ends(h).count == 1)
    }

    /// Unchanged: a phone with its activity token is ended at once and owes nothing. A guard: it
    /// passes on main too.
    @Test func aPhoneWithItsActivityTokenIsEndedAtOnceAsBefore() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        _ = try await h.phoneCommand(.leave)
        await h.runFor(31)
        #expect(await Self.ends(h).count == 1)
        #expect(!Self.owedExists(h), "nothing owed")
    }

    // MARK: - Scoped re-review: a failing owed end never repeats every step

    /// APNs refuses the end (400, the token kept): the loop keeps running and nothing is sent again
    /// to the same token list. A new token gets one more try after the backoff; after 3 failed sends
    /// the debt is given up, said once.
    @Test func aRefusedEndIsTriedOnlyOnNewTokensAndGivenUpAfterThree() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        let oldStart = t0 - 60 // a known start before the debt: paid with no wait for a read (F-73)
        h.apns.reply(.status(400, reason: "BadRequest"), .status(400, reason: "BadRequest"),
                     .status(400, reason: "BadRequest"))
        try await Self.registers(h, startedAt: oldStart)
        await h.runFor(1800)
        #expect(await Self.ends(h).count == 1, "the same token list: never again")
        #expect(Self.owedExists(h), "still owed: only refused")
        try await Self.registers(h, [PushFixtures.otherActivity], startedAt: oldStart)
        await h.runFor(10)
        #expect(await Self.ends(h).count == 2, "a new token, past the 1 min backoff: one more try")
        try await Self.registers(h, [PushFixtures.token("7", length: 160)], startedAt: oldStart)
        await h.runFor(120)
        #expect(await Self.ends(h).count == 2, "within the 5 min backoff: not yet")
        await h.runFor(600) // past the backoff, at the loop's next step
        #expect(await Self.ends(h).count == 3, "the third and last try")
        #expect(!Self.owedExists(h), "given up")
        let given = await Self.lines(h).filter { $0.outcome == "given up" }
        #expect(given.count == 1)
        #expect(given.first?.note == "owed end given up · 3 sends were not delivered")
        try await Self.registers(h, [PushFixtures.token("8", length: 160)], startedAt: oldStart)
        await h.runFor(600)
        #expect(await Self.ends(h).count == 3, "the cap holds")
        let journalLines = await h.runtime.journal.entries(since: t0 - 60, limit: 5000).entries.filter { $0.push == "liveEnd" }
        #expect(journalLines.count < 20, "the journal does not grow per step: \(journalLines.count)")
    }

    /// A run on another phone drops this phone's debt, said with its own reason.
    @Test func aRunOnAnotherPhoneDropsTheDebtWithItsOwnReason() async throws {
        let base = try await Self.make(phones: [Self.startable(), Self.startable(PushFixtures.deviceB)])
        let h = try await Self.pushStartedThenLeft(base)
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        #expect(try await h.phoneCommand(.join, from: PushFixtures.deviceB).outcome == "finished")
        try await Self.registers(h)
        #expect(await Self.ends(h).isEmpty)
        #expect(await Self.lines(h).contains { $0.note == "owed end cleared · a run on another phone" })
    }

    // MARK: - Never on a stale reading (F-73, regression gate 0.3.32)
    // (Plain Int/Bool locals: a failing #expect reflects its sub-expressions, and reflecting a
    // pushes array crashes the Linux test runner.)

    static func endCount(_ h: RuntimeHarness) async -> Int { await ends(h).count }

    static func hasLine(_ h: RuntimeHarness, _ note: String) async -> Bool {
        await lines(h).contains { $0.note == note }
    }

    /// The gate's qa49-neg: the owner joins in ChargePoint's own app (no run), and within 5 min,
    /// before the brain's next not-queued read, the phone registers the new activity's token with
    /// no `activityStartedAt`. The latest reading (still "not in line") is older than the token, so
    /// nothing is paid; the next reading shows the queue and the debt is dropped.
    @Test func aTokenWithNoStartBeforeAFreshReadingWaitsAndAJoinSeenThenDropsIt() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting)) // joined in the app
        await h.runFor(120)
        try await Self.registers(h)
        await h.runFor(5)
        let early = await Self.endCount(h)
        #expect(early == 0, "the reading is older than the token: wait")
        let stillOwed = Self.owedExists(h)
        #expect(stillOwed, "still owed, not paid")
        await h.runFor(600)
        let noRun = await h.runtime.runRecord == nil
        #expect(noRun, "seen in line, not owned")
        let later = await Self.endCount(h)
        #expect(later == 0, "the in-line card is never dismissed")
        let anyEnd = h.apns.sent.contains { $0.event == "end" }
        #expect(!anyEnd)
        let dropped = await Self.hasLine(h, "owed end cleared · a newer activity")
        #expect(dropped)
        let gone = !Self.owedExists(h)
        #expect(gone)
    }

    /// No `activityStartedAt` and no join: the end waits for the first reading after the token,
    /// which shows nothing live, and is then paid exactly once.
    @Test func aTokenWithNoStartIsPaidOnceAtTheNextReadingShowingNothingLive() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        let reads = h.stub.count(.userStatus)
        try await Self.registers(h)
        await h.runFor(5)
        let early = await Self.endCount(h)
        #expect(early == 0, "no reading since the token yet")
        await h.runFor(400)
        let readsAfter = h.stub.count(.userStatus)
        #expect(readsAfter > reads, "a not-queued read came")
        let paid = await Self.endCount(h)
        #expect(paid == 1)
        let toToken = await Self.ends(h).first?.token == PushFixtures.activity
        #expect(toToken)
        let gone = !Self.owedExists(h)
        #expect(gone, "delivered: paid")
        await h.runFor(600)
        let total = await Self.endCount(h)
        #expect(total == 1, "never twice")
    }

    /// A known `activityStartedAt` from before the debt: the token is the old activity's; paid at
    /// once, with no wait for a reading (as before F-73).
    @Test func aKnownOlderStartIsPaidAtOnce() async throws {
        let h = try await Self.pushStartedThenLeft(try await Self.make())
        defer { h.cleanup() }
        try await Self.registers(h, startedAt: t0 - 60)
        let paid = await Self.endCount(h)
        #expect(paid == 1, "paid at once")
        let gone = !Self.owedExists(h)
        #expect(gone)
    }
}
