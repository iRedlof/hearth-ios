import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// F-66 (QA-44, QA-76; 0.3.41): an open session at 0 kW for 5 min after energy was delivered reads
/// "Not drawing power · 0 kW" on every surface (the card's speed line: the snapshot, the widget and
/// the Live Activity), never "Charging · 0 kW". The 12-18 run read "0.00 kW · 23.33 kWh" for 94 min
/// as "Charging".
@Suite struct PowerNotDrawingTests {
    typealias P = PowerTrackTests

    static func samples(_ points: [(TimeInterval, Double)]) -> [PowerSample] { P.samples(points, from: t0) }

    // MARK: - The rule

    @Test func fiveMinutesAtZeroAfterDrawingIsNotDrawing() {
        let points = [(0.0, 6.6), (60, 6.6), (120, 0), (180, 0), (240, 0)]
        #expect(PowerRules.notDrawingSince(Self.samples(points), kw: 0, energyKwh: 4.5, at: t0 + 419) == nil,
                "4 min 59 s at 0 kW")
        #expect(PowerRules.notDrawingSince(Self.samples(points), kw: 0, energyKwh: 4.5, at: t0 + 420) == t0 + 120)
    }

    @Test func drawingAgainOrNeverDrawnIsNot() {
        let back = Self.samples([(0, 6.6), (60, 0), (420, 0), (480, 1.2)])
        #expect(PowerRules.notDrawingSince(back, kw: 1.2, energyKwh: 4.5, at: t0 + 480) == nil, "drawing again")
        let never = Self.samples([(0, 0), (600, 0)])
        #expect(PowerRules.notDrawingSince(never, kw: 0, energyKwh: 0, at: t0 + 600) == nil, "no energy yet")
        #expect(PowerRules.notDrawingSince(never, kw: 0, energyKwh: nil, at: t0 + 600) == nil, "none known")
        #expect(PowerRules.notDrawingSince([], kw: nil, energyKwh: 4.5, at: t0 + 600) == nil, "no power read")
    }

    @Test func energyDeliveredWithoutAPowerSeriesCounts() {
        // The series has no drawing sample (cut to its newest, or not sent): the energy says it drew.
        let flat = Self.samples([(0, 0), (300, 0)])
        #expect(PowerRules.notDrawingSince(flat, kw: 0, energyKwh: 23.33, at: t0 + 300) == t0)
    }

    @Test func underATenthOfAKilowattIsZero() {
        let trickle = Self.samples([(0, 6.6), (60, 0.04), (360, 0.04)])
        #expect(PowerRules.notDrawingSince(trickle, kw: 0.04, energyKwh: 4.5, at: t0 + 360) == t0 + 60, "shown as 0 kW")
    }

    // MARK: - The runtime

    /// A session detail at `now`, `elapsed` seconds in, at `kw` now, with the series `points`.
    static func detail(now: Date, elapsed: TimeInterval, kw: Double, kwh: Double = 23.33,
                       points: [(TimeInterval, Double)]) -> String {
        let start = now - elapsed
        let series = points.map { #"{"timestamp":\#(Int64((start + $0.0).timeIntervalSince1970 * 1000)),"power_kw":\#($0.1)}"# }
        return #"{"charging_status":{"session_id":\#(P.sessionId),"power_kw":\#(kw),"energy_kwh":\#(kwh),"#
            + #""session_time":\#(Int64(elapsed * 1000)),"stop_charge_supported":true,"enable_stop_charging":true,"#
            + #""device_name":"MG - 29 P3","update_data":[\#(series.joined(separator: ","))]}}"#
    }

    static func moveBy(_ view: BrainPhoneView) -> String {
        let clock = view.chargingPower?.moveBy.map { ActionAlerts.clockTime($0, in: losAngeles) } ?? ""
        return "move\u{00A0}by\u{00A0}" + clock.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    @Test func aSessionAtZeroForFiveMinutesReadsNotDrawingPower() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        // Drew 5.85 kW for an hour, then 0 kW for the last 6 min (the 12-18 run at 21:18).
        let points: [(TimeInterval, Double)] = stride(from: 0.0, through: 3600, by: 60).map { ($0, $0 < 3240 ? 5.85 : 0) }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 3600, kw: 0,
                                                                         points: points)))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote == CpPortNote("Not drawing power · 0 kW · \(Self.moveBy(view))", slowed: false))
        #expect(view.chargingPower?.kw == 0)
        let phone = try #require(try await AvoidSharedTests.snapshotJSON(h)["phone"] as? [String: Any])
        let display = try #require(phone["display"] as? [String: Any])
        let note = try #require(display["portNote"] as? [String: Any], "\(display.keys.sorted())")
        #expect((note["text"] as? String)?.hasPrefix("Not drawing power · 0 kW") == true)
        let said = h.logs.lines.filter { $0.contains("Not drawing power") }
        #expect(said.count == 1, "\(said)")
    }

    @Test func zeroForUnderFiveMinutesStillReadsCharging() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        // 0 kW for the last 2 min only; ChargePoint then answers the same detail at every read.
        let points: [(TimeInterval, Double)] = stride(from: 0.0, through: 3600, by: 60).map { ($0, $0 < 3480 ? 5.85 : 0) }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 3600, kw: 0,
                                                                         points: points)))
        await h.runFor(31)
        let early = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(early.display.portNote == CpPortNote("Charging · 0 kW · \(Self.moveBy(early))", slowed: false))
        // The same 0 kW answer read on: past 5 min at 0 kW it is not drawing.
        await h.runFor(330)
        let later = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(later.display.portNote?.text.hasPrefix("Not drawing power · 0 kW") == true,
                "\(String(describing: later.display.portNote))")
    }

    @Test func drawingAgainReadsChargingAgain() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        let points: [(TimeInterval, Double)] = stride(from: 0.0, through: 3600, by: 60).map { ($0, $0 < 3240 ? 5.85 : 0) }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 3600, kw: 0,
                                                                         points: points)))
        await h.runFor(31)
        #expect(try #require(await h.runtime.phoneView(at: h.clock.now())).display.portNote?.text
            .hasPrefix("Not drawing power") == true)
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 3900, kw: 6.6,
                                                                         points: points + [(3900, 6.6)])))
        await h.runFor(160)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote?.text.hasPrefix("Charging · 6.6 kW") == true,
                "\(String(describing: view.display.portNote))")
        #expect(h.logs.lines.filter { $0.contains("Drawing power again") }.count == 1)
    }

    @Test func aSessionThatNeverDrewIsNotNotDrawing() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        let points: [(TimeInterval, Double)] = stride(from: 0.0, through: 900, by: 60).map { ($0, 0.0) }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 900, kw: 0, kwh: 0,
                                                                         points: points)))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote?.text.hasPrefix("Charging · 0 kW") == true,
                "a schedule not begun: nothing delivered yet")
    }

    @Test func theLiveActivityCarriesTheLine() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        let points: [(TimeInterval, Double)] = stride(from: 0.0, through: 3600, by: 60).map { ($0, $0 < 3240 ? 5.85 : 0) }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 3600, kw: 0,
                                                                         points: points)))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        let content = try #require(view.liveContent)
        #expect(content.phase == .charging)
        #expect(content.portNote?.text.hasPrefix("Not drawing power · 0 kW") == true)
    }
}
