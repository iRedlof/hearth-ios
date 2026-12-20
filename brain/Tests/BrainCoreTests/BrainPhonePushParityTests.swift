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

    /// Every worded clock time ("9:15 AM") masked, recursively.
    static func zoneFree(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]: return dictionary.mapValues(zoneFree)
        case let array as [Any]: return array.map(zoneFree)
        case let text as String:
            return text.replacingOccurrences(of: #"\d{1,2}:\d{2} ?(AM|PM)"#, with: "<time>", options: .regularExpression)
        default: return value
        }
    }

    @Test func aWordedTimeIsMaskedWhateverTheZone() {
        #expect(Self.zoneFree("Accept by 9:15 AM · 2 snoozes left") as? String == "Accept by <time> · 2 snoozes left")
        #expect(Self.zoneFree("5:00 PM") as? String == Self.zoneFree("9:00 AM") as? String)
        #expect(Self.zoneFree("place in line") as? String == "place in line")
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
                // The card's words show clock times in the machine's zone ("Checked 9:00 AM" written
                // on a Mac in Los Angeles, "5:00 PM" on CI in UTC): compared with each time masked.
                // The pushed content carries dates, never worded times, so it is compared whole.
                let kept = try #require(Self.zoneFree(committed) as? [String: Any]), fresh = try #require(Self.zoneFree(pair) as? [String: Any])
                #expect(NSDictionary(dictionary: kept) == NSDictionary(dictionary: fresh),
                        "\(name): the committed fixture is the brain's real push")
            }
        }
        #expect(origins.contains { !$0.isEmpty }, "a real push carries a real origin: \(origins)")
    }
}
