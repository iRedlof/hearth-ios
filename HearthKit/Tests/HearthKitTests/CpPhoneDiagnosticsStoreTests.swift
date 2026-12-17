import Foundation
import Testing
@testable import HearthKit

/// The phone's diagnostics ring (brain 0.3.26) in the App Group, shared by the app and the widget
/// extension: at most 500 entries, oldest dropped, safe across processes; and its upload, which
/// deletes entries only after a 2xx, never sends another account's, and never spins.
@Suite struct CpPhoneDiagnosticsStoreTests {
    static let scope = "scope-home|acc_FAKE0001"
    static let t0 = Date(timeIntervalSince1970: 1_796_749_200)

    static func store() throws -> (CpPhoneDiagnosticsStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (CpPhoneDiagnosticsStore(directory: dir), dir)
    }

    static func entry(_ name: String = "join", at t: Date = t0, message: String? = nil) -> CpPhoneDiagnostic {
        CpPhoneDiagnostic(t: t, kind: .intent, name: name, surface: "widget", outcome: "done", message: message, ms: 900)
    }

    /// A brain stand-in: the replies in order (the last repeats), and every body it was sent.
    final class Brain: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [HaBrainDiagnosticsReply]
        private(set) var bodies: [Data] = []
        var hold: (@Sendable () async -> Void)?

        init(_ replies: [HaBrainDiagnosticsReply]) { self.replies = replies }

        func send(_ body: Data) async throws -> HaBrainDiagnosticsReply {
            lock.withLock { bodies.append(body) }
            await hold?()
            return lock.withLock { replies.count > 1 ? replies.removeFirst() : replies[0] }
        }

