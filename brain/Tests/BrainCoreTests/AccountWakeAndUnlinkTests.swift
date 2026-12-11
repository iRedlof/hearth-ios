import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// Final-review fixes: the loop sleeps when no read may run, a phone that leaves an account takes
/// none of its pushes along, a phone names only itself, and a login the gate refuses is no attempt.
@Suite struct AccountWakeAndUnlinkTests {
    static let accountA = PhoneRoutesTests.accountA
    static let accountB = PhoneRoutesTests.accountB
    /// The phone's install id, as `PushFixtures.device()` names it.
    static let installX = UUID(uuidString: PushFixtures.deviceA)!

    // MARK: - The wake

    static func wake(_ h: RuntimeHarness) async -> TimeInterval {
        await h.runtime.tick().timeIntervalSince(h.clock.now())
    }

    @Test func noBusyWakeWhenReadsCannotRun() async throws {
        // The sandbox, signed in by the owner, with no run: its reads never run.
        let sandbox = try await RuntimeHarness.make(role: .sandbox)
        defer { sandbox.cleanup() }
        await sandbox.runtime.tick()
        await sandbox.runtime.signInNow(requestId: UUID())
        sandbox.clock.advance(3600)
        #expect(await Self.wake(sandbox) >= ReadPolicy.mapEvery, "sandbox, signed in, no run")

        // An account signed in, then dormant (no phone for 7 days), its reads long overdue.
        let dormant = try await RuntimeHarness.make(phoneSeenAt: t0 - DormancyPolicy.after + 600)
        defer { dormant.cleanup() }
        await dormant.runtime.tick()
        #expect(await dormant.runtime.snapshot().health == .signedIn)
        dormant.clock.advance(3600)
        #expect(await Self.wake(dormant) >= ReadPolicy.mapEvery, "dormant")

        // A paused account, its reads and a sign-in timer overdue.
        let paused = try await RuntimeHarness.make()
        defer { paused.cleanup() }
        await paused.runtime.tick()
        paused.pause.isOn = true
        paused.clock.advance(3600)
        #expect(await Self.wake(paused) >= ReadPolicy.mapEvery, "paused")
        // A paused account whose damaged signin.json hold has run out (its end is overdue).
        let held = try await RuntimeHarness.make()
        defer { held.cleanup() }
        try Data("not a sign-in state".utf8).write(to: held.file("signin.json"))
        held.pause.isOn = true
        await held.runtime.tick()
        #expect(await held.runtime.snapshot().signInHeldUntil != nil, "the damaged file holds sign-ins")
        held.clock.advance(SignInPolicy.capWindow + 600)
        #expect(await Self.wake(held) >= ReadPolicy.mapEvery, "paused, the hold's end overdue")
        for h in [sandbox, dormant, paused, held] {
            let calls = h.stub.requests.count
            await h.runFor(1800)
            #expect(h.stub.requests.count == calls)
        }
    }

    // MARK: - A phone that leaves takes no push along

