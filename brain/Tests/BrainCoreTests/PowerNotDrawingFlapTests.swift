import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// F-66's pushes (QA-76, #279 review): "Not drawing power" is one visible state. Entering it and
/// leaving it are each ONE priority-10 Live Activity update and ONE widget push (after a real
/// slowdown, the stop's end of "slowed" is one more: 0 kW is never slowed). A car topping up
/// for a few minutes while it holds the charger never flaps it: it is left only after the read's
/// own power has been above 0 for `PowerRules.drawingAgainFor`.
///
/// The scenarios use only harness calls 0.3.40 has, so the same file, run on 0.3.40, gives that
/// version's counts for the same series (each scenario prints `FLAP|` lines).
@Suite(.serialized) struct PowerNotDrawingFlapTests {
    static let device = PushFixtures.device(activities: [PushFixtures.activity], widget: PushFixtures.widget)

    /// The session ChargePoint reports: its power by minute since it began, its energy so far and
    /// its own power series (`update_data`, one sample per read), as a session detail.
    final class Session: @unchecked Sendable {
        private let lock = NSLock()
        private var samples: [(at: Date, kw: Double)] = []
        private var energy = 0.0
        let start: Date
        let power: @Sendable (Double) -> Double

        init(start: Date, power: @escaping @Sendable (Double) -> Double) {
            self.start = start
            self.power = power
        }

        func detail(at now: Date) -> String {
            lock.withLock {
                let kw = power(now.timeIntervalSince(start) / 60)
                if let last = samples.last { energy += last.kw * now.timeIntervalSince(last.at) / 3600 }
                samples.append((now, kw))
                let series = samples.map {
                    #"{"timestamp":\#(Int64($0.at.timeIntervalSince1970 * 1000)),"power_kw":\#($0.kw)}"#
                }
                return #"{"charging_status":{"session_id":\#(PowerTrackTests.sessionId),"power_kw":\#(kw),"#
                    + #""energy_kwh":\#((energy * 1000).rounded() / 1000),"#
                    + #""session_time":\#(Int64(now.timeIntervalSince(start) * 1000)),"#
                    + #""stop_charge_supported":true,"enable_stop_charging":true,"device_name":"MG - 29 P3","#
                    + #""update_data":[\#(series.joined(separator: ","))]}}"#
            }
        }
    }

    struct Sent: CustomStringConvertible {
        let minute: Double
        let kind: String
        var description: String { String(format: "%.1f:%@", minute, kind) }
    }

