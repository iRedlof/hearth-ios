import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-84: the parity fixtures carry the brain's REAL pushes. A phone run is driven end to end
/// (`BrainRunPushTests.phoneRun`), and at each stage the Live Activity content the brain actually
/// sent to APNs (`content-state`, its real key origin included) is kept beside the snapshot the
/// phone reads at that moment (`SnapshotJSON`: the phone view, the target, the capabilities).
/// HearthKit's `CpCardParityTests` reads the snapshot through the phone's own brain read and must
/// build exactly the pushed content, origin and all, never an origin set on both sides.
/// `BRAIN_WRITE_PHONE_PUSH=1` rewrites them.
@Suite struct BrainPhonePushParityTests {
    /// Each stage's ChargePoint reply, after the run's own in-line start.
    static func stages(_ now: Date) -> [(String, [(StubChargePoint.Kind, String)])] {
        [("in-line", []),
         ("offer", [(.userStatus, StubAutoBodies.offer(now: now, secondsLeft: 900))]),
         ("charging", [(.userStatus, BrainLiveReadsTests.chargingInLine),
                       (.chargingDetail, BrainLiveReadsTests.detail(kwh: 2.5, kw: 6.6))])]
    }

    /// The snapshot as the fixture keeps it: what the phone reads for its Live Activity content,
    /// with the run's request rows (fresh ids each run) left out.
    static func kept(_ snapshot: [String: Any]) -> [String: Any] {
        var kept = snapshot
        kept["requests"] = []
        return kept
    }

    @Test func theBrainsRealPushesAndSnapshotsAreTheParityFixtures() async throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-push")
        let write = ProcessInfo.processInfo.environment["BRAIN_WRITE_PHONE_PUSH"] == "1"
        if write { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        var origins: Set<String> = []
        for (name, replies) in Self.stages(h.clock.now()) {
            for (endpoint, body) in replies { h.stub.setDefault(endpoint, .http(200, body: body)) }
            // The snapshot is taken the second the push goes out: the brain pushes a state once, and
            // a later read that only moves its "Checked" time is not pushed again (by design).
            // The run's own start pushed in line already (the join); each later stage waits for its push.
            let before = await BrainLiveReadsTests.liveUpdates(h).count
            let waits = !replies.isEmpty || before == 0
            if waits {
                for _ in 0..<60 where await BrainLiveReadsTests.liveUpdates(h).count == before { await h.runFor(1) }
            }
            let push = try #require(await BrainLiveReadsTests.liveUpdates(h).last, "\(name): pushed")
            let after = await BrainLiveReadsTests.liveUpdates(h).count
            #expect(after == before + (waits ? 1 : 0), "\(name): its one push (\(before) → \(after))")
            let live = try #require(push.aps["content-state"] as? [String: Any], "\(name)")
            let snapshot = Self.kept(try await PhoneStub.snapshotObject(h))
            let pair: [String: Any] = ["scope": PushFixtures.scope, "snapshot": snapshot, "live": live]
            origins.insert(live["origin"] as? String ?? "")
            let url = folder.appendingPathComponent("\(name).json")
            if write {
                try JSONSerialization.data(withJSONObject: pair, options: [.prettyPrinted, .sortedKeys]).write(to: url)
            } else {
                let committed = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                                             "\(name)")
                // Its times too: they are worded in the account's zone, not this machine's (QA-90).
                #expect(NSDictionary(dictionary: committed) == NSDictionary(dictionary: pair),
                        "\(name): the committed fixture is the brain's real push")
            }
        }
        #expect(origins.contains { !$0.isEmpty }, "a real push carries a real origin: \(origins)")
    }
}
