import Foundation
import Testing
@testable import HearthKit
@testable import HearthCore

/// The converged (Recommended) widget design: ChargePoint's words, the two-panel widgets' rails,
/// rows and tiles, and the tight truncation.
@Suite("Widgets recommended design")
struct WidgetsRecommendedTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var location: CpLocation {
        CpLocation(name: "Main garage", address: "", deviceIds: [1], bounds: cpBounds(lat: 0, lon: 0))
    }

    private func state(_ status: String?, place: Int? = nil, until: TimeInterval? = 600,
                       snoozes: Int? = 1, location: CpLocation? = nil, now reading: CpNow? = nil) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "MG - 29 P3",
                            untilMs: until.map { Int64((now.timeIntervalSince1970 + $0) * 1000) } ?? 0)
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: location ?? self.location, now: reading,
                       waitlist: status.map { .inLine(place: place, state: $0, stations: 43, offer: offer, auto: false) } ?? .notQueued,
                       charging: nil, autoOn: false, snoozesLeft: snoozes)
    }

    @Test("Untimed ChargePoint rails lead with a state word over the number")
    func untimedHeadlines() {
        #expect(cpUntimedHeadline(status: "", place: nil, charging: false, idle: true) == "Join")
        #expect(cpUntimedHeadline(status: "WAITING", place: 3, charging: false, idle: false) == "In line")
        #expect(cpUntimedHeadline(status: "WAITING", place: nil, charging: false, idle: false) == nil)
        #expect(cpUntimedHeadline(status: "PENDING", place: nil, charging: false, idle: false) == "Pending")
        #expect(cpUntimedHeadline(status: "CHARGING", place: nil, charging: true, idle: false) == "Charging")
        let waiting = cpSnapshot(state("WAITING", place: 3), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(waiting.railHeadline == "In line")
        #expect(waiting.bigAnswer == "#3")
        #expect(waiting.unit == "place in line")
    }

    @Test("An offer whose deadline can't be read says You're up and offers Check again")
    func unknownDeadline() {
        let snap = cpSnapshot(state("ACCEPT_PENDING", until: nil), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(snap.bigAnswer == "You're up")
        #expect(snap.keys.map(\.command) == [cpCheckAgainCommand, "leave"])
        #expect(snap.keys.first?.label == "Check again")
        #expect(snap.goToLabel == "Assigned level")
    }

    @Test("Overstayed shows Now and Past move-by, never a running clock")
    func overstayed() {
        let snap = cpSnapshot(state("OVER_STAYED"), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(snap.railHeadline == "Overdue")
        #expect(snap.clockText == "Now")
        #expect(snap.sub == "Past move-by")
        #expect(snap.subIsDeadline)
        let fault = cpSnapshot(state("CHARGING_FAULT"), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(!fault.subIsDeadline)
        #expect(cpSnapshot(state("ACCEPT_PENDING"), email: nil, checkedAt: "9:41 AM", now: now).subIsDeadline)
    }

    @Test("Charging complete heads the body with Complete")
    func complete() {
        let snap = cpSnapshot(state("PENDING_PLUG_OUT"), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(snap.goToLabel == "Complete")
        #expect(snap.goToLabelIsStatus)
    }

    @Test("A hold whose snooze allowance is unknown says Check snoozes")
    func checkSnoozes() {
        let held = cpSnapshot(state("PENDING_PLUG_IN", snoozes: nil), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(held.railNotes.contains("Check snoozes"))
        let known = cpSnapshot(state("PENDING_PLUG_IN", snoozes: 1), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(!known.railNotes.contains("Check snoozes"))
    }

    @Test("Blocked and set up name the reason in the bold line, the next step under it")
    func reasonLines() {
        let blocked = cpSnapshot(state("BLOCKED"), email: nil, checkedAt: "9:41 AM", now: now)
        #expect(blocked.unit == "ChargePoint says so")
        #expect(blocked.sub == "Check its app")
        let setup = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: nil,
                            now: nil, waitlist: .notQueued, charging: nil, autoOn: false)
        let snap = cpSnapshot(setup, email: nil, checkedAt: "9:41 AM", now: now)
        #expect(snap.unit == "Choose a location")
        #expect(snap.sub == "Address, building or ZIP")
        #expect(snap.setupSentence == "Pick the site whose plugs Auto watches")
    }

    @Test("Signed out with no site explains itself and keeps sign-in whole")
    func signedOut() {
        #expect(cpSetupSentence(needsSignIn: true, location: nil) == "Sign in to join Waitlist and see your place in line.")
        #expect(cpSetupSentence(needsSignIn: true, location: location) == nil)
        let out = CpState(signedOut: true, account: cpAccount(hasSession: false, expired: false), location: nil,
                          now: nil, waitlist: .notQueued, charging: nil, autoOn: false)
        #expect(cpAnswer(out).sub == "Use its own sign\u{2011}in page")
    }

    @Test("A running command keeps the deadline and replaces the lines under it; a failed one says Didn't")
    func commandLines() {
        let offer = cpSnapshot(state("ACCEPT_PENDING"), email: nil, checkedAt: "9:41 AM", now: now)
        let working = cpApplyingOperation(offer, CpOperation(command: "accept", startedAt: now), now: now)
        #expect(working.sub == offer.sub)
        #expect(working.sub.hasPrefix("By "))
        #expect(working.statusLine == "Accepting…")
        #expect(working.working)
        let failed = cpApplyingOperation(offer, CpOperation(command: "accept", startedAt: now, error: "Offer expired"), now: now)
        #expect(failed.statusLine == "Didn't accept")
        #expect(failed.railNotes == ["Offer expired"])
        #expect(failed.sub == offer.sub)
        #expect(cpFailedLine("snooze") == "Didn't snooze")
        #expect(cpFailedLine("unknown") == "Didn't work")
    }

    @Test("Quick actions word when they last ran, as Android does")
    func lastRun() {
        let zone = TimeZone(identifier: "UTC")!, locale = Locale(identifier: "en_US_POSIX")
        let base = Date(timeIntervalSince1970: 1_793_379_600) // a Sunday, 17:00 UTC
        #expect(quickLastRunLabel(nil, now: base, zone: zone, locale: locale) == "Never run")
        #expect(quickLastRunLabel(base.addingTimeInterval(-3600), now: base, zone: zone, locale: locale).hasPrefix("Last: 4:00"))
        #expect(quickLastRunLabel(base.addingTimeInterval(-86_400), now: base, zone: zone, locale: locale).hasPrefix("Last: yesterday "))
        #expect(quickLastRunLabel(base.addingTimeInterval(-30 * 86_400), now: base, zone: zone, locale: locale).hasPrefix("Last: "))
        let object: [String: Any] = ["attributes": ["last_triggered": "2026-10-31T16:00:00.123456+00:00"]]
        #expect(quickLastTriggered(object) != nil)
        #expect(quickLastTriggered(["attributes": ["last_triggered": NSNull()]]) == nil)
    }

    @Test("An action's glyph comes from its name")
    func actionIcons() {
        #expect(quickActionIcon("All lights off") == "lightbulb.fill")
        #expect(quickActionIcon("Clean floor") == "sparkles")
        #expect(quickActionIcon("Bedroom fan") == "fan.fill")
        #expect(quickActionIcon("Movie time") == "play.fill")
    }

    @Test("While failing, the time joins the reason line and leaves the header")
    func failureNotice() {
        #expect(panelFailureNotice(error: "Can't reach Home Assistant", prompt: nil, checkedAt: "8:00 AM", failed: true)
            == "Can't reach Home Assistant · last checked 8:00 AM")
        #expect(panelFailureNotice(error: "Can't reach Home Assistant", prompt: nil, checkedAt: "", failed: true)
            == "Can't reach Home Assistant")
        #expect(panelHeaderChecked("8:00 AM", failed: true) == nil)
        #expect(panelHeaderChecked("8:00 AM", failed: false) == "8:00 AM")
    }

    @Test("Activity says shut for a closed door or garage, and who did it")
    func activityWords() {
        let garage = ActivityItem(at: now, kind: .garage, text: "Garage closed", by: "Ring Armed & Home routine",
                                  name: "Garage", action: "closed")
        #expect(activityPanelParts(garage).action == "shut")
        let lock = ActivityItem(at: now, kind: .lock, text: "Front Door locked", by: nil, name: "Front Door", action: "locked")
        #expect(activityPanelParts(lock).action == "locked")
        #expect(activityAttribution(garage) == "by Ring Armed & Home routine")
        #expect(activityAttribution(lock) == nil)
    }

    @Test("Tight truncation offers the text, then ever shorter cuts ending in one ellipsis")
    func truncation() {
        let cuts = tightTruncationCandidates("Desk lamp")
        #expect(cuts.first == "Desk lamp")
        #expect(cuts.contains("Desk…"))
        #expect(!cuts.contains("Desk …"))
        #expect(cuts.last == "D…")
        #expect(tightTruncationCandidates("A") == ["A"])
        #expect(tightTruncationCandidates(String(repeating: "x", count: 200)).count == tightTruncationCandidateLimit + 1)
    }

    @Test("The Thermostat rail's sensor rows each keep their own reading")
    func thermostatRowsAreDistinct() throws {
        func reading(_ id: String, _ raw: [String: Any]) throws -> HaStateReading {
            HaStateReading(entityID: id, json: String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self),
                           checkedAt: now)
        }
        let ids = ["sensor.outside", "sensor.bedroom", "sensor.thermo"]
        var readings = [String: HaStateReading]()
        readings["climate.t"] = try reading("climate.t", ["entity_id": "climate.t", "state": "heat",
            "attributes": ["temperature_unit": "°F", "current_temperature": 65, "temperature": 68,
                           "hvac_modes": ["off", "heat"], "hvac_action": "heating"]])
        for (id, (name, value)) in zip(ids, [("Outside", "48"), ("Bedroom", "67.5"), ("Thermo", "69.5")]) {
            readings[id] = try reading(id, ["entity_id": id, "state": value,
                "attributes": ["friendly_name": name, "unit_of_measurement": "°F"]])
        }
        let snapshot = ThermostatFetchResult(entityID: "climate.t", sensorIDs: ids, readings: readings)
            .snapshot(now: now, zone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US"))
        #expect(snapshot.sensors.map(\.name) == ["Outside", "Bedroom", "Thermo"])
        #expect(snapshot.sensors.map(\.value) == ["48°", "67.5°", "69.5°"])
    }
}
