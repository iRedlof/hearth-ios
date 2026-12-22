import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// QA-48 (privacy): Hearth deleted and added again under another account has a new install id but
/// the same alert token (APNs keeps a phone's), so the old account kept pushing to it. A token
/// belongs to one account: the one it registered with last. A different phone is never dropped.
@Suite struct PushTokenOneAccountTests {
    static let accountA = PhoneRoutesTests.accountA
    static let accountB = PhoneRoutesTests.accountB
    /// The phone's first install (account A) and the one after Hearth was deleted (account B).
    static let before = UUID(uuidString: PushFixtures.deviceA)!
    static let after = UUID(uuidString: PushFixtures.deviceB)!
    /// Another phone of account A, with its own tokens.
    static let otherPhone = "11111111-2222-4333-8444-555566667777"
    static let otherAlert = PushFixtures.token("7")
    static let otherWidget = PushFixtures.token("8", length: 128)

    static func registration(_ install: UUID, _ changes: [String: Any] = [:]) -> [String: Any] {
        BrainPushAPITests.registration(["deviceId": install.uuidString.lowercased()].merging(changes) { $1 })
    }

    /// The new install's tokens: the same alert token, the others new.
    static var afterTokens: [String: Any] { ["pushToStartToken": PushFixtures.token("e", length: 160),
                                             "activityTokens": [String]()] }

