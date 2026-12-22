import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// QA-212, its review: a phone waiting to be saved on its own account (`AccountHost.strays`) never gets back
/// tokens it has given up since, and a phone unlinked or removed while a save is under way stays gone.
@Suite struct PushTokenStrayTests {
    typealias Phones = PushTokenOneAccountTests
    static var off: [String: Any] { ["alertToken": NSNull(), "pushToStartToken": NSNull(), "activityTokens": [String]()] }
    static let stray = PushFixtures.device(PushFixtures.deviceB, start: nil, at: t0)

    /// B's phone, held by A and let go at the start, because B's file could not be written. It can be now.
    static func withAStray() async throws -> (h: HostHarness, a: RuntimeHarness, b: RuntimeHarness) {
        let (h, a, b) = try await Phones.twoAccounts()
        try await a.runtime.pushes.register(stray)
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        try await h.host.start()
        try FileManager.default.removeItem(at: blocked.deletingLastPathComponent())
        #expect(await h.host.strays.map(\.deviceId) == [PushFixtures.deviceB])
        return (h, a, b)
    }

    /// Holds a registration right before it is written, until `open`.
    actor Hold {
        private(set) var reached = false
        private var isOpen = false
        func pass() async {
            reached = true
            while !isOpen { try? await Task.sleep(nanoseconds: 2_000_000) }
        }
        func open() { isOpen = true }
        func waitUntilReached() async throws {
            for _ in 0..<1000 where !reached { try await Task.sleep(nanoseconds: 2_000_000) }
            try #require(reached)
        }
    }

    /// Runs `change` while the retry's save is held in B, then lets both end.
    static func duringTheSave(_ h: HostHarness, _ b: RuntimeHarness,
                              _ change: @escaping @Sendable () async throws -> Void) async throws {
        let hold = Hold()
        await b.runtime.pushes.setRegistrationHook { await hold.pass() }
        let retry = Task { await h.host.retryStrays() }
        try await hold.waitUntilReached()
        let changing = Task { try await change() }
        try await Task.sleep(nanoseconds: 100_000_000) // Long enough for it to end, were nothing holding it back.
        await hold.open()
        _ = await retry.value
        try await changing.value
    }

    // MARK: - Tokens given up since

