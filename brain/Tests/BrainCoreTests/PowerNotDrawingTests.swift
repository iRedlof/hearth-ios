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

    @Test func itEndsOnlyAfterDrawingAgainForFiveMinutes() {
        let since = t0 + 120
        let topUp = Self.samples([(0, 6.6), (120, 0), (600, 0), (660, 1.0), (750, 1.0)])
        #expect(PowerRules.notDrawingSince(topUp, kw: 1.0, energyKwh: 4.5, at: t0 + 750, was: since) == since,
                "1.5 min at 1 kW: still not drawing")
        let back = Self.samples([(0, 6.6), (120, 0), (600, 0), (660, 6.6), (960, 6.6)])
        #expect(PowerRules.notDrawingSince(back, kw: 6.6, energyKwh: 4.5, at: t0 + 959, was: since) == since)
        #expect(PowerRules.notDrawingSince(back, kw: 6.6, energyKwh: 4.5, at: t0 + 960, was: since) == nil,
                "5 min drawing again")
        #expect(PowerRules.drawingAgainFor == 300)
        // The same detail read again: its time on, so a steady draw ends it too.
        let same = Self.samples([(0, 6.6), (120, 0), (600, 0), (660, 6.6)])
        #expect(PowerRules.notDrawingSince(same, kw: 6.6, energyKwh: 4.5, at: t0 + 960, was: since) == nil)
        #expect(PowerRules.notDrawingSince(same, kw: nil, energyKwh: 4.5, at: t0 + 960, was: since) == since,
                "no power in the reply: unchanged")
    }

    /// M3: a sample stamped after the read (ChargePoint's clock ahead of ours) is left out, so a
    /// future 0 kW can never hold the state after the power came back.
    @Test func samplesStampedAfterTheReadAreLeftOut() {
        let readAt = t0 + 900
        let body = #"{"charging_status":{"session_id":1,"power_kw":6.6,"update_data":["#
            + #"{"timestamp":\#(Int64((t0 + 100).timeIntervalSince1970 * 1000)),"power_kw":0},"#
            + #"{"timestamp":\#(Int64((readAt + 3600).timeIntervalSince1970 * 1000)),"power_kw":0}]}}"#
        let power = SessionPower.from(body, readAt: readAt)
        #expect(power.samples == [PowerSample(at: t0 + 100, kw: 0), PowerSample(at: readAt, kw: 6.6)])
        // Without the future sample, 5 min of drawing ends the stop.
        let samples = power.samples + [PowerSample(at: readAt + 300, kw: 6.6)]
        #expect(PowerRules.notDrawingSince(samples, kw: 6.6, energyKwh: 4.5, at: readAt + 300, was: t0 + 100) == nil)
    }

    @Test func zeroKilowattsIsNeverASlowdown() {
        let stop = Self.samples([(0, 6.6), (60, 6.6), (120, 0), (180, 0), (240, 0), (300, 0), (360, 0)])
        #expect(PowerRules.slowdown(stop, start: t0) == nil, "a stop is not drawing, never slowed")
        let slowThenStop = Self.samples([(0, 6.6), (60, 3.3), (120, 3.3), (180, 0), (240, 0), (300, 0)])
        #expect(PowerRules.slowdown(slowThenStop, start: t0) == nil, "2 min at 3.3 kW, then a stop")
        let slow = Self.samples([(0, 6.6), (60, 3.3), (120, 3.3), (180, 3.3), (240, 3.3)])
        #expect(PowerRules.slowdown(slow, start: t0) == PowerSample(at: t0 + 240, kw: 3.3))
    }

    @Test func aStopIsNeverToldAsASlowdown() async throws {
        let h = try await P.charging(shared: [AvoidSharedTests.shared])
        defer { h.cleanup() }
        let points: [(TimeInterval, Double)] = stride(from: 0.0, through: 1800, by: 60).map { ($0, $0 < 600 ? 6.6 : 0) }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.detail(now: h.clock.now(), elapsed: 1800, kw: 0,
                                                                         points: points)))
        await h.runFor(600)
        #expect(!h.logs.lines.contains { $0.contains("Charging alert: Charging slowed") }, "\(h.logs.lines.suffix(5))")
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.chargingPower?.slowed == false && view.chargingPower?.notDrawing == true)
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
        #expect(view.display.portNote == CpPortNote("Not drawing power · 0 kW · \(Self.moveBy(view))", slowed: false,
                                                     notDrawing: true))
        #expect(view.chargingPower?.notDrawing == true)
        #expect(view.chargingPower?.kw == 0)
        let phone = try #require(try await AvoidSharedTests.snapshotJSON(h)["phone"] as? [String: Any])
        let display = try #require(phone["display"] as? [String: Any])
        let note = try #require(display["portNote"] as? [String: Any], "\(display.keys.sorted())")
        #expect((note["text"] as? String)?.hasPrefix("Not drawing power · 0 kW") == true)
        #expect(note["notDrawing"] as? Bool == true)
        let charging = try #require(phone["charging"] as? [String: Any])
        #expect(charging["notDrawing"] as? Bool == true)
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
        let early = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(early.display.portNote?.text.hasPrefix("Not drawing power") == true, "under 5 min drawing again")
        await h.runFor(300)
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
