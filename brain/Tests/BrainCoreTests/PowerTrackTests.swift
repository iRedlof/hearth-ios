import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The live session's power (0.3.9, plan rules 1 and 7): its live kW, move-by, the slowdown and
/// the measurement of a shared charger.
@Suite struct PowerTrackTests {
    static func samples(_ points: [(TimeInterval, Double)], from start: Date) -> [PowerSample] {
        points.map { PowerSample(at: start + $0.0, kw: $0.1) }
    }

    /// Every 60 s: `high` kW until `dropAt`, then `low` kW until `until`.
    static func series(high: Double = 6.6, low: Double = 3.3, dropAt: TimeInterval, until: TimeInterval)
        -> [(TimeInterval, Double)] {
        stride(from: 0.0, through: until, by: 60).map { ($0, $0 < dropAt ? high : low) }
    }

    // MARK: - The rules

    @Test func aDropHeldThreeMinutesIsASlowdown() {
        let start = t0
        let slowed = PowerRules.slowdown(Self.samples(Self.series(dropAt: 900, until: 1200), from: start), start: start)
        #expect(slowed == PowerSample(at: start + 1080, kw: 3.3))
    }

    @Test func aShortDipOrANeverFastSessionIsNot() {
        let start = t0
        let dip = Self.samples([(0, 6.6), (60, 3.5), (120, 3.5), (180, 6.6), (240, 6.6)], from: start)
        #expect(PowerRules.slowdown(dip, start: start) == nil, "2 min only")
        let slow = Self.samples(Self.series(high: 3.3, dropAt: 0, until: 1200), from: start)
        #expect(PowerRules.slowdown(slow, start: start) == nil, "never at 5.5 kW or more")
        let late = Self.samples(Self.series(dropAt: 3 * 3600 + 60, until: 3 * 3600 + 600), from: start)
        #expect(PowerRules.slowdown(late, start: start) == nil, "after the first 3 h")
    }

    @Test func tenMinutesAtAboutHalfWithinTheFirstHourIsMeasured() {
        let start = t0
        let run = Self.samples(Self.series(high: 6.6, low: 3.3, dropAt: 300, until: 960), from: start)
        #expect(PowerRules.measured(run, start: start) == 3.3)
        let short = Self.samples(Self.series(dropAt: 300, until: 840), from: start)
        #expect(PowerRules.measured(short, start: start) == nil, "9 min only")
        let late = Self.samples(Self.series(dropAt: 3300, until: 4200), from: start)
        #expect(PowerRules.measured(late, start: start) == nil, "not within the first hour")
        let full = Self.samples(Self.series(high: 6.6, dropAt: 4000, until: 1800), from: start)
        #expect(PowerRules.measured(full, start: start) == nil, "full power")
    }