    @Test func aStrayThatTurnedAlertsOffIsNotPutBack() async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        try await Phones.register(h, Phones.after, Self.off)
        #expect(await h.host.retryStrays() == 0)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [], "alerts stay off")
        #expect(await b.runtime.pushes.book.allTokens.isEmpty)
    }

    /// The token registered under another install, which then turned its alerts off.
    @Test func aStrayWhoseTokenAnotherInstallGaveUpIsNotPutBack() async throws {
        let (h, _, _) = try await Self.withAStray()
        defer { h.cleanup() }
        try await Phones.register(h, Phones.before)
        try await Phones.register(h, Phones.before, Self.off)
        #expect(await h.host.retryStrays() == 0)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [])
    }

    /// A registration that leaves its alert token out keeps the one waiting, which its account doesn't have yet.
    /// Only for the same Apple environment, as for a phone already saved: the token is no use in the other.
    @Test(arguments: [("production", true), ("sandbox", false)])
    func aRegistrationThatLeavesATokenOutKeepsTheStrays(environment: String, keeps: Bool) async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        var body = Phones.registration(Phones.after, ["environment": environment])
        body["alertToken"] = nil
        let sent = jsonBody(body)
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(Phones.after),
                                     body: sent) { #expect($0.status == .noContent, "\($0.text)") }
        }
        let kept = try #require(await b.runtime.pushes.registeredDevices().first)
        #expect(kept.alertToken == (keeps ? PushFixtures.alert : nil) && kept.pushToStartToken == PushFixtures.start)
        #expect(await h.host.strays.isEmpty)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == (keeps ? [Phones.accountB] : []))
    }

    /// Another phone's registration, and one that could not be saved, leave it waiting.
    @Test func onlyItsOwnSavedRegistrationEndsTheWait() async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        try await Phones.registerOtherPhone(h)
        #expect(await h.host.strays.count == 1, "another phone's")
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        let body = jsonBody(Phones.registration(Phones.after, Self.off))
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(Phones.after),
                                     body: body) { #expect($0.status == .internalServerError) }
        }
        #expect(await h.host.strays.count == 1, "not saved")
        try FileManager.default.removeItem(at: blocked.deletingLastPathComponent())
        #expect(await h.host.retryStrays() == 0)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [Phones.accountB])
    }

    // MARK: - Unlinked or removed

    enum Unlink: CaseIterable { case byThePhone, byInstall, byPhoneId }

    @Test(arguments: Unlink.allCases) func aPhoneUnlinkedDuringItsSaveStaysGone(_ way: Unlink) async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        let host = h.host
        try await Self.duringTheSave(h, b) {
            switch way {
            case .byThePhone: try await host.unlink(Phones.after)
            case .byInstall: try await host.unbind(Phones.accountB, install: Phones.after)
            case .byPhoneId: try await host.unlinkPhone(Phones.accountB, phoneId: testPhoneIds.id(Phones.after))
            }
        }
        #expect(await h.registry.account(forInstall: Phones.after) == nil)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [], "nothing of B reaches it any more")
        #expect(await h.host.strays.isEmpty)
    }

    @Test func aPhoneWhoseAccountIsRemovedDuringItsSaveStaysGone() async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        let host = h.host
        try await Self.duringTheSave(h, b) { try await host.remove(Phones.accountB) }
        #expect(await b.runtime.pushes.book.allTokens.isEmpty)
        #expect(await h.host.strays.isEmpty)
    }

    /// Unlinked while it waits, then linked again: only a registration of its own brings it back.
    @Test func aStrayUnlinkedWhileItWaitsIsForgotten() async throws {
        let (h, _, _) = try await Self.withAStray()
        defer { h.cleanup() }
        try await h.host.unlink(Phones.after)
        #expect(await h.host.strays.isEmpty)
        try await h.registry.bind(Phones.after, to: Phones.accountB, model: nil, appVersion: nil, haUserId: nil)
        #expect(await h.host.retryStrays() == 0)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [])
    }

    @Test func aStrayOfARemovedAccountIsForgotten() async throws {
        let (h, _, _) = try await Self.withAStray()
        defer { h.cleanup() }
        try await h.host.remove(Phones.accountB)
        #expect(await h.host.strays.isEmpty)
    }

    @Test(arguments: [true, false]) func anUnlinkThatFailsChangesNothing(_ byThePhone: Bool) async throws {
        let (h, a, _) = try await Self.withAStray()
        defer { h.cleanup() }
        try await Phones.registerOtherPhone(h)
        try await Phones.register(h, Phones.before)
        await h.registry.failUnbind(true)
        for (install, account) in [(Phones.before, Phones.accountA), (Phones.after, Phones.accountB)] {
            await #expect(throws: (any Error).self) {
                if byThePhone { try await h.host.unlink(install) } else { try await h.host.unbind(account, install: install) }
            }
        }
        #expect(await h.registry.account(forInstall: Phones.after) == Phones.accountB)
        #expect(await a.runtime.pushes.device(PushFixtures.deviceA)?.hasNoTokens == false, "it keeps its alerts")
        // The next registration isn't held up by it.
        try await Phones.registerOtherPhone(h)
    }

    /// Unlinked twice at once: the second one finds it gone, and never unlinks it from where it went next.
    @Test func aSecondUnlinkWaitingFindsItGone() async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        let host = h.host
        try await Self.duringTheSave(h, b) {
            async let first: Void = host.unbind(Phones.accountB, install: Phones.after)
            async let second: Void = host.unbind(Phones.accountB, install: Phones.after)
            var refused = 0
            do { try await first } catch { refused += error as? HostRefusal == .notBound ? 1 : 0 }
            do { try await second } catch { refused += error as? HostRefusal == .notBound ? 1 : 0 }
            #expect(refused == 1)
        }
    }

    // MARK: - A phone's own registration, once it has the turn

    /// The status `/v1/phone/push/register` gives `install`, with its tokens.
    static func ownRegistration(_ h: HostHarness, _ install: UUID) async throws -> (HTTPResponse.Status, String) {
        let body = jsonBody(Phones.registration(install))
        return try await h.test { client in
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(install),
                                     body: body) { ($0.status, $0.text) }
        }
    }

    /// Holds account A's save of another phone; `first`, then B's phone's own registration, wait behind it.
    static func registeringBehind(_ h: HostHarness, _ a: RuntimeHarness, takesATurn: Bool = true,
                                  _ first: @escaping @Sendable () async throws -> Void = {},
                                  whileWaiting: @Sendable () async throws -> Void = {}) async throws
        -> (HTTPResponse.Status, String) {
        let hold = Hold()
        await a.runtime.pushes.setRegistrationHook { await hold.pass() }
        let holding = Task { try await Phones.registerOtherPhone(h) }
        try await hold.waitUntilReached()
        let before = Task { try await first() }
        if takesATurn { try await waitInTurn(h, 1) } else { try await before.value }
        let registering = Task { try await ownRegistration(h, Phones.after) }
        try await waitInTurn(h, takesATurn ? 2 : 1)
        try await whileWaiting()
        await hold.open()
        try await holding.value
        try await before.value
        return try await registering.value
    }

    static func waitInTurn(_ h: HostHarness, _ count: Int) async throws {
        for _ in 0..<1000 where await h.host.pushRegistrations.waiting < count {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        try #require(await h.host.pushRegistrations.waiting == count)
    }

    @Test func aRegistrationBehindItsOwnUnlinkIsRefused() async throws {
        let (h, a, b) = try await Phones.twoAccounts()
        defer { h.cleanup() }
        let host = h.host
        let (status, text) = try await Self.registeringBehind(h, a) { try await host.unlink(Phones.after) }
        #expect(status == .conflict && text.contains("not-bound"), "\(status) \(text)")
        #expect(await b.runtime.pushes.book.devices.isEmpty, "the account it left never alerts it")
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [])
    }

    /// Unlinked and linked to the other account while it waited: not on the one its route reached.
    @Test func aRegistrationBehindAMoveIsRefusedToo() async throws {
        let (h, a, b) = try await Phones.twoAccounts()
        defer { h.cleanup() }
        let registry = h.registry
        let (status, text) = try await Self.registeringBehind(h, a, takesATurn: false, whileWaiting: {
            try await registry.unbind(install: Phones.after)
            try await registry.unbind(install: Phones.before)
            try await registry.bind(Phones.after, to: Phones.accountA, model: nil, appVersion: nil, haUserId: nil)
        })
        #expect(status == .conflict && text.contains("not-bound"), "\(status) \(text)")
        #expect(await b.runtime.pushes.book.devices.isEmpty)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [])
    }

    /// With nothing unlinked it registers, behind another one or not.
    @Test func aLinkedPhonesRegistrationIsAsBefore() async throws {
        let (h, a, b) = try await Phones.twoAccounts()
        defer { h.cleanup() }
        #expect(try await Self.registeringBehind(h, a) { try await Phones.register(h, Phones.before, Self.off) }.0 == .noContent)
        #expect(await b.runtime.pushes.device(PushFixtures.deviceB)?.alertToken == PushFixtures.alert)
        #expect(try await Self.ownRegistration(h, Phones.after).0 == .noContent)
    }

    /// The old route names no account, and the admin's names one: a phone linked to none registers there still.
    @Test(arguments: ["/v1/push/register", "/v1/accounts/\(Phones.accountB.rawValue)/push/register"])
    func aPhoneNeverLinkedStillRegistersWhereNoLinkIsNeeded(_ route: String) async throws {
        let (h, _, _) = try await Phones.twoAccounts()
        defer { h.cleanup() }
        let body = jsonBody(BrainPushAPITests.registration(["deviceId": Phones.otherPhone]))
        try await h.test { client in
            try await client.execute(uri: route, method: .post, headers: authorized(), body: body) {
                #expect($0.status == .noContent, "\($0.text)")
            }
        }
        #expect(await Phones.holders(h, of: PushFixtures.alert)
            == [route == "/v1/push/register" ? Phones.accountA : Phones.accountB])
    }

    // MARK: - The list of those waiting

    @Test func aPhoneAddedDuringARetrySurvivesIt() async throws {
        let (h, _, b) = try await Self.withAStray()
        defer { h.cleanup() }
        let host = h.host
        let late = PushFixtures.device(PushFixtures.deviceA, alert: PushFixtures.token("3"), start: nil, at: t0)
        try await Self.duringTheSave(h, b) { await host.addStray(late) }
        #expect(await h.host.strays == [late])
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [Phones.accountB])
    }

    /// Two installs of one phone wait: the older one, saved first, does not end the newer one's wait.
    @Test func theNewestOfTwoWaitingInstallsEndsWithTheToken() async throws {
        let (h, a, _) = try await Self.withAStray()
        defer { h.cleanup() }
        h.clock.advance(60)
        await h.host.addStray(PushFixtures.device(PushFixtures.deviceA, start: nil, at: t0 + 60))
        #expect(await h.host.retryStrays() == 0)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [Phones.accountA])
        let saved = await a.runtime.pushes.device(PushFixtures.deviceA)
        #expect(saved?.registrationTime == t0 + 60)
    }

    /// ... and the older one, which could not be saved yet, does not take the token back later.
    @Test func anOlderWaitingInstallDoesNotTakeTheTokenBack() async throws {
        let (h, a, b) = try await Self.withAStray()
        defer { h.cleanup() }
        h.clock.advance(60)
        await h.host.addStray(PushFixtures.device(PushFixtures.deviceA, start: nil, at: t0 + 60))
        let blocked = b.dir.appendingPathComponent("push-tokens.json/x", isDirectory: true)
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
        #expect(await h.host.retryStrays() == 0, "the newer install is saved: the older one is over")
        try FileManager.default.removeItem(at: blocked.deletingLastPathComponent())
        #expect(await h.host.retryStrays() == 0)
        #expect(await Phones.holders(h, of: PushFixtures.alert) == [Phones.accountA])
        #expect(await a.runtime.pushes.device(PushFixtures.deviceA) != nil)
    }
}

private extension AccountHost {
    func addStray(_ phone: PushDevice) { strays.append(phone) }
}
