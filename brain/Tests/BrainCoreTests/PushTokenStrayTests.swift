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