    static func register(_ h: HostHarness, _ install: UUID, _ changes: [String: Any] = [:]) async throws {
        let body = jsonBody(registration(install, changes))
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(install),
                                     body: body) { #expect($0.status == .noContent, "\($0.text)") }
        }
    }

    static func registerOtherPhone(_ h: HostHarness, _ changes: [String: Any] = [:]) async throws {
        let body = jsonBody(BrainPushAPITests.registration([
            "deviceId": otherPhone, "alertToken": otherAlert, "pushToStartToken": PushFixtures.token("6", length: 160),
            "activityTokens": [String](), "widgetToken": otherWidget].merging(changes) { $1 }))
        try await h.test { client in
            try await client.execute(uri: "/v1/accounts/\(accountA.rawValue)/push/register", method: .post,
                                     headers: authorized(), body: body) { #expect($0.status == .noContent, "\($0.text)") }
        }
    }

    /// Two accounts, each with a phone linked, and the APNs key set.
    static func twoAccounts() async throws -> (h: HostHarness, a: RuntimeHarness, b: RuntimeHarness) {
        let stub = PhoneStub.stub(try PhoneStub.phase("waiting-3"))
        let h = try await HostHarness.make(ids: [accountA, accountB], stubs: [accountA: stub])
        _ = try await h.linked(before, nickname: "Main")
        _ = try await h.linked(after, nickname: "Friend")
        try await h.host.saveKey(try PushFixtures.key())
        return (h, try #require(h.accounts[accountA]), try #require(h.accounts[accountB]))
    }

    static func holders(_ h: HostHarness, of token: String) async -> [AccountId] {
        var found: [AccountId] = []
        for id in [accountA, accountB] {
            if await h.accounts[id]?.runtime.pushes.book.allTokens.contains(token) == true { found.append(id) }
        }
        return found
    }

    static func registrationLines(_ h: RuntimeHarness) async -> [JournalEntry] {
        await h.runtime.journal.flush()
        return await h.runtime.journal.entries(since: t0 - 60, limit: 500).entries.filter { $0.kind == .registration }
    }

    // MARK: - The phone moves

    @Test func aPhoneAddedAgainUnderAnotherAccountHearsNothingFromTheOldOne() async throws {
        let (h, a, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        await a.runtime.tick()
        try await Self.register(h, Self.before)
        try await Self.register(h, Self.after, Self.afterTokens)
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
        let file = String(decoding: try Data(contentsOf: a.dir.appendingPathComponent("push-tokens.json")), as: UTF8.self)
        #expect(!file.contains(PushFixtures.deviceA) && !file.contains(PushFixtures.alert), "nor does A's file")

        try await a.runtime.saveRun(RunRecord(run: CpRun(armed: true), startedAt: h.clock.now(), source: "dashboard",
                                              device: "dashboard"))
        await a.runtime.pushes.enqueue(.alert(CpAlertContent(title: "T", body: "B", id: "test"), timeSensitive: true),
                                       for: PushFixtures.deviceA)
        for _ in 0..<5 {
            h.clock.advance(60)
            await a.runtime.tick()
        }
        await a.runtime.pushes.drain()
        #expect(a.apns.sent.isEmpty, "no push of A reaches the phone that is B's now")
    }

    @Test func theRunsPhoneMovingStopsTheRunsPushesToIt() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(120)
        let before = await h.pushesSent().count
        try #require(before > 0, "the run was pushing to the phone")
        let calls = h.stub.requests.count
        let moved = PushFixtures.device(PushFixtures.deviceB, start: nil)
        #expect(await h.runtime.releasePhone(to: moved))
        #expect(h.stub.requests.count == calls, "a move calls ChargePoint for nothing")
        await h.runFor(600)
        #expect(await h.pushesSent().count == before, "nothing more of the run reaches it, not even an end")
        #expect(await h.runtime.runRecord != nil, "the run goes on")
    }

    @Test func aPushWaitingToRetryIsNotSentOnceThePhoneMoved() async throws {
        let moving = Moving()
        let h = try await PushHarness.make(pause: { _ in await moving.move() })
        defer { h.cleanup() }
        try await h.center.saveKey(try PushFixtures.key())
        try await h.center.register(PushFixtures.device())
        await moving.set { _ = await h.center.release(to: PushFixtures.device(PushFixtures.deviceB)) }
        h.apns.reply(.status(503, reason: nil))
        let alert = CpAlertContent(title: "T", body: "B", id: "test")
        await h.center.enqueue(.alert(alert, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 1, "the first try only: the token is another account's by the second")
        // The phone back here: pushed to again.
        try await h.center.register(PushFixtures.device())
        await h.center.enqueue(.alert(alert, timeSensitive: true), for: PushFixtures.deviceA)
        await h.center.drain()
        #expect(h.apns.sent.count == 2)
    }

    /// The moved phone's own other tokens too: its new install registered with others.
    @Test func aRetryToAnotherTokenOfThePhoneThatMovedIsNotSent() async throws {
        let moving = Moving()
        let h = try await PushHarness.make(pause: { _ in await moving.move() })
        defer { h.cleanup() }
        try await h.center.saveKey(try PushFixtures.key())
        try await h.center.register(PushFixtures.device(widget: PushFixtures.widget))
        await moving.set {
            _ = await h.center.release(to: PushFixtures.device(PushFixtures.deviceB, start: nil, activities: []))
        }
        h.apns.reply(.status(503, reason: nil))
        await h.center.enqueueWidgets(urgent: true)
        await h.center.drain()
        #expect(h.apns.sent.map(\.token) == [PushFixtures.widget], "the first try only")
    }

    /// The phone back in the account: the run tells it everything again, as to a phone it never told.
    @Test func aPhoneThatComesBackIsToldTheRunAgain() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(120)
        let phone = try #require(await h.runtime.pushes.registeredDevices().first)
        let started = try #require(await h.runtime.runRecord?.startedAt)
        try #require(await h.runtime.pushTrack.shown != nil)
        #expect(await h.runtime.releasePhone(to: PushFixtures.device(PushFixtures.deviceB, start: nil)))
        #expect(await h.runtime.pushTrack == PushTrack(run: started), "nothing of what the gone phone was shown")
        let before = await h.pushesSent().count
        try await h.runtime.pushes.register(phone)
        await h.runFor(60)
        #expect(await h.pushesSent().dropFirst(before).contains { $0.pushType == "liveactivity" })
    }

    /// What happens while a retry waits.
    actor Moving {
        private var step: (@Sendable () async -> Void)?
        func set(_ step: @escaping @Sendable () async -> Void) { self.step = step }
        func move() async { await step?() }
    }

    // MARK: - Never another phone

    @Test func anotherPhoneOfTheOldAccountStays() async throws {
        let (h, a, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.registerOtherPhone(h)
        let kept = await a.runtime.pushes.device(Self.otherPhone)
        try await Self.register(h, Self.before)
        try await Self.register(h, Self.after, Self.afterTokens)
        #expect(await a.runtime.pushes.book.devices == [try #require(kept)], "only the phone that moved went")
        await a.runtime.pushes.enqueueWidgets(urgent: true)
        await a.runtime.pushes.drain()
        #expect(a.apns.sent.map(\.token) == [Self.otherWidget], "and it is still pushed to")
    }

    @Test func aPhoneSharingOnlyAnotherTokenLosesThatTokenOnly() async throws {
        let (h, a, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.registerOtherPhone(h, ["widgetToken": PushFixtures.widget])
        try await Self.register(h, Self.after, ["widgetToken": PushFixtures.widget])
        let other = try #require(await a.runtime.pushes.device(Self.otherPhone))
        #expect(other.widgetToken == nil)
        #expect(other.alertToken == Self.otherAlert, "a different phone by its alert token: it stays")
    }

    @Test func registeringAgainInTheSameAccountTouchesNoOther() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.register(h, Self.before)
        let different: [String: Any] = Self.afterTokens.merging(["alertToken": PushFixtures.token("f")]) { $1 }
        try await Self.register(h, Self.after, different)
        try await Self.register(h, Self.before)
        #expect(await a.runtime.pushes.book.devices.count == 1)
        #expect(await b.runtime.pushes.book.devices.count == 1)
        #expect(await Self.registrationLines(b).count == 1, "nothing journaled for B")
    }

    // MARK: - The newest registration

    @Test func movingBackGivesTheTokenBack() async throws {
        let (h, _, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.register(h, Self.before)
        try await Self.register(h, Self.after, Self.afterTokens)
        try await Self.register(h, Self.before)
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountA])
        let a = try #require(h.accounts[Self.accountA])
        await a.runtime.pushes.enqueue(.alert(CpAlertContent(title: "T", body: "B", id: "test"), timeSensitive: true),
                                       for: PushFixtures.deviceA)
        await a.runtime.pushes.drain()
        #expect(a.apns.sent.map(\.token) == [PushFixtures.alert], "A's phone again, and pushed to")
    }

    @Test func registrationsAtTheSameTimeLeaveExactlyOneAccount() async throws {
        let (h, _, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        for _ in 0..<20 {
            async let one: Void = Self.register(h, Self.before)
            async let two: Void = Self.register(h, Self.after, Self.afterTokens)
            _ = try await (one, two)
            #expect(await Self.holders(h, of: PushFixtures.alert).count == 1, "one account, never two or none")
            #expect(await h.secrets.all().contains(PushFixtures.alert), "and the token stays a secret")
        }
    }

    /// The overlap itself, held open: a second registration never begins while one is under way.
    @Test func aSecondRegistrationWaitsForTheOneUnderWay() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        let inside = Inside()
        for center in await [a.runtime.pushes, b.runtime.pushes] {
            await center.setRegistrationHook {
                await inside.enter()
                // Long enough for the other one to arrive, were nothing holding it back.
                for _ in 0..<40 {
                    if await inside.now > 1 { break }
                    try? await Task.sleep(nanoseconds: 5_000_000)
                }
                await inside.leave()
            }
        }
        async let one: Void = Self.register(h, Self.before)
        async let two: Void = Self.register(h, Self.after, Self.afterTokens)
        _ = try await (one, two)
        #expect(await inside.most == 1, "one at a time across the accounts")
        #expect(await Self.holders(h, of: PushFixtures.alert).count == 1)
    }

    actor Inside {
        private(set) var now = 0
        private(set) var most = 0
        func enter() { now += 1; most = max(most, now) }
        func leave() { now -= 1 }
    }

    // MARK: - The account a phone is linked to (#308's review)

    static func registerTheOldWay(_ h: HostHarness, _ install: UUID, _ changes: [String: Any] = [:]) async throws {
        let body = jsonBody(registration(install, changes))
        try await h.test { client in
            try await client.execute(uri: "/v1/push/register", method: .post, headers: authorized(),
                                     body: body) { #expect($0.status == .noContent, "\($0.text)") }
        }
    }

    /// B's phone registers once through `/v1/push/register`, which reaches the account bound first (A):
    /// it stays B's, with what it sent, and A never has it.
    @Test func aLinkedPhoneRegisteringTheOldWayStaysWithItsAccount() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.register(h, Self.after)
        try await Self.registerTheOldWay(h, Self.after, ["widgetToken": PushFixtures.token("9", length: 128)])
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
        #expect(await a.runtime.pushes.book.devices.isEmpty)
        #expect(await b.runtime.pushes.device(PushFixtures.deviceB)?.widgetToken == PushFixtures.token("9", length: 128))
        #expect(await Self.registrationLines(a).isEmpty)
        #expect(await Self.registrationLines(b).allSatisfy { $0.outcome == nil }, "never released")
        await b.runtime.pushes.enqueue(.alert(CpAlertContent(title: "T", body: "B", id: "test"), timeSensitive: true),
                                       for: PushFixtures.deviceB)
        await b.runtime.pushes.drain()
        #expect(b.apns.sent.map(\.token) == [PushFixtures.alert], "B still alerts it")
    }

    /// A phone linked to no account registers with the account bound first, as before.
    @Test func aPhoneNotLinkedRegistersTheOldWayWithTheFirstAccount() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.registerTheOldWay(h, try #require(UUID(uuidString: Self.otherPhone)))
        #expect(await a.runtime.pushes.device(Self.otherPhone) != nil)
        #expect(await b.runtime.pushes.book.devices.isEmpty)
    }

    /// An admin route names its account: another account's phone is refused there, and nothing moves.
    @Test func anAdminRouteNeverTakesAnotherAccountsPhone() async throws {
        let (h, a, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.register(h, Self.after)
        let body = jsonBody(Self.registration(Self.after))
        try await h.test { client in
            try await client.execute(uri: "/v1/accounts/\(Self.accountA.rawValue)/push/register", method: .post,
                                     headers: authorized(), body: body) { #expect($0.status == .conflict, "\($0.text)") }
        }
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
        #expect(await a.runtime.pushes.book.devices.isEmpty)
    }

    /// 0.3.41 left the same install in both books after an old-way registration: as the brain starts it
    /// goes to the account it is linked to, not to the newer registration.
    @Test func atTheStartAPhoneInBothBooksGoesToTheAccountItIsLinkedTo() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await b.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0))
        h.clock.advance(60)
        try await a.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, start: nil, at: h.clock.now()))
        try await h.host.start()
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
    }

    /// Its account is being removed: refused, and the account bound first never has it.
    @Test func aLinkedPhoneWhoseAccountIsBeingRemovedIsRefusedTheOldWay() async throws {
        let (h, a, _) = try await Self.twoAccounts()
        defer { h.cleanup() }
        guard case .success(let leased) = await h.host.lease(.account(Self.accountB)) else {
            Issue.record("B is there")
            return
        }
        async let removal: Void = h.host.remove(Self.accountB)
        for _ in 0..<400 {
            guard case .success(let again) = await h.host.lease(.account(Self.accountB)) else { break }
            await h.host.release(again.id)
            await Task.yield()
        }
        let body = jsonBody(Self.registration(Self.after))
        try await h.test { client in
            try await client.execute(uri: "/v1/push/register", method: .post, headers: authorized(),
                                     body: body) { #expect($0.status == .conflict, "\($0.text)") }
        }
        #expect(await a.runtime.pushes.book.devices.isEmpty)
        await h.host.release(leased.id)
        try await removal
        #expect(await a.runtime.pushes.book.devices.isEmpty)
    }

    /// Only the wrong account holds a linked phone as the brain starts: it moves, with its tokens, and is
    /// alerted by its own account at once, never again by the other.
    @Test func atTheStartAPhoneOnlyTheWrongAccountHoldsMovesToItsOwn() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        let stray = PushFixtures.device(PushFixtures.deviceB, start: nil, widget: PushFixtures.widget, at: t0)
        try await a.runtime.pushes.register(stray)
        h.clock.advance(60)
        try await h.host.start()
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
        #expect(await a.runtime.pushes.book.devices.isEmpty)
        let moved = try #require(await b.runtime.pushes.device(PushFixtures.deviceB))
        #expect(moved.tokens == stray.tokens && moved.registrationTime == t0, "as it registered, when it did")
        for runtime in [a.runtime, b.runtime] {
            await runtime.pushes.enqueue(.alert(CpAlertContent(title: "T", body: "B", id: "test"), timeSensitive: true),
                                         for: PushFixtures.deviceB)
            await runtime.pushes.drain()
        }
        #expect(a.apns.sent.isEmpty && b.apns.sent.map(\.token) == [PushFixtures.alert])
        #expect(await h.secrets.all().contains(PushFixtures.alert))
    }

    /// Its own account cannot save it: the other lets it go all the same.
    @Test func aStrayItsOwnAccountCannotTakeIsLetGo() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await a.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0))
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try await h.host.start()
        #expect(await Self.holders(h, of: PushFixtures.alert) == [])
        #expect(h.allLogs.contains { $0.contains("could not move to \(Self.accountB.rawValue)") })
        #expect(!h.allLogs.contains { $0.contains("registered with another account") }, "it did not")
        #expect(h.allLogs.contains { $0.contains("belongs to another account: \(Self.accountA.rawValue) released it") })
    }

    /// ... and it is tried again: a minute later, then less often, until it is saved (QA-212).
    @Test func aStrayThatCouldNotBeSavedIsSavedLater() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        let stray = PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0)
        try await a.runtime.pushes.register(stray)
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try await h.host.start()
        #expect(await h.host.retryStrays() == 1, "still blocked: kept for later")
        #expect(await Self.holders(h, of: PushFixtures.alert) == [])
        try FileManager.default.removeItem(at: blocked.deletingLastPathComponent())
        #expect(await h.host.retryStrays() == 0)
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
        #expect(await b.runtime.pushes.device(PushFixtures.deviceB)?.registrationTime == t0, "as it registered")
        #expect(h.allLogs.filter { $0.contains("could not move to") }.count == 1, "said once")
        #expect(StrayRetry.delay(after: 0) == 60 && StrayRetry.delay(after: 9) == 3600)
    }

    /// The brain's loop does it, with nobody asking.
    @Test func theRunningBrainRetriesAStray() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await a.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0))
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try await h.host.start()
        try FileManager.default.removeItem(at: blocked.deletingLastPathComponent())
        let loop = Task { await h.host.keepStrays() }
        for _ in 0..<400 where h.clock.sleeperCount == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        h.clock.advance(61)
        await loop.value
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountB])
    }

    /// The phone registered itself meanwhile, with a new token: the old one is not put back.
    @Test func aStrayThatRegisteredMeanwhileIsNotPutBack() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await a.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0))
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try await h.host.start()
        try FileManager.default.removeItem(at: blocked.deletingLastPathComponent())
        let fresh = PushFixtures.token("9")
        try await Self.register(h, Self.after, ["alertToken": fresh])
        #expect(await h.host.retryStrays() == 0)
        #expect(await b.runtime.pushes.device(PushFixtures.deviceB)?.alertToken == fresh)
        #expect(await Self.holders(h, of: PushFixtures.alert) == [])
    }

    @Test func aRegistrationThatCannotBeSavedMovesNothing() async throws {
        let (h, _, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.register(h, Self.before)
        // A directory where B's file goes: its write fails.
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let body = jsonBody(Self.registration(Self.after, Self.afterTokens))
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(Self.after),
                                     body: body) { #expect($0.status == .internalServerError) }
        }
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountA], "the phone still has an account")
    }

    /// Files from before this rule, or a stop between the two writes: settled as the brain starts.
    @Test func aTokenTwoAccountsHoldAtTheStartGoesToTheNewest() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await b.runtime.pushes.register(PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0))
        h.clock.advance(60)
        try await a.runtime.pushes.register(PushFixtures.device(at: h.clock.now()))
        try await h.host.start()
        #expect(await Self.holders(h, of: PushFixtures.alert) == [Self.accountA], "A registered it last")
        #expect(await h.secrets.all().contains(PushFixtures.alert))
    }

    // MARK: - What is written down

    @Test func theMoveIsJournaledWithoutAToken() async throws {
        let (h, a, b) = try await Self.twoAccounts()
        defer { h.cleanup() }
        try await Self.register(h, Self.before)
        try await Self.register(h, Self.after, Self.afterTokens)
        let line = try #require(await Self.registrationLines(a).last)
        #expect(line.outcome == "released")
        #expect(line.device == PushDevice.shortId(PushFixtures.deviceA))
        #expect(line.note == "the phone belongs to another account")
        let shown = JournalView(timeZone: losAngeles, secrets: [])
        #expect(JournalView.registrationText(line)
            == "iPhone …4f2a released · the phone belongs to another account")
        #expect(shown.tone(line) == "plain", "a move is no warning")
        #expect(await Self.registrationLines(b).last?.outcome == nil, "B's own line is as before")
        var written = h.allLogs.joined(separator: "\n")
        for account in [a, b] {
            let directory = account.runtime.journal.directory
            for file in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
                written += try String(contentsOf: directory.appendingPathComponent(file), encoding: .utf8)
            }
        }
        for token in [PushFixtures.alert, PushFixtures.start, PushFixtures.activity, PushFixtures.token("e", length: 160)] {
            #expect(!written.contains(token), "no token is printed")
        }
        for id in [PushFixtures.deviceA, PushFixtures.deviceB] { #expect(!written.contains(id), "nor an install id") }
        #expect(h.logs.lines.contains { $0.contains("released") && $0.contains(Self.accountA.rawValue) })
    }
}
