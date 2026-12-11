import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The sandbox's compiled-in limits (spec §3, `SandboxRules`), driven on a sandbox runtime with a
/// manual clock. Production keeps today's behaviour (the existing suites).
@Suite struct SandboxRulesTests {
    typealias S = PhoneStub

    /// A sandbox runtime signed in by the owner ("Sign in now") with a saved location, and a run
    /// when asked for.
    static func sandbox(_ phase: String, run: CpRun? = nil) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(stub: S.stub(try S.phase(phase)), role: .sandbox)
        await h.runtime.tick()
        await h.runtime.signInNow(requestId: UUID())
        guard case .found(let offers) = await h.runtime.discoverLocations(lat: 37.4, lon: -122.03),
              let first = offers.first else { throw PhoneTestError.noLocation }
        _ = try await h.runtime.changeSettings(SettingsChange(location: .offered(id: first.id), acceptMode: nil,
                                                              alerts: nil))
        if let run {
            try await h.runtime.saveRun(RunRecord(run: run, startedAt: h.clock.now(), source: "dashboard",
                                                  device: "dashboard"))
            await h.runtime.tick()
        }
        return h
    }

    @Test func sandboxNoIdleReads() async throws {
        let h = try await RuntimeHarness.make(stub: S.stub(try S.phase("waiting-3")), role: .sandbox)
        defer { h.cleanup() }
        await h.runFor(2 * 3600)
        #expect(h.stub.requests.isEmpty, "no background sign-in and no read without a run")
        #expect(await h.runtime.snapshot().health == .signingIn, "the sign-in waits for the owner or a run")

        await h.runtime.signInNow(requestId: UUID())
        #expect(h.stub.count(.login) == 1, "the owner's Sign in now goes")
        let calls = h.stub.requests.count
        await h.runFor(6 * 3600)
        #expect(h.stub.requests.count == calls, "signed in, still no idle read")

        // The same with production reads every 5 and 30 min.
        let production = try await RuntimeHarness.make(stub: S.stub(try S.phase("waiting-3")))
        defer { production.cleanup() }
        await production.runFor(3600)
        #expect(production.stub.count(.userStatus) >= 12)
    }

    @Test func sandboxAllowsOnDemandCheckPlugs() async throws {
        let h = try await Self.sandbox("not-queued")
        defer { h.cleanup() }
        let searched = h.stub.count(.stations)
        #expect(searched == 1, "the owner's location search went")
        let row = try await BrainPlugCheckTests.check(h)
        #expect(row.outcome == "finished")
        #expect(h.stub.count(.stations) == searched + 1, "the owner's plug check read once")
        let again = try await BrainPlugCheckTests.check(h)
        #expect(again.outcome == "finished")
        #expect(h.stub.count(.stations) == searched + 1, "within the cooldown the last counts answer")
        h.clock.advance(PlugCheckPolicy.cooldown + 1)
        _ = try await BrainPlugCheckTests.check(h)
        #expect(h.stub.count(.stations) == searched + 2)
        #expect(h.stub.count(.userStatus) == 0 && h.stub.count(.profile) == 0, "still no idle read")
    }

    @Test func sandboxRunReadsAtItsOwnCadence() async throws {
        let h = try await Self.sandbox("waiting-3", run: CpRun())
        defer { h.cleanup() }
        let before = h.stub.count(.userStatus)
        await h.runFor(600)
        let reads = h.stub.count(.userStatus) - before
        #expect((9...11).contains(reads), "one map read a minute in line (\(reads))")
        #expect(SandboxRules.runCadence.deadline == 10)
    }

    @Test func sandboxAutoExpires() async throws {
        let h = try await Self.sandbox("waiting-3", run: CpRun(armed: true))
        defer { h.cleanup() }
        await h.runFor(44 * 60)
        #expect(await h.runtime.runRecord?.run.armed == true, "Auto is still on at 44 min")
        await h.runFor(2 * 60)
        let record = try #require(await h.runtime.runRecord, "the run goes on, in line")
        #expect(!record.run.armed, "Auto turned itself off at 45 min")
        let rows = try await h.store.requests(filter: nil, limit: 20).filter { $0.command == "autoOff" }
        #expect(rows.count == 1)
        #expect(rows.first?.source == "brain")
        #expect(rows.first?.outcome == "finished" && rows.first?.note == SandboxRules.autoExpiredNote)
    }

    @Test func sandboxRunEndsAtThreeHours() async throws {
        let h = try await Self.sandbox("waiting-3", run: CpRun())
        defer { h.cleanup() }
        await h.runFor(3 * 3600 - 120)
        #expect(await h.runtime.runRecord != nil)
        await h.runFor(240)
        #expect(await h.runtime.runRecord == nil, "the run ended at its limit")
        #expect(h.logs.lines.contains { $0.contains(SandboxRules.runLimitReason) })
        let calls = h.stub.requests.count
        await h.runFor(3600)
        #expect(h.stub.requests.count == calls, "no run: no read")
    }

    @Test func productionKeepsItsLimitsUnchanged() async throws {
        #expect(SandboxRules.allowsIdleReads(.production) && !SandboxRules.allowsIdleReads(.sandbox))
        #expect(SandboxRules.allowsBackgroundSignIn(.production, runActive: false))
        #expect(!SandboxRules.allowsBackgroundSignIn(.sandbox, runActive: false))
        #expect(SandboxRules.allowsBackgroundSignIn(.sandbox, runActive: true))
        let configured = RunCadence(activeSeconds: 20, deadlineSeconds: 3)
        #expect(SandboxRules.cadence(.production, configured: configured) == configured)
        #expect(SandboxRules.cadence(.sandbox, configured: configured) == SandboxRules.runCadence)
        // The role from the environment fails safe.
        #expect(BrainRole.from(environment: [:]) == .sandbox)
    }

    @Test func notAdmittedSignInIsNotCounted() {
        var machine = SignInMachine(hasCredentials: true)
        var at = t0
        for _ in 0..<(SignInPolicy.hourlyCap + 2) {
            guard case .signInNow(let attempt) = machine.signInNow(at: at) else {
                Issue.record("a sign-in that never left must not count toward the cap")
                return
            }
            #expect(machine.notAdmitted(attempt: attempt, until: at + 30, at: at) == .signInAt(at + 30))
            _ = machine.drainPending()
            at += 31
        }
        #expect(machine.health != .capped)
    }
}
