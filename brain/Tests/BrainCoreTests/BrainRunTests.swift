import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The brain's run (Phase 2 Task 5, spec §5.3): how it starts and ends, and the map read's
/// cadence while it is active.
@Suite struct BrainRunTests {
    // MARK: - Start

    @Test func joinStartsARunWithAutoOff() async throws {
        let h = try await RuntimeHarness.auto(auto: false)
        defer { h.cleanup() }
        let record = try #require(await h.runtime.runRecord)
        #expect(record.source == "dashboard")
        #expect(record.run.armed == false)
        #expect(record.run.startedAt > 0)
        #expect(FileManager.default.fileExists(atPath: h.file("run.json").path))
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.run.active && !snapshot.run.auto)
    }

    @Test func autoOnWhileInLineStartsARun() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        await h.runFor(301) // a reading in line (the boot read was not)
        let row = try await h.command(.autoOn)
        #expect(row.outcome == "finished")
        #expect(row.note == AutoNotes.on)
        #expect(await h.runtime.runRecord?.run.armed == true)
    }

    @Test func autoOnRefusesAQueueElsewhereOrNoQueue() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(301)
        #expect(try await h.command(.autoOn).note == AutoNotes.notInLine)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offerElsewhere(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(301)
        #expect(try await h.command(.autoOn).note == AutoNotes.notInLine)
        #expect(await h.runtime.runRecord == nil)
    }

    @Test func autoOnWhileWatchOnlySaysAutoWontAct() async throws {
        let h = try await RuntimeHarness.auto(auto: false)
        defer { h.cleanup() }
        try await h.runtime.setWatchOnly(true)
        let row = try await h.command(.autoOn)
        #expect(row.outcome == "finished")
        #expect(row.note == AutoNotes.onWatchOnly)
        #expect(await h.runtime.runRecord?.run.armed == true)
    }

    // MARK: - End

    @Test func leaveEndsTheRun() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.script(.userStatus, [.http(200, body: StubActionBodies.waiting), .http(200, body: StubBodies.idle)])
        #expect(try await h.command(.leave).outcome == "finished")
        #expect(await h.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
    }

    @Test func autoOffPausesInLineAndEndsWithNoPlace() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let off = try await h.command(.autoOff)
        #expect(off.note == AutoNotes.off)
        #expect(await h.runtime.runRecord?.run.armed == false, "paused: the run goes on, in line")
        #expect(try await h.command(.autoOn).note == AutoNotes.on)

        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(31)
        #expect(try await h.command(.autoOff).note == AutoNotes.offEnded)
        #expect(await h.runtime.runRecord == nil)
        #expect(try await h.command(.autoOff).note == AutoNotes.alreadyOff)
    }

    @Test func chargingFinishedEndsTheRun() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(60)
        #expect(await h.runtime.runRecord?.run.armed == false, "charging: Auto is done")
        #expect(await h.runtime.snapshot().alert?.hasPrefix("Charging — all set") == true)

        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(60)
        #expect(await h.runtime.runRecord == nil)
        #expect(h.logs.lines.contains { $0.contains("Run ended: charging finished") })
    }

    /// A run that never showed a place in line (its Join never landed) is not ended by Android's
    /// out-of-line rule (`cpTrackPhase` needs a queued phase first): the 12 h limit ends it.
    @Test func twelveHourIdleEndsRun() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(1)
        let started = try #require(await h.runtime.runRecord?.startedAt)
        #expect(await h.runtime.keepRecord(started: started) { $0.with(track: RunTrack()) })
        await h.runFor(RunPolicy.idleLimit - 600)
        #expect(await h.runtime.runRecord != nil, "not yet 12 h")

        await h.runFor(1200)
        #expect(await h.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
        #expect(h.logs.lines.contains { $0.contains("Run ended: 12 h with no waitlist") })
    }

    /// A run that was in line and is out of line on two readings in a row ends at once (Android).
    @Test func aRunOutOfLineEndsOnceTwoReadingsAgree() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(120)
        #expect(await h.runtime.runRecord == nil)
        #expect(h.logs.lines.contains { $0.contains("Run ended: out of line (removed)") })
    }

    /// A run restored at boot (perhaps from an old backup) whose first reading shows no waitlist
    /// at the saved location is ended, not resumed.
    @Test func aStaleRestoredRunEnds() async throws {
        let first = try await RuntimeHarness.auto()
        defer { first.cleanup() }
        first.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))

        let h = try await first.restarted()
        await h.runFor(5)
        #expect(await h.runtime.runRecord == nil)
        #expect(h.stub.actionRequests.filter { $0.kind != .join }.isEmpty)
        #expect(h.logs.lines.contains { $0.contains("Run ended: the restored run no longer matches ChargePoint") })
    }

    /// run.json keeps the answered offers; a file from before them reads as none.
    @Test func answeredOffersRoundTrip() throws {
        let identity = try cpOwnedObservation(statusJson: StubAutoBodies.offer(now: t0, secondsLeft: 600)).identity
        let offer = AnsweredOffer(action: "accept", identity: identity)
        let record = RunRecord(run: CpRun(startedAt: 5), startedAt: t0, source: "dashboard", device: "dashboard",
                               answered: [offer])
        let back = try JSONDecoder().decode(RunRecord.self, from: JSONEncoder().encode(record))
        #expect(back == record)
        #expect(back.hasAnswered("accept", identity))
        #expect(!back.hasAnswered("snooze", identity))
        let old = #"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"auto"}"#
        #expect(try JSONDecoder().decode(RunRecord.self, from: Data(old.utf8)).answered.isEmpty)
        let bad = #"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"auto","answered":[{"action":"join"}]}"#
        #expect(throws: (any Error).self) { try JSONDecoder().decode(RunRecord.self, from: Data(bad.utf8)) }
        // Another start is another offer; a missing start cannot be told apart.
        let later = try cpOwnedObservation(statusJson: StubAutoBodies.offer(now: t0 + 60, secondsLeft: 600)).identity
        #expect(!offer.matches("accept", later))
        let noWindow = try cpOwnedObservation(statusJson: StubAutoBodies.offerWithoutWindow).identity
        #expect(offer.matches("accept", noWindow))
    }

    // MARK: - Cadence

    @Test func cadenceTightensNearDeadline() async throws {
        let h = try await RuntimeHarness.auto(auto: false, runCadence: .production)
        defer { h.cleanup() }
        let times = CallTimes(h)
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: start, secondsLeft: 600)))

        await h.runFor(700)

        let reads = times.times(.userStatus).map { Int($0.timeIntervalSince(start)) }
        // A run: the option's 30 s in line (0.3.25, F-58, as 0.3.20); its 5 s floored to 10 s near
        // the deadline, from 2 min before it (0.3.23).
        #expect(reads.filter { $0 < 480 } == Array(stride(from: 30, through: 450, by: 30)), "30 s in line")
        #expect(reads.filter { $0 >= 480 && $0 < 600 } == Array(stride(from: 480, to: 600, by: 10)),
                "10 s from 2 min before the deadline")
        #expect(reads.filter { $0 >= 600 } == [600, 630, 660, 690], "30 s again once it passed")
    }

    /// 0.3.23: a queue with no run (seen, not owned) is read at the in-line period (60 s) once a
    /// reading shows it, never at the near-deadline rate (nothing acts on it without a run).
    @Test func noRunInLineReadsAtTheInLinePeriod() async throws {
        let h = try await RuntimeHarness.auto(run: false, runCadence: .production)
        defer { h.cleanup() }
        let times = CallTimes(h)
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: start, secondsLeft: 600)))
        await h.runFor(700)
        #expect(times.times(.userStatus).map { Int($0.timeIntervalSince(start)) } == Array(stride(from: 300, to: 700, by: 60)))
        #expect(h.stub.actionRequests.isEmpty, "seen, not owned")
    }

    @Test func runCadenceRules() {
        let cadence = RunCadence()
        #expect(cadence.active == 30 && cadence.deadline == 5)
        let now = t0
        #expect(cadence.nextMapRead(after: now, tracking: false, deadline: now + 60) == now + ReadPolicy.mapEvery)
        // A run (0.3.25, F-58): the option's 30 s, in line as at a charger; a snooze never under
        // 60 s (`inLine`); near a deadline (its last 2 min) never under 10 s (0.3.23).
        #expect(cadence.nextMapRead(after: now, tracking: true, deadline: nil) == now + 30)
        #expect(cadence.nextMapRead(after: now, tracking: true, snoozed: true, deadline: nil) == now + 60)
        #expect(cadence.nextMapRead(after: now, tracking: true, deadline: now + 130) == now + 10)
        #expect(cadence.nextMapRead(after: now, tracking: true, deadline: now + 120) == now + 10)
        #expect(cadence.nextMapRead(after: now, tracking: true, snoozed: true, deadline: now + 120) == now + 10)
        #expect(cadence.nextMapRead(after: now, tracking: true, deadline: now) == now + 30)
        #expect(RunCadence.deadlineLead == 120)
        // An option can only slow the in-line and near-deadline reads, never speed them up.
        #expect(RunCadence(activeSeconds: 20, deadlineSeconds: 3).inLine == 60)
        #expect(RunCadence(activeSeconds: 20, deadlineSeconds: 3).nearDeadline(base: 60) == 10)
        #expect(RunCadence(activeSeconds: 120, deadlineSeconds: 30).inLine == 120)
        #expect(RunCadence(activeSeconds: 120, deadlineSeconds: 30).nearDeadline(base: 120) == 30)
        #expect(SandboxRules.runCadence.inLine == 60 && SandboxRules.runCadence.nearDeadline(base: 60) == 10)
        // Clamped into the option bounds; the deadline rate is never the slower one.
        #expect(RunCadence(activeSeconds: 1, deadlineSeconds: 1) == RunCadence(activeSeconds: 5, deadlineSeconds: 2))
        #expect(RunCadence(activeSeconds: 999, deadlineSeconds: 999).active == 300)
        #expect(RunCadence(activeSeconds: 10, deadlineSeconds: 60).deadline == 10)
    }

    @Test func readRateOptions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-options-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("options.json")
        func load(_ json: String) throws -> (BrainOptions, [String]) {
            try Data(json.utf8).write(to: file)
            return BrainOptions.load(from: file, environment: [:])
        }
        let (given, none) = try load(#"{"active_read_seconds":60,"deadline_read_seconds":2}"#)
        #expect(given.runCadence == RunCadence(activeSeconds: 60, deadlineSeconds: 2))
        #expect(none.isEmpty)
        let (absent, _) = try load("{}")
        #expect(absent.runCadence == RunCadence())
        let (bad, warnings) = try load(#"{"active_read_seconds":4,"deadline_read_seconds":"5"}"#)
        #expect(bad.runCadence == RunCadence())
        #expect(warnings.count == 2)
        // 0.3.23: production's cadence, from its shipped options (30 s, 5 s), from none and from a
        // faster one, is always floored: 60 s in line, 10 s near a deadline.
        let (shipped, _) = try load(#"{"active_read_seconds":30,"deadline_read_seconds":5}"#)
        let (fast, _) = try load(#"{"active_read_seconds":5,"deadline_read_seconds":2}"#)
        for cadence in [shipped.runCadence, fast.runCadence, absent.runCadence,
                        BrainOptions.defaults(environment: [:]).runCadence] {
            #expect(cadence.floored && cadence.inLine == 60 && cadence.nearDeadline(base: cadence.inLine) == 10)
        }
    }

    /// config.yaml offers the two rates with the brain's bounds and defaults.
    @Test func addOnOffersTheReadRates() throws {
        let config = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("ha/hearth_brain/config.yaml")
        let text = try String(contentsOf: config, encoding: .utf8)
        #expect(text.contains("  active_read_seconds: 30\n"))
        #expect(text.contains("  deadline_read_seconds: 5\n"))
        #expect(text.contains(#"  active_read_seconds: "int(5,300)""#))
        #expect(text.contains(#"  deadline_read_seconds: "int(2,60)""#))
    }
}
