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

    /// The phone view's words formatted in the machine's zone (`cpClockString`, `TimeZone.current`,
    /// QA-90): its "Checked" time, and the TIME inside an offer's deadline line ("By 9:15 AM"; the
    /// rest of that line is compared). Everything else is zone-free and compared as it is: every
    /// other `sub` ("1 charger", "6.6 kW now"), the alert (worded in the account's own zone,
    /// `config.timeZone`, Los Angeles in the harness) and the pushed content (dates only).
    static let timeMark = "<time>"

    /// Each zone offset (15-minute steps, UTC−12 to UTC+14) in which `date` reads as `text`.
    static func zones(_ text: String, for date: Date) -> Set<Int> {
        Set(stride(from: -12 * 3600, through: 14 * 3600, by: 900).filter { offset in
            TimeZone(secondsFromGMT: offset).map { HearthTimeFormatter.shortTime(date, timeZone: $0) == text } ?? false
        })
    }

    /// The one worded time in `text` ("9:15 AM"), and `text` with it marked; nil when it has none.
    static func wordedTime(_ text: String) -> (time: String, marked: String)? {
        guard let range = text.range(of: #"\d{1,2}:\d{2} (AM|PM)"#, options: .regularExpression) else { return nil }
        return (String(text[range]), text.replacingCharacters(in: range, with: Self.timeMark))
    }

    /// The phone view's zone words, checked against the snapshot's own dates: "Checked" is its
    /// reading's time and an offer's deadline line carries the offer's deadline, both in ONE zone,
    /// whichever wrote them. An offer with a deadline must have that line. Returns the snapshot with
    /// only those times marked: the rest of each line, and every other line, compared as it is.
    static func zoneChecked(_ snapshot: [String: Any], _ name: String) throws -> [String: Any] {
        var kept = snapshot
        var phone = try #require(snapshot["phone"] as? [String: Any], "\(name): phone")
        var display = try #require(phone["display"] as? [String: Any], "\(name): display")
        let observed = try #require((phone["observedAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) },
                                    "\(name): observedAt")
        let checked = try #require(display["checkedAt"] as? String, "\(name): checkedAt")
        var zones = Self.zones(checked, for: observed)
        #expect(!zones.isEmpty, "\(name): Checked (\(checked)) is the reading's own time")
        display["checkedAt"] = Self.timeMark
        let state = phone["state"] as? [String: Any], waitlist = state?["waitlist"] as? [String: Any]
        if let offer = waitlist?["offer"] as? [String: Any], let until = (offer["untilMs"] as? NSNumber)?.doubleValue,
           until > 0 {
            let sub = try #require(display["sub"] as? String, "\(name): an offer with a deadline has its deadline line")
            let worded = try #require(Self.wordedTime(sub), "\(name): \"\(sub)\" names its deadline's time")
            zones.formIntersection(Self.zones(worded.time, for: Date(timeIntervalSince1970: until / 1000)))
            #expect(!zones.isEmpty, "\(name): \"\(sub)\" is the offer's deadline, in the same zone as Checked")
            display["sub"] = worded.marked
        }
        phone["display"] = display
        kept["phone"] = phone
        return kept
    }

    /// The comparison still sees everything but the verified times: a deadline line's words ("By"
    /// against "Move by") and any other line ("1 charger") fail it (#282 re-review).
    @Test func onlyTheVerifiedTimesAreLeftOut() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-push")
        func snapshot(_ name: String) throws -> [String: Any] {
            let pair = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("\(name).json")))
                as? [String: Any])
            return try #require(pair["snapshot"] as? [String: Any])
        }
        func changed(_ snap: [String: Any], sub: (String) -> String) throws -> [String: Any] {
            var copy = snap, phone = try #require(snap["phone"] as? [String: Any])
            var display = try #require(phone["display"] as? [String: Any])
            display["sub"] = sub(try #require(display["sub"] as? String))
            phone["display"] = display; copy["phone"] = phone
            return copy
        }
        for name in ["offer", "in-line", "charging"] {
            let snap = try snapshot(name)
            let same = NSDictionary(dictionary: try Self.zoneChecked(snap, name))
            #expect(same == NSDictionary(dictionary: try Self.zoneChecked(snap, name)), "\(name): itself")
            let reworded = try changed(snap) { name == "offer" ? $0.replacingOccurrences(of: "By ", with: "Move by ") : $0 + " more" }
            #expect(same != NSDictionary(dictionary: try Self.zoneChecked(reworded, name)), "\(name): a changed line fails")
        }
        // An offer's line with its time in another zone than its Checked fails the zone check.
        let offer = try snapshot("offer")
        let shifted = try changed(offer) { Self.wordedTime($0).map { _ in "By 5:15 PM" } ?? $0 }
        withKnownIssue("its deadline read in another zone than its Checked") {
            _ = try Self.zoneChecked(shifted, "offer-shifted")
        }
    }

    @Test func aZoneWordIsItsOwnDateInSomeZone() throws {
        let nine = try #require(ISO8601DateFormatter().date(from: "2026-12-08T09:00:00-08:00"))
        #expect(Self.zones("9:00 AM", for: nine).contains(-8 * 3600))
        #expect(Self.zones("5:00 PM", for: nine).contains(0))
        #expect(Self.zones("9:07 AM", for: nine).isEmpty, "a wrong minute is no zone's")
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
                // The phone view's "Checked" and "By" words are in the machine's zone ("9:00 AM"
                // written in Los Angeles, "5:00 PM" on CI in UTC, QA-90): each side's are checked
                // against its own dates, then left out. The live content and the alert are compared
                // as they are.
                var kept = committed, fresh = pair
                kept["snapshot"] = try Self.zoneChecked(try #require(committed["snapshot"] as? [String: Any]), name)
                fresh["snapshot"] = try Self.zoneChecked(snapshot, name)
                #expect(NSDictionary(dictionary: kept) == NSDictionary(dictionary: fresh),
                        "\(name): the committed fixture is the brain's real push")
            }
        }
        #expect(origins.contains { !$0.isEmpty }, "a real push carries a real origin: \(origins)")
    }
}