    @Test func theSessionDetailGivesThePowerAndItsSeries() {
        let body = #"{"charging_status":{"session_id":1,"power_kw":3.3,"session_time":1800000,"#
            + #""update_data":[{"timestamp":\#(Int64(t0.timeIntervalSince1970 * 1000)),"power_kw":6.6},"#
            + #"{"timestamp":\#(Int64(t0.timeIntervalSince1970) + 60),"power_kw":"6.5"},{"power_kw":1}]}}"#
        let power = SessionPower.from(body, readAt: t0 + 1800)
        #expect(power.kw == 3.3)
        #expect(power.elapsed == 1800)
        #expect(power.samples == [PowerSample(at: t0, kw: 6.6), PowerSample(at: t0 + 60, kw: 6.5),
                                  PowerSample(at: t0 + 1800, kw: 3.3)])
    }

    @Test func theOfferDetailNamesTheOtherPortAndTheSitesLimit() {
        let detail = OfferDetail.from(AvoidSharedTests.detail(left: 1))
        #expect(detail == OfferDetail(otherPort: .inUse, maxChargingSeconds: 14400))
        let top = OfferDetail.from(#"{"response":{"PortQueueConfigMaxChargingTime":"14400","otherPortDetail":{"status":"available"}}}"#)
        #expect(top == OfferDetail(otherPort: .available, maxChargingSeconds: 14400))
        #expect(OfferDetail.from(#"{"response":{}}"#) == OfferDetail(otherPort: nil, maxChargingSeconds: nil))
    }

    // MARK: - The runtime

    static let sessionId: Int64 = 987_654

    /// A session detail at `now`, `elapsed` seconds in, with the series `points`.
    static func chargingDetail(now: Date, elapsed: TimeInterval, kw: Double, points: [(TimeInterval, Double)]) -> String {
        let start = now - elapsed
        let series = points.map { #"{"timestamp":\#(Int64((start + $0.0).timeIntervalSince1970 * 1000)),"power_kw":\#($0.1)}"# }
        return #"{"charging_status":{"session_id":\#(sessionId),"power_kw":\#(kw),"energy_kwh":4.5,"#
            + #""session_time":\#(Int64(elapsed * 1000)),"stop_charge_supported":true,"enable_stop_charging":true,"#
            + #""device_name":"MG - 29 P3","update_data":[\#(series.joined(separator: ","))]}}"#
    }

    /// A run on Auto that accepted an offer on `device` (its detail naming the site's 4 h limit and
    /// the other port in use), now charging.
    static func charging(shared: Set<Int64>, device: Int64 = AvoidSharedTests.shared,
                         directorySync: OwnerOnlyFile.DirectorySync? = nil) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(directorySync: directorySync)
        await AvoidSharedTests.readShared(h, shared: shared)
        h.stub.setDefault(.snoozeDetail, .http(200, body: AvoidSharedTests.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: device)))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        return h
    }

    @Test func aSlowdownIsToldOnceAndDrawn() async throws {
        let h = try await Self.charging(shared: [AvoidSharedTests.shared])
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.chargingDetail(
            now: h.clock.now(), elapsed: 1800, kw: 3.3, points: Self.series(dropAt: 900, until: 1740))))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote == CpPortNote("Charging slowed to 3.3 kW · other\u{00A0}port\u{00A0}in\u{00A0}use",
                                                     slowed: true))
        #expect(view.chargingPower?.slowed == true && view.chargingPower?.kw == 3.3)
        await h.runFor(600)
        let told = h.logs.lines.filter { $0.contains("Charging alert: Charging slowed to 3.3 kW · other port in use") }
        #expect(told.count == 1, "\(told)")
    }

    @Test func fullPowerShowsTheMoveByAndItsAlert() async throws {
        let h = try await Self.charging(shared: [])
        defer { h.cleanup() }
        let now = h.clock.now()
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.chargingDetail(
            now: now, elapsed: 600, kw: 6.6, points: Self.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        let moveBy = try #require(view.chargingPower?.moveBy)
        // The session began 10 min before the detail was read (within the 31 s): its start + 4 h.
        #expect(abs(moveBy.timeIntervalSince(now - 600 + 4 * 3600)) <= 31)
        let clock = ActionAlerts.clockTime(moveBy, in: losAngeles)
        #expect(view.display.portNote?.text
            == "Charging · 6.6 kW · move\u{00A0}by\u{00A0}" + clock.replacingOccurrences(of: " ", with: "\u{00A0}"))
        #expect(view.display.portNote?.slowed == false)
        let phone = try #require(try await AvoidSharedTests.snapshotJSON(h)["phone"] as? [String: Any])
        let charging = try #require(phone["charging"] as? [String: Any])
        #expect(charging["kw"] as? Double == 6.6 && charging["slowed"] as? Bool == false)
        #expect(charging["moveBy"] is String)

        #expect(!h.logs.lines.contains { $0.contains("Move your car by") })
        h.clock.set(moveBy - 15 * 60 - 1)
        await h.runFor(2)
        let told = h.logs.lines.filter { $0.contains("Charging alert: Move your car by \(clock)") }
        #expect(told.count == 1, "\(h.logs.lines.suffix(5))")
    }

    @Test func aSessionAtAboutHalfMeasuresAnUnflaggedCharger() async throws {
        let h = try await Self.charging(shared: [])
        defer { h.cleanup() }
        #expect(await h.runtime.sharedPower(AvoidSharedTests.shared) == nil)
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.chargingDetail(
            now: h.clock.now(), elapsed: 1500, kw: 3.3, points: Self.series(high: 3.3, dropAt: 0, until: 1440))))
        await h.runFor(31)
        let measured = try #require(await h.runtime.sharedPower(AvoidSharedTests.shared))
        #expect(measured.source == .measured && measured.kw == 3.3 && measured.measuredAt != nil)
        #expect(await h.runtime.sharedPower(AvoidSharedTests.plain) == nil, "only the session's charger")
    }

    @Test func aFlaggedChargerIsNotMeasured() async throws {
        let h = try await Self.charging(shared: [AvoidSharedTests.shared])
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: Self.chargingDetail(
            now: h.clock.now(), elapsed: 1500, kw: 3.3, points: Self.series(high: 3.3, dropAt: 0, until: 1440))))
        await h.runFor(31)
        #expect(await h.runtime.sharedPower(AvoidSharedTests.shared)?.source == .flag)
    }
}
