import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-127 (#310's review, 2026-12-22): what an owner is told after the brain was off, in words that
/// claim only what was known when it stopped; told once, whatever crashes in between, and never one
/// account's outage lost for another's.
@Suite struct OutageAlertTests {
    typealias D = BrainDowntimeTests
    static let a = PhoneRoutesTests.accountA, b = PhoneRoutesTests.accountB
    static let installB = UUID(uuidString: PushFixtures.deviceB)!

    /// What an account had when the brain stopped.
    struct Before: Sendable {
        /// The run's state; nil: no run.
        var run: String?
        /// The last `state` line's waitlist state, and whether a session was live.
        var state: String?
        var charging = false
        var alerts = true
        var phone = true
        /// What the run last sent, and the state's deadline from the stop on.
        var act = ""
        var deadline: TimeInterval?
        /// A Leave after the last reading: how its request ended.
        var leave: RequestOutcome?
    }

    static func device(_ id: AccountId) -> PushDevice {
        id == a ? D.phone : PushFixtures.device(PushFixtures.deviceB, alert: String(repeating: "b7", count: 32), start: nil)
    }

    /// A brain that ran with `accounts`, then was cut off (or stopped) with them as they were.
    static func stopped(_ accounts: [AccountId: Before], clean: Bool = false) async throws -> HostHarness {
        let ids = [a, b].filter { accounts[$0] != nil }
        let h = try await HostHarness.make(ids: ids)
        for id in ids { _ = try await h.linked(id == a ? D.install : installB, nickname: id == a ? "Main" : "Second") }
        let task = try await D.running(h)
        for id in ids {
            let account = try #require(h.accounts[id])
            #expect(await eventually { await account.runtime.bootedAt != nil })
            // The harness's centers read the key from the account's folder; production's from the root.
            try await PushCenter.storeKey(try PushFixtures.key(), in: account.dir, secrets: h.secrets)
            if accounts[id]?.phone == true { try await account.runtime.pushes.register(device(id)) }
        }
        await D.stop(h, task, clean: clean)
        // Written with nothing running, so no read of the stopped brain's own comes after it.
        for id in ids {
            let account = try #require(h.accounts[id]), before = try #require(accounts[id])
            if let phase = before.run {
                var track = RunTrack()
                track.phase = phase
                track.lastAct = before.act
                track.phaseUntil = before.deadline.map { Int64((h.clock.now() + $0).timeIntervalSince1970 * 1000) }
                try await account.runtime.saveRun(
                    RunRecord(run: CpRun(armed: true), startedAt: h.clock.now(), source: "iphone", device: "iPhone",
                              deviceId: device(id).deviceId, track: track))
            }
            if let state = before.state {
                account.runtime.journal.log(JournalEntry(t: h.clock.now(), kind: .state).with {
                    $0.to = state
                    $0.charging = before.charging
                    $0.deadline = before.deadline.map { h.clock.now() + $0 }
                })
            }
            if let leave = before.leave { ended(leave, on: account.runtime, at: h.clock.now()) }
            await account.runtime.journal.flush()
            guard !before.alerts else { continue }
            var none = await account.runtime.settings
            none.alerts.offer = false
            none.alerts.accepted = false
            none.alerts.snoozed = false
            none.alerts.second = false
            none.alerts.move = false
            try JSONEncoder().encode(none).write(to: account.dir.appendingPathComponent("settings.json"))
        }
        return h
    }

    /// Started again (a new process), with every account booted but those in `waiting` (no clock yet).
    static func started(_ h: HostHarness, waiting: Set<AccountId> = [], failing: Bool = false,
                        phoneless: Bool = false)
        async throws -> (h: HostHarness, task: Task<Void, Never>) {
        let back = try await h.restarted()
        for account in back.accounts.all {
            account.sync.isSynced = !waiting.contains(account.runtime.id)
            // No reading of this start's own but the ones a test gives it.
            account.stub.setDefault(.userStatus, .offline(.timedOut))
            if failing { for _ in 0..<20 { account.apns.reply(.status(400, reason: "BadTopic")) } }
        }
        let task = Task { await back.host.run() }
        for account in back.accounts.all where !waiting.contains(account.runtime.id) {
            // This start's own line, written once the outage is loaded.
            #expect(await eventually {
                await account.runtime.journal.flush()
                return await account.runtime.journal.entries(onDayOf: h.clock.now())
                    .contains { $0.kind == .downtime && $0.t == h.clock.now() }
            })
            // Tried (sent or refused), or not needed.
            let id = account.runtime.id
            #expect(await eventually {
                await account.runtime.pushes.drain()
                return await account.runtime.outage == nil || !told(back, id).isEmpty || phoneless
            })
        }
        #expect(await eventually { D.lastUp(back) == BrainLastUp(at: h.clock.now(), clean: false) })
        return (back, task)
    }

    static func told(_ h: HostHarness, _ id: AccountId = a) -> [String] {
        (h.accounts[id]?.apns.sent ?? []).compactMap { $0.aps["alert"] as? [String: Any] }
            .filter { ($0["title"] as? String) == "Hearth is back" }.map { $0["body"] as? String ?? "" }
    }

    /// The alerts one account gets after `off` seconds.
    static func alerts(_ before: Before, off: TimeInterval, clean: Bool = false) async throws -> [String] {
        let h = try await stopped([a: before], clean: clean)
        defer { h.cleanup() }
        h.clock.advance(off)
        let (back, task) = try await started(h)
        await D.stop(back, task, clean: true)
        #expect(!FileManager.default.fileExists(atPath: outageFile(back, a)), "nothing is owed after it")
        return told(back)
    }

    static func outageFile(_ h: HostHarness, _ id: AccountId) -> String {
        h.accounts[id]?.dir.appendingPathComponent("outage.json").path ?? ""
    }

    // MARK: - The words, for every state

    static let line = "Hearth was offline 3 h; your place in line may be gone"
    static let held = "Hearth was offline 3 h; your charger may no longer be held"
    static let charging = "Hearth was offline 3 h; check your car's charging"
    static let plain = "Hearth was offline 3 h"

    @Test(arguments: [("WAITING", line), ("PENDING", line), ("PASS", line), ("ACCEPT_PENDING", held),
                      ("PENDING_PLUG_IN", held), ("DIB_PENDING_PLUG_IN", held), ("CHARGING", charging),
                      ("CHARGING_FAULT", plain), ("DIB_PLUG_OUT", plain), ("PENDING_PLUG_OUT", plain),
                      ("OVER_STAYED", plain), ("BLOCKED", plain), ("NOT_QUEUED", plain), ("", plain)])
    func aRunIsToldWhatItMayHaveLost(phase: String, words: String) async throws {
        #expect(try await Self.alerts(Before(run: phase), off: 3 * 3600) == [words])
    }

    @Test func everyStateOfTheLineHasItsWords() {
        #expect(CP_QUEUE_PHASES.count == 12, "a new state needs its words here and in the test above")
    }

    /// No run: the last state saved. With nothing at stake, only the journal says it.
    @Test(arguments: [("WAITING", false, [line]), ("PENDING_PLUG_IN", false, [held]), ("CHARGING", true, [charging]),
                      ("NOT_QUEUED", true, [charging]), ("NOT_QUEUED", false, []), ("PENDING_PLUG_OUT", true, []),
                      ("OVER_STAYED", true, []), ("CHARGING_FAULT", false, [])] as [(String, Bool, [String])])
    func withNoRunTheLastStateDecides(state: String, session: Bool, words: [String]) async throws {
        #expect(try await Self.alerts(Before(state: state, charging: session), off: 3 * 3600) == words)
    }

    @Test func nothingKnownOrEveryAlertOffTellsNoOne() async throws {
        #expect(try await Self.alerts(Before(), off: 3 * 3600).isEmpty)
        #expect(try await Self.alerts(Before(run: "WAITING", alerts: false), off: 3 * 3600).isEmpty)
    }

    // MARK: - The threshold

    @Test(arguments: [true, false]) func fifteenMinutesIsARestartAndASecondMoreIsAnOutage(clean: Bool) async throws {
        for off in [20.0, 120, 300, 900] {
            #expect(try await Self.alerts(Before(run: "WAITING"), off: off, clean: clean).isEmpty, "\(off) s")
        }
        #expect(try await Self.alerts(Before(run: "WAITING"), off: 901, clean: clean)
            == ["Hearth was offline 15 min; your place in line may be gone"])
    }

    /// 2026-12-22, a run in line: the 3 h 46 min gap is told, the 2 min restart after it is not.
    @Test func theMorningOf22DecemberIsToldOnce() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600 + 46 * 60 + 19)
        let (first, one) = try await Self.started(h)
        await D.stop(first, one, clean: true)
        h.clock.advance(132)
        let (second, two) = try await Self.started(first)
        await D.stop(second, two, clean: true)
        #expect(Self.told(first) == ["Hearth was offline 3 h 46 min; your place in line may be gone"])
        #expect(Self.told(second).isEmpty)
    }

    // MARK: - Two accounts

    @Test func eachAccountIsToldItsOwn() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "CHARGING"), Self.b: Before(state: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h)
        await D.stop(back, task, clean: true)
        #expect(Self.told(back, Self.a) == [Self.charging])
        #expect(Self.told(back, Self.b) == [Self.line])
    }

    /// The first account boots and the brain beats again; it is cut off before the second one boots.
    @Test func oneAccountsStartNeverLosesAnothersOutage() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "CHARGING"), Self.b: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (first, one) = try await Self.started(h, waiting: [Self.b])
        #expect(Self.told(first, Self.a) == [Self.charging])
        #expect(Self.told(first, Self.b).isEmpty)
        await D.stop(first, one, clean: false)
        h.clock.advance(30)
        let (second, two) = try await Self.started(first)
        await D.stop(second, two, clean: true)
        #expect(Self.told(second, Self.b) == [Self.line], "its own outage, not the 30 s since")
        #expect(Self.told(second, Self.a).isEmpty, "told already")
    }

    // MARK: - Crashes and failed sends

    /// Cut off before Apple accepted it: told by the next start. Accepted: never again, whatever the
    /// number of starts.
    @Test func aCrashLoopTellsItOnce() async throws {
        var h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        let root = h
        defer { root.cleanup() }
        h.clock.advance(3 * 3600)
        var bodies: [String] = []
        for failing in [true, true, false, false, false] {
            let (back, task) = try await Self.started(h, failing: failing)
            if failing {
                #expect(FileManager.default.fileExists(atPath: Self.outageFile(back, Self.a)), "still owed")
            } else {
                bodies += Self.told(back)
            }
            await D.stop(back, task, clean: false)
            back.clock.advance(20)
            h = back
        }
        #expect(bodies == [Self.line])
        let lines = await D.downtimes(h).map(\.note)
        #expect(lines.filter { $0 == "Back after 3 h off (unclean stop)" }.count == 1, "\(lines)")
    }

    /// Not accepted: tried again after 5 min, then accepted, then never again.
    @Test func aFailedSendIsTriedAgain() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h, failing: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[Self.a])
        let tried = Self.told(back).count
        #expect(tried == 1)
        await account.runtime.tellOutageIfOwed(at: h.clock.now() + 299)
        await account.runtime.pushes.drain()
        #expect(Self.told(back).count == tried, "not before its time")
        for minutes in [5.0, 20, 80] {
            await account.runtime.tellOutageIfOwed(at: h.clock.now() + minutes * 60)
            await account.runtime.pushes.drain()
        }
        #expect(Self.told(back).count == tried + 3)
        #expect(await account.runtime.outage != nil, "refused each time: still owed")
        await account.runtime.tellOutageIfOwed(at: h.clock.now() + 2 * 3600)
        #expect(await account.runtime.outage == nil, "two hours later it is given up")
        #expect(await Self.cancelled(back) == ["no phone could be told in time"])
        #expect(Self.told(back).count == tried + 3)
    }

    @Test func withNoPhoneItIsOwedUntilOneRegisters() async throws {
        let h = try await Self.stopped([Self.a: Before(state: "WAITING", phone: false)])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h, phoneless: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[Self.a])
        #expect(await account.runtime.outage != nil)
        try await account.runtime.pushes.register(D.phone)
        await account.runtime.tellOutageIfOwed(at: h.clock.now() + 300)
        await account.runtime.pushes.drain()
        #expect(Self.told(back) == [Self.line])
        #expect(await account.runtime.outage == nil)
    }

    // MARK: - The words at each send (#310's second review)

    static func cancelled(_ h: HostHarness, _ id: AccountId = a) async -> [String] {
        await D.downtimes(h).filter { $0.outcome == AccountOutage.cancelled }
            .compactMap { $0.note?.replacingOccurrences(of: "\"Hearth is back\" alert cancelled: ", with: "") }
    }

    /// Back after 3 h with the first send refused; then `meanwhile`; then the retry an hour on.
    static func retried(_ before: Before, reading: JournalEntry?, run: @Sendable (RunRecord?) -> RunRecord? = { $0 })
        async throws -> (told: [String], cancelled: [String], owed: Bool) {
        try await retried(before, readings: reading.map { [$0] } ?? [], run: run)
    }

    /// The same with several readings, a minute apart.
    static func retried(_ before: Before, readings: [JournalEntry], run: @Sendable (RunRecord?) -> RunRecord? = { $0 })
        async throws -> (told: [String], cancelled: [String], owed: Bool) {
        let h = try await stopped([a: before])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await started(h, failing: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[a])
        let first = told(back).count
        #expect(first == 1)
        for (index, reading) in readings.enumerated() {
            account.runtime.journal.log(reading.with { $0.t = h.clock.now() + Double(60 * (index + 1)) })
        }
        let old = await account.runtime.runRecord
        let new = run(old)
        if new != old { if let new { try await account.runtime.saveRun(new) } else { try await account.runtime.endRun() } }
        await account.runtime.tellOutageIfOwed(at: h.clock.now() + 3600)
        await account.runtime.pushes.drain()
        return (Array(told(back).dropFirst(first)), await cancelled(back), await account.runtime.outage != nil)
    }

    static func reading(_ state: String, charging: Bool = false) -> JournalEntry {
        JournalEntry(t: t0, kind: .state).with {
            $0.to = state
            $0.charging = charging
        }
    }

    @Test func withNoReadingSinceTheClaimStands() async throws {
        let now = try await Self.retried(Before(run: "WAITING"), reading: nil)
        #expect(now.told == [Self.line] && now.cancelled.isEmpty)
    }

    /// Still in line, held or charging: nothing was lost, so only how long it was.
    @Test(arguments: ["WAITING", "PASS", "ACCEPT_PENDING", "PENDING_PLUG_IN", "CHARGING", "DIB_PLUG_OUT"])
    func aReadingSinceEndsTheClaim(state: String) async throws {
        // Back in line is a hold that was lost: `aHoldLostWhileOffKeepsItsWords`.
        let hold = ["WAITING", "PASS"].contains(state) ? [] : [Before(state: "PENDING_PLUG_IN")]
        for before in [Before(run: "WAITING"), Before(run: "CHARGING")] + hold {
            let now = try await Self.retried(before, reading: Self.reading(state, charging: state == "CHARGING"))
            #expect(now.told == [Self.plain] && now.cancelled.isEmpty, "\(before)")
        }
    }

    @Test(arguments: [("CHARGING", "NOT_QUEUED", "the charge has ended"),
                      ("CHARGING", "OVER_STAYED", "the charge has ended"),
                      ("CHARGING", "PENDING_PLUG_OUT", "the charge has ended")])
    func oldNewsIsCancelledAndJournaled(before: String, now: String, why: String) async throws {
        for was in [Before(run: before), Before(state: before, charging: before == "CHARGING")] {
            let after = try await Self.retried(was, reading: Self.reading(now))
            #expect(after.told.isEmpty && after.cancelled == [why] && !after.owed, "\(was)")
        }
    }

    // MARK: - Lost while off, or left since (QA-203)

    /// The first reading already shows the place gone: it was lost while the brain was off, so the owner
    /// is told, with a run going, one that ended on that reading, or none.
    @Test(arguments: [("WAITING", line), ("PASS", line), ("ACCEPT_PENDING", held), ("PENDING_PLUG_IN", held)])
    func aPlaceLostWhileOffIsStillTold(before: String, words: String) async throws {
        let gone = Self.reading("NOT_QUEUED")
        for was in [Before(run: before), Before(state: before)] {
            for readings in [[gone], [gone, gone]] {
                let now = try await Self.retried(was, readings: readings)
                #expect(now.told == [words] && now.cancelled.isEmpty, "\(was)")
            }
        }
        let ended = try await Self.retried(Before(run: before), readings: [gone]) { _ in nil }
        #expect(ended.told == [words] && ended.cancelled.isEmpty)
    }

    /// Still there at the first reading, gone at a later one: the owner left, or was told by other alerts.
    @Test(arguments: ["WAITING", "PENDING_PLUG_IN"]) func aPlaceLeftSinceIsOldNews(before: String) async throws {
        for was in [Before(run: before), Before(state: before)] {
            let now = try await Self.retried(was, readings: [Self.reading(before), Self.reading("NOT_QUEUED")])
            #expect(now.told.isEmpty && now.cancelled == ["no longer in line"] && !now.owed, "\(was)")
        }
    }

    /// Lost, joined again and left again; or a new run: the owner knows.
    @Test func aPlaceTakenAgainEndsTheClaim() async throws {
        let gone = Self.reading("NOT_QUEUED"), waiting = Self.reading("WAITING")
        let back = try await Self.retried(Before(state: "WAITING"), readings: [gone, waiting])
        #expect(back.told == [Self.plain] && back.cancelled.isEmpty)
        let left = try await Self.retried(Before(state: "WAITING"), readings: [gone, waiting, gone])
        #expect(left.told.isEmpty && left.cancelled == ["no longer in line"])
        let new = try await Self.retried(Before(run: "WAITING"), readings: [gone]) { old in
            old.map { RunRecord(run: $0.run, startedAt: $0.startedAt + 4 * 3600, source: $0.source, device: $0.device,
                                deviceId: $0.deviceId, track: $0.track) }
        }
        #expect(new.told.isEmpty && new.cancelled == ["a new run has started"])
    }

    /// The hold was lost, the place in line was not.
    @Test(arguments: ["WAITING", "PENDING", "PASS"]) func aHoldLostWhileOffKeepsItsWords(now: String) async throws {
        for was in [Before(run: "PENDING_PLUG_IN"), Before(state: "ACCEPT_PENDING")] {
            let still = try await Self.retried(was, readings: [Self.reading(now)])
            #expect(still.told == [Self.held] && still.cancelled.isEmpty, "\(was)")
            let heldAgain = try await Self.retried(was, readings: [Self.reading(now), Self.reading("PENDING_PLUG_IN")])
            #expect(heldAgain.told == [Self.plain], "held again")
            let left = try await Self.retried(was, readings: [Self.reading(now), Self.reading("NOT_QUEUED")])
            #expect(left.told.isEmpty && left.cancelled == ["no longer in line"], "left since")
        }
    }

    /// Plugged in while the brain was off: the hold was used, not lost.
    @Test func aHoldThatBecameAChargeIsNotLost() async throws {
        for reading in [Self.reading("CHARGING", charging: true), Self.reading("NOT_QUEUED", charging: true)] {
            #expect(try await Self.retried(Before(run: "PENDING_PLUG_IN"), readings: [reading]).told == [Self.plain])
        }
    }

    /// Auto's own "Out of the waitlist" (or the offer's) reached the phone: that is the news, told once.
    /// Refused too: the outage's alert is still owed.
    @Test(arguments: [true, false], [CpTrackEvent.ended(.removed, alert: true, untilMs: nil), .ranOutWithAutoOff(untilMs: nil)])
    func theRunsOwnAlertTellsItOnce(accepted: Bool, end: CpTrackEvent) async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h, failing: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[Self.a])
        let first = Self.told(back).count
        account.runtime.journal.log(Self.reading("NOT_QUEUED").with { $0.t = h.clock.now() + 60 })
        account.apns.forgetReplies()
        if !accepted { account.apns.reply(.status(400, reason: "BadTopic")) }
        _ = await account.runtime.follow(end, after: CpTrack(run: CpRun(), track: RunTrack(), event: end), live: nil,
                                         at: h.clock.now() + 60)
        await account.runtime.pushes.drain()
        #expect(await account.runtime.runRecord == nil, "the run has ended")
        await account.runtime.tellOutageIfOwed(at: h.clock.now() + 3600)
        await account.runtime.pushes.drain()
        #expect(Array(Self.told(back).dropFirst(first)) == (accepted ? [] : [Self.line]))
        #expect(await Self.cancelled(back) == (accepted ? ["another alert told the owner the place is gone"] : []))
        #expect(await account.runtime.outage == nil)
    }

    // MARK: - Left on purpose, or gone by another way (#328's review)

    /// A Leave's request, as `acceptCommand` and `finishRequest` journal it.
    static func ended(_ outcome: RequestOutcome, on runtime: AccountRuntime, at now: Date) {
        let id = UUID()
        runtime.journal.log(.request(id: id, command: "leave", source: "iphone", via: nil, at: now))
        runtime.journal.log(JournalEntry(t: now, kind: .requestDone).with {
            $0.request = id.uuidString.lowercased()
            $0.outcome = outcome.wire
            $0.note = outcome.note
        })
    }

    /// Back in line with the first alert refused and no reading yet; the owner taps Leave, and ChargePoint
    /// answers `reply`. Then the retry.
    @Test(arguments: [(StubChargePoint.Reply?.none, true), (.offline(.timedOut), true), (.http(403, body: "{}"), false)])
    func aLeaveBeforeTheFirstReadingIsNoLoss(reply: StubChargePoint.Reply?, sent: Bool) async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h, failing: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[Self.a])
        let first = Self.told(back).count
        account.apns.forgetReplies()
        // Its check reads the place; its re-read fails, so no reading has been journaled.
        account.stub.confirmActions()
        if let reply { account.stub.setDefault(.leave, reply) }
        account.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting)])
        try await account.runtime.setWatchOnly(false)
        let leave = BrainCommand(requestId: UUID(), source: .iphone, kind: .leave)
        #expect(try await account.runtime.acceptCommand(leave))
        await account.runtime.runCommand(leave)
        #expect(account.stub.count(.leave) == 1)
        account.runtime.journal.log(Self.reading("NOT_QUEUED").with { $0.t = h.clock.now() + 60 })
        await account.runtime.tellOutageIfOwed(at: h.clock.now() + 3600)
        await account.runtime.pushes.drain()
        #expect(Array(Self.told(back).dropFirst(first)) == (sent ? [] : [Self.line]))
        #expect(await Self.cancelled(back) == (sent ? ["the owner left the line"] : []))
    }

    /// A Leave sent before the brain went off, with no reading after it: nothing was at stake. By the run's
    /// own track, or (the run ended with it, or none) by the journal. A refused one changed nothing.
    @Test func aLeaveJustBeforeTheOutageIsNoLoss() async throws {
        let unclear = RequestOutcome.failed(ActionNotes.uncertain), refused = RequestOutcome.failed(ActionNotes.noLiveEntry)
        for before in [Before(run: "WAITING", act: CP_ACT_LEAVE), Before(run: "PENDING_PLUG_IN", act: CP_ACT_LEAVE),
                       Before(state: "WAITING", leave: .finished("Left")), Before(state: "PENDING_PLUG_IN", leave: .finished("Left")),
                       Before(state: "WAITING", leave: unclear), Before(run: "WAITING", leave: unclear)] {
            #expect(try await Self.alerts(before, off: 3 * 3600).isEmpty, "\(before)")
        }
        for before in [Before(state: "WAITING", leave: refused), Before(run: "WAITING", leave: refused)] {
            #expect(try await Self.alerts(before, off: 3 * 3600) == [Self.line], "\(before)")
        }
    }

    /// Left, then joined again just before the brain went off: that Leave says nothing about the new run.
    @Test func aLeaveBeforeTheRunSaysNothingOfIt() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        let runtime = try #require(h.accounts[Self.a]).runtime, off = h.clock.now() + 60
        Self.ended(.finished("Left"), on: runtime, at: h.clock.now() - 5)
        #expect(await runtime.outageKeeper.outage(since: off, until: off + 3600, stop: "clean").stake == .inLine)
        Self.ended(.finished("Left"), on: runtime, at: h.clock.now() + 5)
        #expect(await runtime.outageKeeper.outage(since: off, until: off + 3600, stop: "clean").stake == .nothing)
    }

    /// A Leave that didn't take: the next reading shows the place, so it can be lost again.
    @Test func aLeaveThatDidNotTakeEndsNothing() {
        let owed = Self.owed(.inLine), left = Self.leftLine, gone = Self.reading("NOT_QUEUED"), waiting = Self.reading("WAITING")
        #expect(owed.telling(since: [left, waiting], run: nil, now: t0) == .tell(Self.back(Self.plain)))
        #expect(owed.telling(since: [left, gone], run: nil, now: t0) == .cancel("the owner left the line"))
        #expect(owed.telling(since: [gone, waiting, left, gone], run: nil, now: t0) == .cancel("the owner left the line"))
        #expect(owed.telling(since: [left.with { $0.command = "snooze" }, gone], run: nil, now: t0) == .tell(Self.back(Self.line)),
                "only a Leave leaves")
    }

    static let leftLine = JournalEntry(t: t0, kind: .requestDone).with {
        $0.command = "leave"
        $0.outcome = "finished"
    }

    static func back(_ body: String) -> CpAlertContent { CpAlertContent(title: "Hearth is back", body: body, id: "hearth.offline") }

    static func owed(_ stake: AccountOutage.Stake, heldUntil: Date? = nil, run: Date? = nil) -> AccountOutage {
        AccountOutage(since: t0 - 3 * 3600, until: t0, stop: "unclean", stake: stake, runStartedAt: run, heldUntil: heldUntil)
    }

    /// Out of line with the plug-in deadline ahead: the car may be plugged in and its session not shown yet.
    /// Told once the deadline has passed; not after the owner's or Auto's own snooze, which empties the line.
    @Test func aHoldWaitsForItsPlugInDeadline() async throws {
        let owed = Self.owed(.held, heldUntil: t0 + 600), gone = Self.reading("NOT_QUEUED")
        #expect(owed.telling(since: [gone], run: nil, now: t0 + 599) == .wait(t0 + 600))
        #expect(owed.telling(since: [gone], run: nil, now: t0 + 600) == .tell(Self.back(Self.held)))
        #expect(owed.telling(since: [gone, Self.reading("CHARGING", charging: true)], run: nil, now: t0 + 60)
            == .tell(Self.back(Self.plain)))
        #expect(Self.owed(.held, heldUntil: t0 + 9 * 3600).telling(since: [gone], run: nil, now: t0) == .tell(Self.back(Self.held)),
                "never past the time the alert is given up")
        for (before, until) in [(Before(run: "PENDING_PLUG_IN", deadline: 4 * 3600), 4 * 3600.0),
                                (Before(state: "DIB_PENDING_PLUG_IN", deadline: 4 * 3600), 4 * 3600),
                                (Before(run: "PENDING_PLUG_IN", act: CP_ACT_SNOOZE, deadline: 4 * 3600), nil),
                                (Before(run: "ACCEPT_PENDING", deadline: 4 * 3600), nil)] as [(Before, Double?)] {
            let h = try await Self.stopped([Self.a: before])
            defer { h.cleanup() }
            let since = h.clock.now(), keeper = try #require(h.accounts[Self.a]).runtime.outageKeeper
            let kept = await keeper.outage(since: since, until: since + 3 * 3600, stop: "clean")
            #expect(kept.heldUntil == until.map { since + $0 }, "\(before)")
            #expect(try JSONDecoder().decode(AccountOutage.self, from: JSONEncoder().encode(kept)) == kept)
        }
    }

    /// The run is still going and will say itself that the place is gone: its alert is waited for, at most
    /// `ownAlertWithin`.
    @Test func theRunsOwnAlertGoesFirst() {
        let gone = Self.reading("NOT_QUEUED").with { $0.t = t0 + 60 }, within = AccountOutage.ownAlertWithin
        func run(_ phase: String, armed: Bool = true, act: String = "") -> RunRecord {
            RunRecord(run: CpRun(armed: armed), startedAt: t0 - 9999, source: "iphone", device: "iPhone",
                      deviceId: nil, track: RunTrack(phase: phase, lastAct: act))
        }
        let owed = Self.owed(.inLine, run: t0 - 9999)
        #expect(owed.telling(since: [gone], run: run("WAITING"), now: t0 + 61) == .wait(t0 + 61 + AccountOutage.ownAlertCheck))
        #expect(owed.telling(since: [gone], run: run("ACCEPT_PENDING", armed: false), now: t0 + 61)
            == .wait(t0 + 61 + AccountOutage.ownAlertCheck))
        #expect(owed.telling(since: [gone], run: run("WAITING"), now: t0 + 60 + within) == .tell(Self.back(Self.line)))
        #expect(owed.telling(since: [gone], run: run("WAITING", armed: false), now: t0 + 61) == .tell(Self.back(Self.line)),
                "a run with Auto off ends silently")
        #expect(owed.telling(since: [gone], run: nil, now: t0 + 61) == .tell(Self.back(Self.line)))
        // A hold: from its deadline on, the run still needs its two readings.
        let hold = Self.owed(.held, heldUntil: t0 + 600, run: t0 - 9999)
        #expect(hold.telling(since: [gone], run: run("PENDING_PLUG_IN"), now: t0 + 601)
            == .wait(t0 + 601 + AccountOutage.ownAlertCheck))
        #expect(hold.telling(since: [gone], run: run("PENDING_PLUG_IN"), now: t0 + 600 + within) == .tell(Self.back(Self.held)))
    }

    /// A retry due while Apple is still taking the run's own alert waits for its answer.
    @Test func aRetryWaitsWhileTheRunsAlertIsBeingSent() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h, failing: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[Self.a]), first = Self.told(back).count
        account.apns.forgetReplies()
        let at = h.clock.now() + 3600
        account.runtime.journal.log(Self.reading("NOT_QUEUED").with { $0.t = at - 20 })
        try await account.runtime.endRun()
        let answered = await account.runtime.placeLossTold(at: at)
        await account.runtime.tellOutageIfOwed(at: at + 1)
        await account.runtime.pushes.drain()
        #expect(Self.told(back).count == first)
        await answered(false)
        await account.runtime.tellOutageIfOwed(at: at + AccountOutage.ownAlertAnswer)
        await account.runtime.pushes.drain()
        #expect(Array(Self.told(back).dropFirst(first)) == [Self.line], "refused: still told")
    }

    /// The run's first empty reading, 20 s before its second: the retry due between them waits, and is no try.
    @Test func aRetryWaitsForTheRunsSecondReading() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h, failing: true)
        await D.stop(back, task, clean: true)
        let account = try #require(back.accounts[Self.a]), first = Self.told(back).count
        account.apns.forgetReplies()
        let at = h.clock.now() + 3600, tries = await account.runtime.outageTries
        account.runtime.journal.log(Self.reading("NOT_QUEUED").with { $0.t = at - 10 })
        await account.runtime.tellOutageIfOwed(at: at)
        #expect(await account.runtime.outageTries == tries)
        try await account.runtime.endRun() // Silently.
        for (seconds, words) in [(AccountOutage.ownAlertCheck - 1, []), (AccountOutage.ownAlertCheck, [Self.line])] {
            await account.runtime.tellOutageIfOwed(at: at + seconds)
            await account.runtime.pushes.drain()
            #expect(Array(Self.told(back).dropFirst(first)) == words, "\(seconds) s on")
        }
    }

    @Test func aSessionWithNoEntryIsStillCharging() async throws {
        let now = try await Self.retried(Before(run: "CHARGING"), reading: Self.reading("NOT_QUEUED", charging: true))
        #expect(now.told == [Self.plain])
    }

    @Test func aNewRunOrNoneCancelsIt() async throws {
        let held = Self.reading("PENDING_PLUG_IN")
        let new = try await Self.retried(Before(run: "WAITING"), reading: held) { old in
            old.map { RunRecord(run: $0.run, startedAt: $0.startedAt + 4 * 3600, source: $0.source, device: $0.device,
                                deviceId: $0.deviceId, track: $0.track) }
        }
        #expect(new.told.isEmpty && new.cancelled == ["a new run has started"] && !new.owed)
        let ended = try await Self.retried(Before(run: "WAITING"), reading: nil) { _ in nil }
        #expect(ended.told.isEmpty && ended.cancelled == ["the run has ended"])
    }

    /// The brain's own reading, and a restart after it: the claim does not come back.
    @Test func aRestartKeepsWhatWasReadSince() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (first, one) = try await Self.started(h, failing: true)
        await D.stop(first, one, clean: false)
        first.accounts[Self.a]?.runtime.journal.log(Self.reading("WAITING").with { $0.t = h.clock.now() + 5 })
        await first.accounts[Self.a]?.runtime.journal.flush()
        h.clock.advance(20)
        let (second, two) = try await Self.started(first)
        await D.stop(second, two, clean: true)
        #expect(Self.told(second) == [Self.plain])
    }

    /// The first outage not told yet: the second is told by its own saved state and its own length.
    @Test(arguments: [("NOT_QUEUED", [String]()), ("WAITING", ["Hearth was offline 1 h; your place in line may be gone"])])
    func aSecondOutageIsToldOnItsOwn(state: String, words: [String]) async throws {
        let h = try await Self.stopped([Self.a: Before(state: "CHARGING", charging: true)])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let (first, one) = try await Self.started(h, failing: true)
        await D.stop(first, one, clean: false)
        #expect(FileManager.default.fileExists(atPath: Self.outageFile(first, Self.a)))
        first.accounts[Self.a]?.runtime.journal.log(Self.reading(state).with { $0.t = h.clock.now() })
        await first.accounts[Self.a]?.runtime.journal.flush()
        h.clock.advance(3600)
        let (second, two) = try await Self.started(first)
        await D.stop(second, two, clean: true)
        #expect(Self.told(second) == words)
        #expect(!FileManager.default.fileExists(atPath: Self.outageFile(second, Self.a)))
    }

    /// A start that was cut off before its first heartbeat left lines of its own: the outage is still
    /// measured from the last sign of the brain before that start.
    @Test(arguments: [JournalEntry.Kind.request, .registration, .sessionEnded, .error])
    func aCutOffStartsLinesDoNotShortenTheOutage(kind: JournalEntry.Kind) async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        let journal = try #require(h.accounts[Self.a]).runtime.journal
        h.clock.advance(3 * 3600)
        for index in 0..<150 { journal.log(JournalEntry(t: h.clock.now() + Double(index) / 100, kind: kind)) }
        await journal.flush()
        h.clock.advance(20)
        let (back, task) = try await Self.started(h)
        await D.stop(back, task, clean: true)
        #expect(Self.told(back) == [Self.line])
        #expect(await D.downtimes(back).map(\.note) == ["Back after 3 h off (unclean stop)"])
    }

    /// This start is cut off before the outage is saved: no line of its own may shorten the outage for the next.
    @Test func aStartCutOffBeforeItsFirstHeartbeatHidesNothing() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        let account = try #require(h.accounts[Self.a])
        h.clock.advance(3 * 3600)
        let journal = account.runtime.journal
        let seen = LinesAtMeasure()
        let back = try await h.restarted()
        let runtime = try #require(back.accounts[Self.a]).runtime
        await runtime.uptime?.beforeMeasuring {
            await runtime.journal.flush()
            await seen.set(await journal.entries(onDayOf: h.clock.now()).filter { $0.t >= h.clock.now() }.map(\.kind))
        }
        await runtime.tick()
        await runtime.pushes.drain()
        #expect(await seen.kinds == [], "nothing journaled before the outage is saved")
        #expect(Self.told(back) == [Self.line])
    }

    /// A location search needs no clock and no sign-in, so a start cut off before its first heartbeat may
    /// have made one: it is no sign that the brain ran before (QA-203).
    @Test func aLocationSearchBeforeTheClockIsRightDoesNotShortenTheOutage() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        h.clock.advance(3 * 3600)
        let first = try await h.restarted()
        let cut = try #require(first.accounts[Self.a])
        cut.sync.isSynced = false
        _ = await cut.runtime.discoverLocations(lat: 47.6, lon: -122.3)
        await cut.runtime.journal.flush()
        #expect(await cut.runtime.journal.entries(onDayOf: h.clock.now()).contains { $0.kind == .cpCall }, "it was made")
        h.clock.advance(20)
        let (back, task) = try await Self.started(first)
        await D.stop(back, task, clean: true)
        #expect(Self.told(back) == [Self.line])
        #expect(await D.downtimes(back).map(\.note) == ["Back after 3 h off (unclean stop)"])
    }

    actor LinesAtMeasure {
        private(set) var kinds: [JournalEntry.Kind]?
        func set(_ kinds: [JournalEntry.Kind]) { self.kinds = kinds }
    }

    // MARK: - Heartbeats that were not written

    /// uptime.json could not be written for three hours while the brain ran (its journal went on), then
    /// a quick restart: no outage.
    /// `after`: lines written after its last call, more of them than one page of the journal.
    @Test(arguments: [0, 150]) func heartbeatsThatFailedAreNoOutage(after: Int) async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        let account = try #require(h.accounts[Self.a])
        account.runtime.journal.log(JournalEntry(t: h.clock.now() + 3 * 3600 - 40, kind: .cpCall))
        for index in 0..<after {
            account.runtime.journal.log(JournalEntry(t: h.clock.now() + 3 * 3600 - 39 + Double(index) / 100, kind: .request))
        }
        await account.runtime.journal.flush()
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h)
        await D.stop(back, task, clean: true)
        #expect(Self.told(back).isEmpty)
        #expect(await D.downtimes(back).map(\.note) == ["Back after 40 s off (unknown stop)"])
    }

    /// A backup keeps the journals and leaves the heartbeat out: the time since it was made is no outage.
    @Test func aRestoredBackupIsNoOutage() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        try FileManager.default.removeItem(at: h.root.appendingPathComponent(BrainUptime.fileName))
        h.clock.advance(2 * 86_400)
        let back = try await h.restarted()
        let task = try await D.running(back)
        await D.stop(back, task, clean: true)
        #expect(Self.told(back).isEmpty)
        #expect(await D.downtimes(back).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: Self.outageFile(back, Self.a)))
    }

    /// The outage could not be saved: it is told all the same.
    @Test func anOutageThatCouldNotBeSavedIsStillTold() async throws {
        let h = try await Self.stopped([Self.a: Before(run: "WAITING")])
        defer { h.cleanup() }
        try FileManager.default.createDirectory(atPath: Self.outageFile(h, Self.a), withIntermediateDirectories: false)
        h.clock.advance(3 * 3600)
        let (back, task) = try await Self.started(h)
        await D.stop(back, task, clean: true)
        #expect(Self.told(back) == [Self.line])
        #expect(back.logs.lines.contains { $0.contains("outage.json could not be saved") })
    }
}