        var sentEntries: [CpPhoneDiagnostic] {
            lock.withLock { bodies }.flatMap { (try? CpPhoneDiagnosticBatch.decode($0))?.compactMap { $0 } ?? [] }
        }
        var calls: Int { lock.withLock { bodies.count } }
    }

    static func run(_ store: CpPhoneDiagnosticsStore, _ brain: Brain, _ trigger: CpPhoneDiagnosticsTrigger = .foreground,
                    scope: String? = scope, at now: Date = t0) async -> CpPhoneDiagnosticsUploadResult {
        await CpPhoneDiagnosticsUploader(store: store).run(trigger: trigger, scope: scope, now: { now }) {
            try await brain.send($0)
        }
    }

    // MARK: - The ring

    @Test func aBurstOfAThousandKeepsTheNewestFiveHundred() throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<1000 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        let kept = store.kept()
        #expect(kept.count == CpPhoneDiagnosticsStore.capacity)
        #expect(kept.first?.entry.name == "n500" && kept.last?.entry.name == "n999", "the oldest are dropped")
        #expect(try Data(contentsOf: dir.appendingPathComponent(CpPhoneDiagnosticsStore.name + ".json")).count
            <= CpPhoneDiagnosticsStore.maximumBytes)
    }

    @Test func twoProcessesWritingAtOnceLoseNothingAndStayBounded() throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = CpPhoneDiagnosticsStore(directory: dir) // the widget extension's own instance
        DispatchQueue.concurrentPerform(iterations: 400) { index in
            (index % 2 == 0 ? store : other).record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0)
        }
        let kept = store.kept()
        #expect(kept.count == 400, "every write is kept, none overwritten")
        #expect(Set(kept.map(\.seq)).count == 400)
        DispatchQueue.concurrentPerform(iterations: 600) { index in
            (index % 2 == 0 ? store : other).record(Self.entry("m\(index)"), scope: Self.scope, now: Self.t0)
        }
        #expect(store.kept().count == CpPhoneDiagnosticsStore.capacity)
    }

    @Test func entriesAreValidatedAndScrubbedBeforeTheyAreKept() throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(Self.entry(message: "GET https://my-home.duckdns.org:8123/api failed for owner@example.com"),
                     scope: Self.scope, now: Self.t0)
        store.record(Self.entry(at: Self.t0 - 30 * 86_400), scope: Self.scope, now: Self.t0)
        let kept = store.kept()
        #expect(kept.count == 1)
        let raw = String(decoding: try Data(contentsOf: dir.appendingPathComponent(CpPhoneDiagnosticsStore.name + ".json")),
                         as: UTF8.self)
        #expect(!raw.contains("duckdns") && !raw.contains("example.com"))
    }

    // MARK: - The upload

    @Test func aForegroundUploadDrainsInBatchesAndDeletesOnlyAfterA2xx() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<450 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        let brain = Brain([.accepted(dropped: 0)])
        let result = await Self.run(store, brain)
        #expect(result == .uploaded(450))
        #expect(brain.calls == 3)
        for body in brain.bodies {
            #expect(body.count <= CpPhoneDiagnosticPolicy.maxBytesPerRequest)
            #expect(try CpPhoneDiagnosticBatch.decode(body).count <= CpPhoneDiagnosticPolicy.maxEntriesPerRequest)
        }
        #expect(brain.sentEntries.map(\.name) == (0..<450).map { "n\($0)" }, "oldest first, each once")
        #expect(store.kept().isEmpty)
    }

    @Test func aFailedUploadKeepsEverythingAndNeverSpins() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<10 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        let brain = Brain([.later])
        #expect(await Self.run(store, brain) == .failed(.later))
        #expect(brain.calls == 1, "one try per run")
        #expect(store.kept().count == 10)
        // Again at once, and from the widget: held off.
        #expect(await Self.run(store, brain, at: Self.t0 + 60) == .waiting)
        #expect(await Self.run(store, brain, .widget, at: Self.t0 + 60) == .waiting)
        #expect(brain.calls == 1)
        // After the wait, it goes again.
        _ = await Self.run(store, brain, at: Self.t0 + CpPhoneDiagnosticsUploader.retryLater + 1)
        #expect(brain.calls == 2)
    }

    @Test func aBrainTooOldIsAskedAgainOnlyTheNextDay() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(Self.entry(), scope: Self.scope, now: Self.t0)
        let brain = Brain([.tooOld])
        #expect(await Self.run(store, brain) == .failed(.tooOld))
        for hour in [1.0, 6, 23] {
            #expect(await Self.run(store, brain, at: Self.t0 + hour * 3600) == .waiting)
        }
        #expect(brain.calls == 1)
        #expect(store.kept().count == 1, "kept for the next day")
        _ = await Self.run(store, brain, at: Self.t0 + 86_400 + 1)
        #expect(brain.calls == 2)
    }

    @Test func anotherAccountsEntriesAreNeverSent() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(Self.entry("theirs"), scope: "scope-other|acc_FAKE0002", now: Self.t0)
        store.record(Self.entry("signedOut"), scope: nil, now: Self.t0)
        store.record(Self.entry("mine"), scope: Self.scope, now: Self.t0)
        let brain = Brain([.accepted(dropped: 0)])
        #expect(await Self.run(store, brain) == .uploaded(1))
        #expect(brain.sentEntries.map(\.name) == ["mine"])
        #expect(Set(store.kept().map(\.entry.name)) == ["theirs", "signedOut"])
        // Signed out: nothing is sent at all.
        #expect(await Self.run(store, brain, scope: nil, at: Self.t0 + 3600) == .nothing)
        #expect(brain.calls == 1)
    }

    @Test func theWidgetUploadsAtMostOncePerQuarterHour() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        let brain = Brain([.accepted(dropped: 0)])
        store.record(Self.entry("a"), scope: Self.scope, now: Self.t0)
        #expect(await Self.run(store, brain, .widget) == .uploaded(1))
        store.record(Self.entry("b"), scope: Self.scope, now: Self.t0)
        #expect(await Self.run(store, brain, .widget, at: Self.t0 + 600) == .tooSoon)
        #expect(await Self.run(store, brain, .widget, at: Self.t0 + CpPhoneDiagnosticsUploader.widgetInterval + 1)
            == .uploaded(1))
        #expect(brain.calls == 2)
    }

    @Test func aDayIsCappedAtOneMegabyte() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        let brain = Brain([.accepted(dropped: 0)])
        let message = String(repeating: "slow read ", count: 16)
        var sent = 0
        for round in 0..<24 {
            for index in 0..<200 {
                store.record(Self.entry("n\(index)", at: Self.t0 + Double(round), message: message), scope: Self.scope,
                             now: Self.t0 + Double(round))
            }
            _ = await Self.run(store, brain, at: Self.t0 + Double(round))
            sent = brain.bodies.reduce(0) { $0 + $1.count }
        }
        #expect(sent <= CpPhoneDiagnosticPolicy.maxBytesPerDay)
        #expect(sent > CpPhoneDiagnosticPolicy.maxBytesPerDay - CpPhoneDiagnosticPolicy.maxBytesPerRequest)
    }

    // MARK: - Review round (0.3.26)

    /// Recording is one append to the pending file: the ring itself is not rewritten per entry.
    @Test func recordingIsAnAppendNotARewrite() throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(Self.entry("first"), scope: Self.scope, now: Self.t0)
        _ = store.kept() // folds it into the ring
        let ring = dir.appendingPathComponent(CpPhoneDiagnosticsStore.name + ".json")
        let before = try Data(contentsOf: ring)
        let pending = dir.appendingPathComponent(CpPhoneDiagnosticsStore.name + "-pending.jsonl")
        for index in 0..<10 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        #expect(try Data(contentsOf: ring) == before, "the ring is untouched by a record")
        let lines = try String(contentsOf: pending, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 10)
        #expect(store.kept().map(\.entry.name) == ["first"] + (0..<10).map { "n\($0)" })
        #expect(try Data(contentsOf: pending).isEmpty, "folded into the ring")
    }

    @MainActor
    @Test func anIntentRedrawsBeforeItRecords() async {
        var order: [String] = []
        await CpPhoneDiagnosticsIntentEnd.redrawThenRecord({ order.append("redraw") }, { order.append("record") })
        #expect(order == ["redraw", "record"])
    }

    /// Each sent entry carries its seq (the brain's duplicate check).
    @Test func sentEntriesCarryTheirSeq() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<3 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        let brain = Brain([.accepted(dropped: 0)])
        _ = await Self.run(store, brain)
        #expect(brain.sentEntries.map(\.seq) == [1, 2, 3])
    }

    /// A lease that ran out was taken by another run: the first run's late settle deletes what was
    /// accepted but never frees (or overrides) the other run's lease.
    @Test func aLateSettleFreesOnlyItsOwnLease() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<3 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        let uploader = CpPhoneDiagnosticsUploader(store: store)
        guard case .ready(let first) = uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: Self.t0) else {
            Issue.record("no claim"); return
        }
        let later = Self.t0 + CpPhoneDiagnosticsUploader.lease + 1
        guard case .ready(let second) = uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: later) else {
            Issue.record("the run-out lease was not taken"); return
        }
        uploader.settle(first, .accepted(dropped: 0), at: later + 1)
        #expect(store.kept().isEmpty, "what the brain took is deleted")
        // The second run still holds its lease: another claim is busy.
        #expect(uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: later + 2).isBusy)
        uploader.settle(second, .accepted(dropped: 0), at: later + 3)
        store.record(Self.entry("next"), scope: Self.scope, now: later + 4)
        #expect(!uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: later + 4).isBusy)
    }

    /// A claim with nothing to send changes nothing on disk.
    @Test func aClaimWithNothingToSendWritesNothing() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        store.record(Self.entry(), scope: "scope-other|acc_FAKE0002", now: Self.t0)
        let uploader = CpPhoneDiagnosticsUploader(store: store)
        // The day's first claim starts the day's byte count (a change); the next ones change nothing.
        _ = uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: Self.t0)
        let ring = dir.appendingPathComponent(CpPhoneDiagnosticsStore.name + ".json")
        let modified = try FileManager.default.attributesOfItem(atPath: ring.path)[.modificationDate] as? Date
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: Self.t0 + 5)
        _ = uploader.claimBatch(trigger: .foreground, scope: Self.scope, at: Self.t0 + 9)
        let after = try FileManager.default.attributesOfItem(atPath: ring.path)[.modificationDate] as? Date
        #expect(after == modified)
    }

    @Test func twoUploadsAtOnceNeverSendTheSameEntriesTwice() async throws {
        let (store, dir) = try Self.store()
        defer { try? FileManager.default.removeItem(at: dir) }
        for index in 0..<5 { store.record(Self.entry("n\(index)"), scope: Self.scope, now: Self.t0) }
        let gate = AsyncGate()
        let brain = Brain([.accepted(dropped: 0)])
        brain.hold = { await gate.wait() }
        // The widget's one batch, held in flight.
        let first = Task { await Self.run(store, brain, .widget) }
        while brain.calls == 0 { await Task.yield() }
        // The app, meanwhile, with its own instance of the file.
        let other = CpPhoneDiagnosticsStore(directory: dir)
        #expect(await Self.run(other, brain, .foreground) == .busy)
        store.record(Self.entry("during"), scope: Self.scope, now: Self.t0)
        await gate.open()
        #expect(await first.value == .uploaded(5))
        #expect(brain.calls == 1)
        #expect(store.kept().map(\.entry.name) == ["during"], "what was recorded meanwhile is kept")
    }
}

extension CpPhoneDiagnosticsUploader.Step {
    var isBusy: Bool {
        if case .stop(.busy) = self { return true }
        return false
    }
}

/// Holds an async caller until opened.
actor AsyncGate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