    /// Charging on Auto with a phone that has a Live Activity and a widget; the session's power
    /// follows `power`. Pushes are taken every minute.
    static func charging(_ power: @escaping @Sendable (Double) -> Double,
                         directorySync: OwnerOnlyFile.DirectorySync? = nil) async throws
        -> (RuntimeHarness, Session) {
        let h = try await RuntimeHarness.auto(directorySync: directorySync)
        try await h.setUpPushes([Self.device])
        await AvoidSharedTests.readShared(h, shared: [])
        h.stub.setDefault(.snoozeDetail, .http(200, body: AvoidSharedTests.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: AvoidSharedTests.shared)))
        await h.runFor(31)
        let session = Session(start: h.clock.now(), power: power)
        h.stub.respond(.chargingDetail) { [clock = h.clock] _ in .http(200, body: session.detail(at: clock.now())) }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        _ = await h.pushesSent()
        return (h, session)
    }

    /// Runs until `minutes` into the session: each priority-10 Live Activity update ("la10") and
    /// each widget push ("widget"), by minute.
    static func run(_ h: RuntimeHarness, _ session: Session, until minutes: Double, taken: inout Int)
        async -> [Sent] {
        var out: [Sent] = []
        while h.clock.now().timeIntervalSince(session.start) < minutes * 60 {
            await h.runFor(60)
            let all = await h.pushesSent()
            let minute = h.clock.now().timeIntervalSince(session.start) / 60
            for push in all.dropFirst(taken) {
                if push.token == PushFixtures.activity, push.event == "update", push.priority == "10" {
                    out.append(Sent(minute: minute, kind: "la10"))
                }
                if push.token == PushFixtures.widget { out.append(Sent(minute: minute, kind: "widget")) }
            }
            taken = all.count
        }
        return out
    }

    static func count(_ sent: [Sent], _ kind: String, from: Double, to: Double) -> Int {
        sent.filter { $0.kind == kind && $0.minute >= from && $0.minute < to }.count
    }

    static func report(_ name: String, _ sent: [Sent], _ segments: [(String, Double, Double)]) {
        for (label, from, to) in segments {
            print("FLAP|\(name)|\(label)|la10=\(count(sent, "la10", from: from, to: to))"
                + "|widget=\(count(sent, "widget", from: from, to: to))")
        }
    }

    // MARK: - The series

    /// 6.6 kW, a slowdown to 3.3 kW at 20 min (told), a stop at 30 min, then 6.6 kW again at 60.
    static let slowedStopResume: @Sendable (Double) -> Double = { m in
        m < 20 ? 6.6 : m < 30 ? 3.3 : m < 60 ? 0 : 6.6
    }

    /// The same with no slowdown: 6.6 kW, a stop at 30 min, 6.6 kW again at 60.
    static let stopResume: @Sendable (Double) -> Double = { m in m < 30 ? 6.6 : m < 60 ? 0 : 6.6 }

    /// A slowdown, a stop at 30 min, then a 2.5 min top-up at 1 kW every 15 min for 3 h.
    static let topUps: @Sendable (Double) -> Double = { m in
        if m < 20 { return 6.6 }
        if m < 30 { return 3.3 }
        let into = (m - 30).truncatingRemainder(dividingBy: 15)
        return m >= 45 && into < 2.5 ? 1.0 : 0
    }

    // MARK: - The pins

    /// After a real slowdown, a stop is first "Charging · 0 kW" (0 kW is never slowed, F-66 ruling
    /// M4: the slowdown's end is one visible change), then "Not drawing power" at 5 min: two.
    @Test func aStopAfterASlowdownIsTwoUpdatesThenOneBack() async throws {
        let (h, session) = try await Self.charging(Self.slowedStopResume)
        defer { h.cleanup() }
        var taken = 0
        let sent = await Self.run(h, session, until: 80, taken: &taken)
        Self.report("slowedStopResume", sent, [("stop", 30, 60), ("resume", 60, 81)])
        #expect(Self.count(sent, "la10", from: 30, to: 60) == 2, "\(sent)")
        #expect(Self.count(sent, "widget", from: 30, to: 60) == 2, "\(sent)")
        #expect(Self.count(sent, "la10", from: 60, to: 81) == 1, "\(sent)")
        #expect(Self.count(sent, "widget", from: 60, to: 81) == 1, "\(sent)")
        #expect(h.logs.lines.filter { $0.contains("Not drawing power: 0 kW since") }.count == 1)
        #expect(h.logs.lines.filter { $0.contains("Drawing power again") }.count == 1)
    }

    @Test func aStopWithNoSlowdownStillReachesTheWidgetOnceEachWay() async throws {
        let (h, session) = try await Self.charging(Self.stopResume)
        defer { h.cleanup() }
        var taken = 0
        let sent = await Self.run(h, session, until: 80, taken: &taken)
        Self.report("stopResume", sent, [("stop", 30, 60), ("resume", 60, 81)])
        #expect(Self.count(sent, "la10", from: 30, to: 60) == 1, "\(sent)")
        #expect(Self.count(sent, "widget", from: 30, to: 60) == 1, "\(sent)")
        #expect(Self.count(sent, "la10", from: 60, to: 81) == 1, "\(sent)")
        #expect(Self.count(sent, "widget", from: 60, to: 81) == 1, "\(sent)")
    }

    @Test func topUpsWhileHoldingTheChargerNeverFlapIt() async throws {
        let (h, session) = try await Self.charging(Self.topUps)
        defer { h.cleanup() }
        var taken = 0
        let sent = await Self.run(h, session, until: 210, taken: &taken)
        Self.report("topUps", sent, [("stopAndTopUps", 30, 211)])
        // The stop after the slowdown (its end, then not drawing): never a top-up.
        #expect(Self.count(sent, "la10", from: 30, to: 211) == 2, "only the stop: \(sent)")
        #expect(Self.count(sent, "widget", from: 30, to: 211) == 2, "only the stop: \(sent)")
        #expect(!h.logs.lines.contains { $0.contains("Drawing power again") }, "a top-up is not drawing again")
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote?.text.hasPrefix("Not drawing power") == true)
    }

    /// M4: after a real slowdown a stop reads "Charging · 0 kW", never "Charging slowed to 0 kW".
    @Test func aStopAfterASlowdownIsNeverSlowedToZero() async throws {
        let (h, session) = try await Self.charging(Self.slowedStopResume)
        defer { h.cleanup() }
        var taken = 0
        _ = await Self.run(h, session, until: 29, taken: &taken)
        let slowed = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(slowed.display.portNote?.text.hasPrefix("Charging slowed to 3.3 kW") == true)
        _ = await Self.run(h, session, until: 33, taken: &taken)
        let stopped = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(stopped.display.portNote?.text.hasPrefix("Charging · 0 kW · move") == true,
                "\(String(describing: stopped.display.portNote))")
        #expect(stopped.chargingPower?.slowed == false && stopped.display.portNote?.slowed == false)
        _ = await Self.run(h, session, until: 37, taken: &taken)
        let notDrawing = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(notDrawing.display.portNote?.text.hasPrefix("Not drawing power") == true)
    }

    @Test func aRestartMidWindowRebuildsItFromTheSeries() async throws {
        let (h, session) = try await Self.charging(Self.stopResume)
        defer { h.cleanup() }
        var taken = 0
        _ = await Self.run(h, session, until: 40, taken: &taken)
        let before = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(before.display.portNote?.text.hasPrefix("Not drawing power") == true)
        let restarted = try await h.restarted()
        var after = 0
        let sent = await Self.run(restarted, session, until: 50, taken: &after)
        let view = try #require(await restarted.runtime.phoneView(at: restarted.clock.now()))
        #expect(view.display.portNote?.text.hasPrefix("Not drawing power") == true,
                "the session's own series says it stopped at 30 min: \(String(describing: view.display.portNote))")
        #expect(!restarted.logs.lines.contains { $0.contains("Drawing power again") })
        #expect(Self.count(sent, "widget", from: 41, to: 51) <= 1, "\(sent)")
    }
}
