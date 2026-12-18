import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// `AccountHost` (spec §4): one runtime per account, removal without half-written files, every
/// call on a lane of the shared gate, and a stop that ends every account at once.
@Suite struct AccountHostTests {
    static let accountA = PhoneRoutesTests.accountA
    static let accountB = PhoneRoutesTests.accountB
    static let installA = PhoneRoutesTests.installA
    static let installB = PhoneRoutesTests.installB

    @Test func removeStopsRuntimeAndDeletes() async throws {
        let latch = Latch()
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB]) { account, base in
            { request in
                if account == Self.accountA, request.url?.path.hasSuffix("/account/login") == true { await latch.pass() }
                return try await base(request)
            }
        }
        defer { h.cleanup() }
        _ = try await h.linked(Self.installA, nickname: "Main")
        _ = try await h.linked(Self.installB, nickname: "Friend")
        let a = try #require(h.accounts[Self.accountA])
        let b = try #require(h.accounts[Self.accountB])
        for account in [a, b] { await account.runtime.tick() }
        let running = Task { await h.host.run() }

        // A's sign-in is in flight (held at ChargePoint), and a plug check waits behind it.
        latch.arm()
        let inFlight = UUID(), waiting = UUID()
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                     body: signInBody(inFlight.uuidString, source: "iphone")) {
                #expect($0.status == .accepted)
            }
            try await client.execute(uri: "/v1/phone/command", method: .post, headers: phone(Self.installA),
                                     body: signInBody(waiting.uuidString, source: "iphone")) {
                #expect($0.status == .accepted)
            }
        }
        #expect(await eventually { latch.heldCount == 1 })
        let removal = Task { try await h.host.remove(Self.accountA) }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(FileManager.default.fileExists(atPath: a.dir.path), "nothing is deleted while a call is in flight")
        try await h.test { client in
            try await client.execute(uri: "/v1/accounts/\(Self.accountA.rawValue)/snapshot", method: .get,
                                     headers: authorized()) { #expect($0.status == .notFound, "no new route reaches it") }
        }

        latch.open()
        try await withTimeout(seconds: 10) { await removal.result }.get()
        #expect(!FileManager.default.fileExists(atPath: a.dir.path), "its directory is gone")
        #expect(await a.runtime.isRetired)
        #expect(await h.gate.forgotten == [Self.accountA], "the gate forgets it")
        let logs = a.logs.lines.joined(separator: "\n")
        #expect(logs.contains("Signed in to ChargePoint"), "the call in flight finished")
        #expect(logs.contains("Dropped signIn \(waiting.uuidString.lowercased()): Account removed"))
        #expect(a.stub.count(.login) == 2, "the waiting command never ran")
        let callsAfter = a.stub.requests.count
        await a.runtime.tick()
        #expect(a.stub.requests.count == callsAfter, "a removed runtime makes no call")

        // B is untouched and still served.
        #expect(FileManager.default.fileExists(atPath: b.dir.appendingPathComponent("session.json").path))
        try await h.test { client in
            try await client.execute(uri: "/v1/phone/snapshot", method: .get, headers: phone(Self.installB)) {
                #expect($0.status == .ok)
            }
            try await client.execute(uri: "/v1/phone/snapshot", method: .get, headers: phone(Self.installA)) {
                #expect($0.status == .conflict, "the removed account's phone is not bound any more")
            }
            try await client.execute(uri: "/v1/accounts", method: .get, headers: authorized()) { response in
                let list = try dashboardDecoder().decode(AccountList.self, from: Data(response.text.utf8))
                #expect(list.accounts.map(\.id) == [Self.accountB])
            }
        }
        running.cancel()
        await running.value
    }

    @Test func everyCallCarriesALane() async throws {
        let stub = PhoneStub.stub(try PhoneStub.phase("waiting-3"))
        let gate = StubGate()
        let h = try await RuntimeHarness.make(stub: stub, admission: gate,
                                              transport: gate.transport(stub.transport, account: harnessAccount))
        defer { h.cleanup() }
        await h.runtime.tick() // boot: sign-in, map, place in line, profile (background)
        guard case .found(let offers) = await h.runtime.discoverLocations(lat: 37.4, lon: -122.03),
              let site = offers.first else { throw PhoneTestError.noLocation }
        _ = try await h.runtime.changeSettings(SettingsChange(location: .offered(id: site.id), acceptMode: nil,
                                                              alerts: nil))
        await h.runtime.signInNow(requestId: UUID())
        let plugs = BrainCommand(requestId: UUID(), source: .iphone, kind: .checkPlugs)
        #expect(try await h.runtime.acceptCommand(plugs))
        await h.runtime.runPlugCheck(plugs)
        _ = try await h.runtime.setWatchOnly(false)
        let leave = BrainCommand(requestId: UUID(), source: .dashboard, kind: .leave)
        #expect(try await h.runtime.acceptCommand(leave))
        await h.runtime.runCommand(leave)
        try await h.runtime.saveRun(RunRecord(run: CpRun(), startedAt: h.clock.now(), source: "dashboard",
                                              device: "dashboard"))
        await h.runFor(900)

        let seen = gate.sightings
        #expect(seen.count == stub.requests.count, "every call went through the gate")
        #expect(!seen.isEmpty && seen.allSatisfy(\.explicit), "every call set its lane explicitly")
        let lanes = Dictionary(grouping: seen, by: \.lane).mapValues(\.count)
        #expect(lanes[.joinLeave] ?? 0 >= 3, "Sign in now, and leave with its preflight and re-read")
        #expect(lanes[.runRead] ?? 0 >= 5, "the run's reads")
        #expect(lanes[.background] ?? 0 >= 4, "the boot's sign-in and idle reads, the search and the plug check")
        let leaveCall = try #require(seen.first { $0.path.hasSuffix("/waitlist/leave") })
        #expect(leaveCall.lane == .joinLeave)
        #expect(seen.filter { $0.path.hasSuffix("/account/login") }.map(\.lane) == [.background, .joinLeave])
        #expect(await gate.admissions.map(\.1) == [true, false], "the boot's sign-in is background, the owner's not")
        #expect(await gate.signIns.count == 2, "each sign-in sent is counted at the gate")
        #expect(await gate.admissionLanes == [.background, .joinLeave], "the gate is asked on the sign-in's own lane")
    }

    @Test func gateRefusalHoldsSignInWithoutCounting() async throws {
        let stub = StubChargePoint()
        let gate = StubGate()
        await gate.setRefusal(t0 + 600)
        let h = try await RuntimeHarness.make(stub: stub, admission: gate,
                                              transport: gate.transport(stub.transport, account: harnessAccount))
        defer { h.cleanup() }
        await h.runFor(590)
        #expect(stub.count(.login) == 0, "no sign-in while the gate holds it")
        #expect(await gate.admissions.count >= 1)
        await gate.setRefusal(nil)
        await h.runFor(60)
        #expect(stub.count(.login) == 1, "it goes once the gate allows it")
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.health == .signedIn)
        #expect(snapshot.signIn.loginsToday == 1, "the held one was never a sign-in")
    }

    @Test func sigtermStopsEveryAccountAtOnce() async throws {
        let ids = (1...3).map { AccountId(rawValue: "acc_ENDS000\($0)")! }
        // Each account's boot read is held and cannot be interrupted, so no account can finish
        // stopping until the test lets go. "At once" is then an order, not a stopwatch (QA-46:
        // this was a 5 s wall-clock budget): every account is cancelled while all are still held.
        // A host that stopped them one by one would wait on the first and never cancel the rest.
        let reads = ids.map { _ in ReplyHold(honoursCancellation: false) }
        var stubs: [AccountId: StubChargePoint] = [:]
        for (id, read) in zip(ids, reads) {
            let stub = StubChargePoint()
            stub.hold(.userStatus, with: read)
            stubs[id] = stub
        }
        let h = try await HostHarness.make(ids: ids, stubs: stubs)
        defer { h.cleanup() }
        for (index, _) in ids.enumerated() { _ = try await h.linked(UUID(), nickname: "Account \(index)") }
        let running = Task { await h.host.run() }
        #expect(await eventually { reads.allSatisfy { $0.waitingCount == 1 } }, "each account is inside its boot read")
        // Bounds started just before the cancel: a one-by-one stop fails below, never hangs.
        let bounds = reads.map { $0.releaseAfter(ReplyHold.hangBound) }
        defer { bounds.forEach { $0.cancel() } }
        running.cancel()
        #expect(await eventually { reads.allSatisfy { $0.cancelledCount == 1 } }, "every account was cancelled")
        #expect(reads.allSatisfy { !$0.isReleased }, "all were cancelled while every one was still held")
        reads.forEach { $0.release() }
        try await withTimeout(seconds: 300) { await running.value } // a hang guard, not a budget
        #expect(h.clock.sleeperCount == 0, "no loop is left waiting")
        for account in h.accounts.all {
            #expect(account.logs.lines.contains { $0.contains("Hearth Brain loop stopped") })
        }
        await h.host.shutdown()
        #expect(await h.registry.flushes == 1, "accounts.json gets its last lastSeenAt at shutdown")
    }

    @Test func accountTemporariesAreSweptAtBoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brain-sweep-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try BrainDataDirectory.sweepAccountTemporaries(in: root) == 0, "no accounts/ yet")
        let account = root.appendingPathComponent("accounts/\(Self.accountA.rawValue)")
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        let leftover = account.appendingPathComponent("session.json.tmp-\(UUID().uuidString)")
        let kept = account.appendingPathComponent("session.json")
        try Data("coulomb_sess=stub".utf8).write(to: leftover)
        try Data("{}".utf8).write(to: kept)
        #expect(try BrainDataDirectory.sweepAccountTemporaries(in: root) == 1)
        #expect(!FileManager.default.fileExists(atPath: leftover.path), "the cookie-holding temporary is gone")
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    @Test func credentialEmailsAreUniqueAndSavesSerialized() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB], saved: nil)
        defer { h.cleanup() }
        _ = try await h.linked(Self.installA, nickname: "Main")
        _ = try await h.linked(Self.installB, nickname: "Friend")
        let save = { @Sendable (install: UUID, email: String) async throws -> Int in
            try await h.test { client in
                try await client.execute(uri: "/v1/phone/credentials", method: .post, headers: phone(install),
                                         body: jsonBody(["email": email, "password": "fake-pass-1"])) {
                    Int($0.status.code)
                }
            }
        }
        #expect(try await save(Self.installA, "shared@example.invalid") == 204)
        #expect(try await save(Self.installA, "shared@example.invalid") == 204, "its own email again is fine")
        #expect(try await save(Self.installB, "  SHARED@example.invalid ") == 409, "the same email, any case")
        #expect(try await h.accounts[Self.accountB]!.credentials.load() == nil, "nothing was saved for B")
        // Two saves of one new email at once: exactly one account gets it.
        async let first = save(Self.installA, "race@example.invalid")
        async let second = save(Self.installB, "race@example.invalid")
        #expect(try await [first, second].sorted() == [204, 409])
        let emails = try await [Self.accountA, Self.accountB].asyncMap {
            try await h.accounts[$0]!.credentials.load()?.email
        }
        #expect(emails.filter { $0 == "race@example.invalid" }.count == 1)
    }

    @Test func aFailedFileRemovalIsFinishedByARetriedDelete() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA])
        defer { h.cleanup() }
        _ = try await h.linked(Self.installA, nickname: "Main")
        await h.registry.failNextRemove()
        try await h.test { client in
            let uri = "/v1/accounts/\(Self.accountA.rawValue)"
            try await client.execute(uri: uri, method: .delete, headers: authorized()) {
                #expect($0.status == .internalServerError)
            }
            try await client.execute(uri: "\(uri)/snapshot", method: .get, headers: authorized()) {
                #expect($0.status == .notFound, "its runtime is stopped: no route reaches it")
            }
            try await client.execute(uri: uri, method: .delete, headers: authorized()) {
                #expect($0.status == .noContent, "the retry deletes it")
            }
            try await client.execute(uri: uri, method: .delete, headers: authorized()) { #expect($0.status == .notFound) }
        }
        #expect(try await h.registry.load().isEmpty)
    }

    @Test func dormantAccountMakesNoCallsUntilAPhoneCalls() async throws {
        // The phone last called almost 7 days before the start (a week of ticks would only load
        // the suite: the loop's work in between is the existing suites').
        let h = try await RuntimeHarness.make(phoneSeenAt: t0 - DormancyPolicy.after + 3600)
        defer { h.cleanup() }
        await h.runFor(1800)
        #expect(await !h.runtime.isDormant(at: h.clock.now()))
        #expect(h.stub.count(.userStatus) > 0, "it reads while a phone called within 7 days")
        await h.runFor(2 * 3600)
        let asleep = h.stub.requests.count
        #expect(await h.runtime.isDormant(at: h.clock.now()))
        #expect(await h.runtime.summaryParts().status.dormant)
        await h.runFor(12 * 3600)
        #expect(h.stub.requests.count == asleep, "no read and no sign-in while dormant")
        await h.runtime.notePhoneCall(at: h.clock.now())
        await h.runFor(60)
        #expect(h.stub.count(.userStatus) > 0 && h.stub.requests.count > asleep, "awake again")
        #expect(await !h.runtime.summaryParts().status.dormant)
    }

    @Test func eachRuntimeLogsItsAccount() async throws {
        let h = try await HostHarness.make(ids: [Self.accountA, Self.accountB])
        defer { h.cleanup() }
        _ = try await h.linked(Self.installA, nickname: "Main")
        _ = try await h.linked(Self.installB, nickname: "Friend")
        for account in h.accounts.all { await account.runtime.tick() }
        for account in h.accounts.all {
            #expect(!account.logs.lines.isEmpty)
            #expect(account.logs.lines.allSatisfy { $0.contains("[\(account.runtime.id.rawValue)] ") })
        }
    }
}

extension Array {
    func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var mapped: [T] = []
        for element in self { mapped.append(try await transform(element)) }
        return mapped
    }
}
