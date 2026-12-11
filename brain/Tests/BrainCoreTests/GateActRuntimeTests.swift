import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The runtime on the real shared gate (`ChargePointGate`) in a DataDome hold: each owner command's
/// whole flow is one `GateAct`, so it gets the one try per hold step, and the boot order of /data.
@Suite struct GateActRuntimeTests {
    typealias S = PhoneStub

    /// A runtime on a real production gate, booted (signed in, read once), watch-only off, then
    /// in a DataDome hold tripped by its own next map read.
    static func held(_ phase: String) async throws -> (RuntimeHarness, ChargePointGate) {
        let clock = ManualClock(t0)
        let gate = ChargePointGate(policy: .forRole(.production), book: GateBook(), clock: clock)
        let stub = S.stub(try S.phase(phase))
        stub.confirmActions()
        stub.setDefault(.chargingDetail, .http(200, body: S.chargingDetail))
        let h = try await RuntimeHarness.make(stub: stub, admission: gate,
                                              transport: gate.transport(stub.transport, account: harnessAccount),
                                              clock: clock)
        // The gate paces calls on the manual clock: it is moved whenever the gate waits.
        try await drivingTheClock(clock) { await h.runtime.tick() }
        try await h.runtime.setWatchOnly(false)
        stub.script(.userStatus, [.http(403, body: StubBodies.dataDomeBlock)])
        clock.advance(ReadPolicy.mapEvery)
        try await drivingTheClock(clock) { await h.runtime.tick() }
        #expect(await gate.ipHold != nil, "the map read's DataDome block holds the IP")
        return (h, gate)
    }

    /// Runs `body` while advancing the manual clock whenever the gate waits on it (its pacing).
    static func drivingTheClock<T: Sendable>(_ clock: ManualClock, _ body: @escaping @Sendable () async throws -> T)
        async throws -> T {
        let work = Task { try await body() }
        let driver = Task {
            while !Task.isCancelled {
                if clock.sleeperCount > 0 { clock.advance(1) }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        defer { driver.cancel() }
        return try await withTimeout(seconds: 60) { await work.result }.get()
    }

    @Test func aStopInAHoldIsConfirmedWhenItsAckLandsAt20s() async throws {
        let (h, gate) = try await Self.held("charging")
        defer { h.cleanup() }
        let ackAt = h.clock.now() + 20
        let clock = h.clock
        h.stub.respond(.ack) { _ in clock.now() >= ackAt ? .http(200, body: "{}") : .http(404, body: "{}") }
        let row = try await Self.drivingTheClock(h.clock) { try await BrainStopTests.stop(h) }
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.startStop) == 1)
        #expect(h.stub.count(.ack) >= 2 && h.stub.count(.ack) <= 8, "paced polls, then the confirm")
        #expect(h.clock.now() < ackAt + 15)
        #expect(await gate.ipHold != nil, "still in the hold")
    }

    @Test func aPhoneAcceptThatSignsInPassesAsOneAct() async throws {
        let (h, _) = try await Self.held("accept-pending")
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        // The map host refuses the session at the preflight: the accept signs in again, inside its act.
        h.stub.script(.userStatus, [.http(401, body: "{}")])
        let command = BrainCommand(requestId: UUID(), source: .iphone, kind: .accept,
                                   target: CommandTarget(phase: "ACCEPT_PENDING"))
        #expect(try await h.runtime.acceptCommand(command))
        try await Self.drivingTheClock(h.clock) { await h.runtime.runCommand(command) }
        let row = try await h.row(command.requestId)
        #expect(row.outcome == "finished", "\(row.note)")
        #expect(h.stub.count(.login) == logins + 1, "the re-sign-in went, in the hold")
        #expect(h.stub.count(.accept) == 1, "and the accept")

        // A second act in the same hold step gets nothing through.
        let again = BrainCommand(requestId: UUID(), source: .iphone, kind: .accept,
                                 target: CommandTarget(phase: "ACCEPT_PENDING"))
        let calls = h.stub.requests.count
        #expect(try await h.runtime.acceptCommand(again))
        try await Self.drivingTheClock(h.clock) { await h.runtime.runCommand(again) }
        #expect(h.stub.requests.count == calls, "one act per account per hold step")
        #expect(try await h.row(again.requestId).outcome == "failed")
    }

    @Test func bootPreparesDataInOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brain-boot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/data-0.2.15")
        try FileManager.default.copyItem(at: fixture, to: root)
        // A 0.3 account's leftover temporary too (sessions hold cookies).
        let account = root.appendingPathComponent("accounts/acc_ENDS0009")
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data("coulomb_sess=stub".utf8).write(to: account.appendingPathComponent("session.json.tmp-\(UUID())"))

        let prepared = try await BrainBoot.prepare(dataDirectory: root, role: .production, clock: ManualClock(t0))
        #expect(prepared.swept >= 4, "the root's and the account's temporaries")
        guard case .archived = prepared.migration else {
            Issue.record("the 0.2.15 files are archived, got \(prepared.migration)")
            return
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        for gone in ["credentials.json", "session.json", "push-tokens.json"] {
            #expect(!names.contains(gone), "\(gone) is deleted")
        }
        #expect(names.contains("accounts.json") && names.contains(MasterKey.fileName))
        #expect(prepared.records == 0, "the migration creates no account")
        // The gate's book opens only after accounts.json exists.
        _ = try GateBook.load(at: root.appendingPathComponent(GateBook.fileName), now: t0)
        let again = try await BrainBoot.prepare(dataDirectory: root, role: .production, clock: ManualClock(t0))
        #expect(again.migration == .alreadyMigrated)
    }
}
