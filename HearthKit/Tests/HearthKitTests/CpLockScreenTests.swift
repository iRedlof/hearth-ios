import Foundation
import Testing
@testable import HearthKit

/// The ChargePoint Lock Screen widgets' copy, exactly as the approved mock words it
/// (cp-lockscreen-widget, options A + D), and the honest states around it.
@Suite("ChargePoint Lock Screen copy")
struct CpLockScreenTests {
    static let zone = TimeZone(identifier: "America/Los_Angeles")!
    static let clock = CpLockClock(timeZone: zone, locale: Locale(identifier: "en_US"))

    /// 18 Dec 2026 at `hour:minute` in Seattle.
    static func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: hour, minute: minute, second: second))!
    }

    static func location(stations: Int) -> CpLocation {
        CpLocation(name: "MG1", address: "1 Main St", deviceIds: (1...Int64(stations)).map { $0 },
                   bounds: cpBounds(lat: 47.6, lon: -122.3), label: "Main garage")
    }

    static func state(_ waitlist: CpWaitlist, autoOn: Bool = false, charging: CpCharging? = nil,
                      free: Int = 3, total: Int = 22, signedOut: Bool = false, location: CpLocation? = location(stations: 22)) -> CpState {
        CpState(signedOut: signedOut,
                account: signedOut ? cpAccount(hasSession: false, expired: false) : cpAccount(hasSession: true, expired: false),
                location: location, now: CpNow(free: free, inUse: total - free, offline: 0, stations: total),
                waitlist: waitlist, charging: charging, autoOn: autoOn)
    }

    static func input(_ state: CpState?, observedAt: Date = at(9, 40), plugsCheckedAt: Date? = nil,
                      charging: CpBrainCharging? = nil, readFailed: Bool = false, session: CpLockSession? = nil,
                      display: CpSnapshot? = nil) -> CpLockInput {
        CpLockInput(state: state, display: display ?? state.map { cpSnapshot($0, email: nil, checkedAt: "9:40 AM") } ?? .sample,
                    observedAt: observedAt, plugsCheckedAt: plugsCheckedAt, charging: charging,
                    readFailed: readFailed, session: session)
    }

    static func copy(_ input: CpLockInput, now: Date) -> CpLockCopy {
        let phase = cpLockPhase(input, now: now)
        return cpLockCopy(phase, staleAge: cpLockStaleAge(input, phase: phase, now: now), now: now, clock: clock)
    }

    static func offer(deadline: Date, opened: Date) -> CpOffer {
        CpOffer(deviceId: 7, port: 1, charger: "MG-29 P3", untilMs: Int64(deadline.timeIntervalSince1970 * 1000),
                startMs: Int64(opened.timeIntervalSince1970 * 1000))
    }

    @Test("Not in line: CHARGEPOINT, 3 free, of 22 · checked 9:40; ring 3 of 22; ⚡ 3 of 22 free")
    func notInLine() {
        let copy = Self.copy(Self.input(Self.state(.notQueued)), now: Self.at(9, 41))
        #expect(copy.title == "CHARGEPOINT")
        #expect(copy.body.first == "3 free")
        #expect(copy.sub.first == "of 22 · checked 9:40")
        #expect(copy.circle.value == "3" && copy.circle.unit == "FREE")
        #expect(abs((copy.circle.ring ?? -1) - 3.0 / 22) < 0.0001)
        #expect(copy.inline.first == "3 of 22 free")
        #expect(copy.bar == nil)
    }

    @Test("Not in line: the brain's plug-count time is the checked time")
    func plugsCheckedTime() {
        let copy = Self.copy(Self.input(Self.state(.notQueued), observedAt: Self.at(9, 30), plugsCheckedAt: Self.at(9, 38)),
                             now: Self.at(9, 41))
        #expect(copy.sub.first == "of 22 · checked 9:38")
    }

    @Test("In line: IN LINE, #7, Auto on · 22 chargers; #7 LINE; ⚡ In line #7 · Auto on")
    func inLine() {
        let state = Self.state(.inLine(place: 7, state: "WAITING", stations: 22, offer: nil, auto: true), autoOn: true)
        let copy = Self.copy(Self.input(state), now: Self.at(9, 41))
        #expect(copy.title == "IN LINE")
        #expect(copy.body == ["#7"])
        #expect(copy.sub.first == "Auto on · 22 chargers")
        #expect(copy.circle.value == "#7" && copy.circle.unit == "LINE" && copy.circle.ring == 0)
        #expect(copy.inline.first == "In line #7 · Auto on")
    }

    @Test("In line with Auto off: no Auto words")
    func inLineAutoOff() {
        let state = Self.state(.inLine(place: 7, state: "WAITING", stations: 22, offer: nil, auto: false))
        let copy = Self.copy(Self.input(state), now: Self.at(9, 41))
        #expect(copy.sub == ["22 chargers"])
        #expect(copy.inline == ["In line #7"])
    }

    @Test("Offer: YOU'RE UP, Accept by 12:06, MG-29 P3 · 19 min left; 19 MIN ring; ⚡ Accept by 12:06")
    func offer() {
        let deadline = Self.at(12, 6), opened = Self.at(11, 36)
        let state = Self.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 22,
                                       offer: Self.offer(deadline: deadline, opened: opened), auto: false))
        let now = Self.at(11, 47)
        let copy = Self.copy(Self.input(state, observedAt: now), now: now)
        #expect(copy.title == "YOU'RE UP")
        #expect(copy.body.first == "Accept by 12:06")
        #expect(copy.sub == ["MG-29 P3 · 19 min left", "P3 · 19 min left", "19 min left"])
        #expect(copy.circle.value == "19" && copy.circle.unit == "MIN")
        #expect(abs((copy.circle.ring ?? -1) - 19.0 / 30) < 0.0001)
        #expect(copy.inline.first == "Accept by 12:06")
    }

    @Test("Countdown math: minutes round up, the ring empties to the deadline, then the offer has elapsed")
    func countdownMath() {
        let deadline = Self.at(12, 6), opened = Self.at(11, 36)
        #expect(cpLockMinutesLeft(deadline, now: Self.at(11, 47)) == 19)
        #expect(cpLockMinutesLeft(deadline, now: Self.at(11, 47, 1)) == 19)
        #expect(cpLockMinutesLeft(deadline, now: Self.at(12, 5, 59)) == 1)
        #expect(cpLockMinutesLeft(deadline, now: deadline) == 0)
        #expect(cpLockRingLeft(deadline: deadline, opened: opened, now: opened) == 1)
        #expect(cpLockRingLeft(deadline: deadline, opened: opened, now: Self.at(11, 51)) == 0.5)
        #expect(cpLockRingLeft(deadline: deadline, opened: opened, now: Self.at(12, 10)) == 0)
        // No opening time: ChargePoint's usual 30-minute window.
        #expect(cpLockRingLeft(deadline: deadline, opened: nil, now: Self.at(11, 51)) == 0.5)
        let state = Self.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 22,
                                       offer: Self.offer(deadline: deadline, opened: opened), auto: false))
        let elapsed = Self.copy(Self.input(state, observedAt: Self.at(12, 0)), now: Self.at(12, 7))
        #expect(elapsed.body == ["Time elapsed"])
        #expect(elapsed.circle.value == "0" && elapsed.circle.ring == 0)
    }

    @Test("Offer timeline: one entry per minute left and the deadline, nothing after it")
    func offerEntries() {
        let deadline = Self.at(12, 6), opened = Self.at(11, 36)
        let state = Self.state(.inLine(place: 1, state: "ACCEPT_PENDING", stations: 22,
                                       offer: Self.offer(deadline: deadline, opened: opened), auto: false))
        let now = Self.at(11, 47, 30)
        let input = Self.input(state, observedAt: now)
        let dates = cpLockEntryDates(input, phase: cpLockPhase(input, now: now), now: now)
        #expect(dates.first == Self.at(11, 48))
        #expect(dates.contains(deadline))
        #expect(dates.filter { $0 <= deadline }.count == 19)
        // Each entry reads the next minute down.
        #expect(Self.copy(input, now: Self.at(11, 48)).circle.value == "18")
        #expect(Self.copy(input, now: Self.at(12, 5)).sub.last == "1 min left")
    }

    @Test("Charging: CHARGING, 7.2 kW, 12.4 kWh · move by 2:15, a bar to move-by; 12 kWh ring; ⚡ 7.2 kW · move by 2:15")
    func charging() {
        let observed = Self.at(12, 40)
        let charge = CpCharging(sessionId: 4, powerKw: 7.2, energyKwh: 12.4, minutes: 100, canStop: true, seconds: 100 * 60)
        let state = Self.state(.notQueued, charging: charge)
        let moveBy = Self.at(14, 15)
        let input = Self.input(state, observedAt: observed, charging: CpBrainCharging(kw: 7.2, moveBy: moveBy))
        let copy = Self.copy(input, now: observed)
        #expect(copy.title == "CHARGING")
        #expect(copy.body == ["7.2 kW"])
        #expect(copy.sub.first == "12.4 kWh · move by 2:15")
        #expect(copy.bar == Self.at(11, 0)...moveBy)
        #expect(copy.circle.value == "12" && copy.circle.unit == "kWh")
        // 100 of 195 minutes gone, the bar's share.
        #expect(abs((copy.circle.ring ?? -1) - 100.0 / 195) < 0.0001)
        #expect(copy.inline.first == "7.2 kW · move by 2:15")
    }

    @Test("Charging with ChargePoint giving no numbers: Charging, numbers unavailable")
    func numbersUnavailable() {
        let charge = CpCharging(sessionId: 4, powerKw: nil, energyKwh: nil, minutes: nil, canStop: true)
        let input = Self.input(Self.state(.notQueued, charging: charge),
                               charging: CpBrainCharging(kw: nil, moveBy: nil, numbersUnavailable: true))
        let copy = Self.copy(input, now: Self.at(9, 41))
        #expect(copy.title == "CHARGING")
        #expect(copy.body == ["Charging"])
        #expect(copy.sub == ["numbers unavailable"])
        #expect(copy.circle.value == nil && copy.circle.glyph == "bolt.fill")
        #expect(copy.inline == ["Charging · numbers unavailable", "Charging"])
    }

    @Test("Charging before its first numbers: reading pending, never a made-up number")
    func chargingPending() {
        let charge = CpCharging(sessionId: 4, powerKw: nil, energyKwh: nil, minutes: nil, canStop: true)
        let copy = Self.copy(Self.input(Self.state(.notQueued, charging: charge)), now: Self.at(9, 41))
        #expect(copy.body == ["Charging"])
        #expect(copy.sub == ["reading pending"])
        #expect(copy.circle.value == nil)
    }

    @Test("Done: CHARGING DONE, 22.6 kWh, 4 h 47 m · ended 4:41; ✓ DONE full ring; ⚡ Done · 22.6 kWh")
    func done() {
        let session = CpLockSession(kwh: 22.6, seconds: (4 * 60 + 47) * 60, endedAt: Self.at(16, 41))
        let state = Self.state(.inLine(place: nil, state: "PENDING_PLUG_OUT", stations: 22,
                                       offer: Self.offer(deadline: Self.at(17, 41), opened: Self.at(16, 41)), auto: false))
        let copy = Self.copy(Self.input(state, observedAt: Self.at(16, 42), session: session), now: Self.at(16, 42))
        #expect(copy.title == "CHARGING DONE")
        #expect(copy.body == ["22.6 kWh"])
        #expect(copy.sub.first == "4 h 47 m · ended 4:41")
        #expect(copy.circle.glyph == "checkmark" && copy.circle.unit == "DONE" && copy.circle.ring == 1)
        #expect(copy.inline.first == "Done · 22.6 kWh")
    }

    @Test("Done is shown until Not in line: the kept session is cleared only by Not in line")
    func doneMemory() {
        let charge = CpCharging(sessionId: 4, powerKw: 7.2, energyKwh: 22.6, minutes: 287, canStop: true, seconds: 287 * 60)
        let charging = cpLockSessionMemory(nil, state: Self.state(.notQueued, charging: charge), observedAt: Self.at(16, 41))
        #expect(charging == CpLockSession(kwh: 22.6, seconds: 287 * 60, endedAt: Self.at(16, 41)))
        let doneState = Self.state(.inLine(place: nil, state: "PENDING_PLUG_OUT", stations: 22, offer: nil, auto: false))
        let kept = cpLockSessionMemory(charging, state: doneState, observedAt: Self.at(17, 0))
        #expect(kept == charging)
        #expect(cpLockSessionMemory(kept, state: nil, observedAt: nil) == charging)
        #expect(cpLockSessionMemory(kept, state: Self.state(.notQueued), observedAt: Self.at(17, 30)) == nil)
    }

    @Test("Done without a session the widget saw: Complete and the move-by, no made-up numbers")
    func doneUnknownSession() {
        let state = Self.state(.inLine(place: nil, state: "PENDING_PLUG_OUT", stations: 22,
                                       offer: Self.offer(deadline: Self.at(17, 41), opened: Self.at(16, 41)), auto: false))
        let copy = Self.copy(Self.input(state, observedAt: Self.at(16, 42)), now: Self.at(16, 42))
        #expect(copy.body == ["Complete"])
        #expect(copy.sub == ["move by 5:41"])
        // A session from another day is never this one's.
        let old = CpLockSession(kwh: 9, seconds: 60, endedAt: Self.at(1, 0).addingTimeInterval(-86_400))
        #expect(Self.copy(Self.input(state, observedAt: Self.at(16, 42), session: old), now: Self.at(16, 42)).body == ["Complete"])
    }

    @Test("Signed out: Sign in, on the Hearth Brain page")
    func signedOut() {
        let copy = Self.copy(Self.input(Self.state(.notQueued, signedOut: true)), now: Self.at(9, 41))
        #expect(copy.body == ["Sign in"])
        #expect(copy.sub.first == "on the Hearth Brain page")
        #expect(copy.circle.unit == "SIGN IN")
        #expect(copy.inline.last == "Sign in")
    }

    @Test("No site: Set up")
    func noSite() {
        let copy = Self.copy(Self.input(Self.state(.notQueued, location: nil)), now: Self.at(9, 41))
        #expect(copy.body == ["Set up"])
    }

    @Test("No brain answer: the card's own words, never a reading")
    func unavailable() {
        let notice = CpBrainNotice.unreachable(from: nil, checkedAt: Self.at(9, 40))
        let copy = Self.copy(Self.input(nil, display: notice), now: Self.at(9, 41))
        #expect(copy.title == "CHARGEPOINT")
        #expect(copy.body.first == "No answer")
        #expect(copy.sub.first == CpBrainText.unreachable)
        #expect(copy.sub.last == "Open Hearth")
        #expect(copy.circle.glyph == "bolt.slash" && copy.circle.value == nil)
        #expect(copy.inline.last == "Unavailable")
    }

    @Test("Stale: a failed read shows its age; an in-line reading turns old after 30 minutes with no word")
    func stale() {
        let failed = Self.copy(Self.input(Self.state(.notQueued), observedAt: Self.at(9, 0), readFailed: true), now: Self.at(9, 35))
        #expect(failed.body.first == "3 free")
        #expect(failed.sub.first == "35 min old · of 22 · checked 9:00")
        #expect(failed.sub.last == "35 min old")
        #expect(failed.circle.unit == "OLD")
        #expect(failed.inline.last == "35 min old")
        let line = Self.state(.inLine(place: 7, state: "WAITING", stations: 22, offer: nil, auto: true), autoOn: true)
        #expect(Self.copy(Self.input(line, observedAt: Self.at(9, 0)), now: Self.at(9, 29)).sub.first == "Auto on · 22 chargers")
        #expect(Self.copy(Self.input(line, observedAt: Self.at(9, 0)), now: Self.at(10, 5)).sub.last == "1 h 5 m old")
    }

    @Test("A line shrinks before it steps down to a shorter form, and keeps its kept phrases whole")
    func fitOrder() {
        let measure: (String, Double) -> CGFloat = { CGFloat($0.count) * 10 * $1 }
        #expect(cpLockFit(["Accept by 12:06", "By 12:06"], width: 135, measure: measure) == CpLockFitted(text: "Accept by 12:06", scale: 0.9))
        #expect(cpLockFit(["Accept by 12:06", "By 12:06"], width: 100, measure: measure)?.text == "By 12:06")
        #expect(cpLockFit(["Accept by 12:06"], width: 50, measure: measure) == nil)
    }

    @Test("Durations and clock read as the mock does")
    func formats() {
        #expect(cpLockDuration(19 * 60) == "19 min")
        #expect(cpLockDuration((4 * 60 + 47) * 60) == "4 h 47 m")
        #expect(cpLockDuration(2 * 3600) == "2 h")
        #expect(cpLockDuration(18 * 60 + 1, roundingUp: true) == "19 min")
        #expect(Self.clock.time(Self.at(14, 15)) == "2:15")
        #expect(Self.clock.time(Self.at(9, 40)) == "9:40")
    }

    @Test("Brain charging extras decode from the snapshot, and older brains send none")
    func brainChargingDecode() throws {
        let body = try JSONSerialization.data(withJSONObject: [
            "now": "2026-12-18T12:40:00-08:00",
            "phone": ["version": 1, "charging": ["kw": 7.2, "moveBy": "2026-12-18T14:15:00-08:00", "slowed": false],
                      "chargingNumbersUnavailable": true]])
        let charging = try #require(CpBrainViewDecoder.charging(body))
        #expect(charging.kw == 7.2)
        #expect(charging.moveBy == Self.at(14, 15))
        #expect(charging.numbersUnavailable)
        let old = try JSONSerialization.data(withJSONObject: ["now": "2026-12-18T12:40:00-08:00", "phone": ["version": 1]])
        #expect(CpBrainViewDecoder.charging(old) == nil)
        let nullKw = try JSONSerialization.data(withJSONObject: [
            "now": "2026-12-18T12:40:00-08:00", "phone": ["charging": ["kw": NSNull(), "moveBy": NSNull(), "slowed": false]]])
        #expect(CpBrainViewDecoder.charging(nullKw) == CpBrainCharging(kw: nil, moveBy: nil))
    }
}