    @Test func anUnlinkedPhoneGetsNothingFromItsOldAccount() async throws {
        let stub = PhoneStub.stub(try PhoneStub.phase("waiting-3"))
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB], stubs: [Self.accountA: stub])
        defer { h.cleanup() }
        _ = try await h.linked(Self.installX, nickname: "Main")
        _ = try await h.host.create(nickname: "Friend")
        let a = try #require(h.accounts[Self.accountA])
        await a.runtime.tick()
        try await h.host.saveKey(try PushFixtures.key())
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(Self.installX),
                                     body: jsonBody(BrainPushAPITests.registration())) { #expect($0.status == .noContent) }
        }
        #expect(await a.runtime.pushes.status.devices == 1)

        try await h.test { client in
            try await client.execute(uri: "/v1/phone/link", method: .delete, headers: phone(Self.installX)) {
                #expect($0.status == .noContent)
            }
            let pick = ["accountId": Self.accountB.rawValue, "deviceModel": "iPhone17,1", "appVersion": "1.4.0"]
            try await client.execute(uri: "/v1/phone/link", method: .post, headers: phone(Self.installX),
                                     body: jsonBody(pick)) { #expect($0.status == .ok) }
        }
        #expect(await a.runtime.pushes.status.devices == 0, "A forgot the phone")
        let book = String(decoding: try Data(contentsOf: a.dir.appendingPathComponent("push-tokens.json")), as: UTF8.self)
        #expect(!book.contains(PushFixtures.deviceA), "its push book no longer names it")

        // A starts a run from the dashboard and reads its waitlist: nothing goes to X.
        try await a.runtime.saveRun(RunRecord(run: CpRun(armed: true), startedAt: h.clock.now(), source: "dashboard",
                                              device: "dashboard"))
        for _ in 0..<5 {
            h.clock.advance(60)
            await a.runtime.tick()
        }
        await a.runtime.pushes.drain()
        #expect(a.apns.sent.isEmpty, "no push of A reaches the phone that left")
    }

    @Test func aPhoneThatLeavesHasItsLiveActivityEnded() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(120)
        let before = await h.pushesSent()
        #expect(before.contains { $0.token == PushFixtures.activity || $0.pushType == "liveactivity" },
                "the run's phone has its Live Activity")
        await h.runtime.forgetPhone(PushFixtures.deviceA)
        let after = await h.pushesSent()
        let ended = after.dropFirst(before.count)
        #expect(ended.contains { $0.event == "end" && $0.token == PushFixtures.activity }, "its activity ended")
        let count = after.count
        await h.runFor(600)
        let later = await h.pushesSent()
        #expect(later.count == count, "and nothing more reaches it")
        #expect(await h.runtime.runRecord != nil, "the run goes on")
    }

    @Test func phoneRoutesRefuseAnotherPhonesDeviceId() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA])
        defer { h.cleanup() }
        let other = UUID()
        _ = try await h.linked(other, nickname: "Main")
        try await h.test { client in
            // The registration names PushFixtures.deviceA, not the caller.
            try await client.execute(uri: "/v1/phone/push/register", method: .post, headers: phone(other),
                                     body: jsonBody(BrainPushAPITests.registration())) { response in
                #expect(response.status == .badRequest)
                #expect(response.text.contains("install id"))
            }
            let body: [String: Any] = ["command": "watchOnlyOn", "source": "iphone", "requestId": UUID().uuidString,
                                       "deviceId": PushFixtures.deviceA]
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(other),
                                     body: jsonBody(body)) { #expect($0.status == .badRequest) }
            let own = body.merging(["deviceId": other.uuidString.lowercased(),
                                    "requestId": UUID().uuidString]) { $1 }
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(other),
                                     body: jsonBody(own)) { #expect($0.status == .accepted) }
            // The admin's routes keep today's body.
            try await client.execute(uri: "/v1/accounts/\(Self.accountA.rawValue)/push/register", method: .post,
                                     headers: authorized(), body: jsonBody(BrainPushAPITests.registration())) {
                #expect($0.status == .noContent)
            }
        }
    }

    @Test func aLinkRegistersTheInstallOnlyOnceBound() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA])
        defer { h.cleanup() }
        let stranger = UUID()
        try await h.test { client in
            let pick = ["accountId": "acc_ZZZZ9999", "deviceModel": "iPhone17,1", "appVersion": "1.4.0"]
            try await client.execute(uri: "/v1/phone/link", method: .post, headers: phone(stranger),
                                     body: jsonBody(pick)) { #expect($0.status == .notFound) }
        }
        #expect(!(await h.secrets.all()).contains(stranger.uuidString.lowercased()), "a refused link registers nothing")
        _ = try await h.linked(stranger, nickname: "Main")
        #expect(await h.secrets.all().contains(stranger.uuidString.lowercased()))
    }

    // MARK: - A login the gate refuses after admission

    @Test func aSignInTheGateRefusesAfterAdmissionIsNotCounted() async throws {
        let stub = StubChargePoint()
        let holdEnds = t0 + 600
        let refusing: CpClient.Transport = { request in
            if request.url?.path.hasSuffix("/account/login") == true { throw GateRefusal.held(until: holdEnds) }
            return try await stub.transport(request)
        }
        let h = try await RuntimeHarness.make(stub: stub, transport: refusing)
        defer { h.cleanup() }
        for _ in 0..<(SignInPolicy.hourlyCap + 2) {
            await h.runtime.tick()
            h.clock.advance(30)
        }
        let snapshot = await h.runtime.snapshot()
        #expect(stub.count(.login) == 0)
        #expect(snapshot.signIn.loginsToday == 0, "no login was recorded")
        #expect(snapshot.health != .capped && snapshot.health != .retrying, "no attempt, no failure")
        #expect(snapshot.nextSignInAt == holdEnds, "it waits for the hold's end")
    }
}
