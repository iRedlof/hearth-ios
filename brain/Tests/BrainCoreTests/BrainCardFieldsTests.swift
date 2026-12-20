import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-73 (F-97, brain 0.3.40): the brain's Live Activity pushes and phone card carry the unified
/// card's structured fields, built with HearthCore (`cpLiveContent`, `cpSnapshot`):
/// - pushes: `floors` in line, `sessionKw` / `sessionMinutes` while charging (the session's power
///   from ChargePoint, else the brain's own read), `doneKind` once done; absent (not null) otherwise;
/// - the phone card (`phone.display`): `heroKind` always, `primaryAction` only with no keys, and
///   "excludedChargers" when every charger is excluded.
@Suite struct BrainCardFieldsTests {
    typealias S = PhoneStub

    static func lastState(_ h: RuntimeHarness) async throws -> [String: Any] {
        let push = try #require(await BrainLiveReadsTests.liveUpdates(h).last)
        return try #require(push.aps["content-state"] as? [String: Any])
    }

    // MARK: - The Live Activity pushes

    @Test func anInLinePushCarriesTheSitesLevels() async throws {
        let phase = try S.phase("waiting-3")
        let h = try await S.prepare(phase, stub: S.stub(phase))
        defer { h.cleanup() }
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(!view.display.floors.isEmpty, "the fixture's site has levels")
        let content = try #require(view.liveContent)
        #expect(content.phase == .inLine)
        #expect(content.floors == view.display.floors, "the same levels as the card")
    }

    @Test func aChargingPushCarriesItsPowerAndLength() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: BrainLiveReadsTests.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: BrainLiveReadsTests.detail(kwh: 2.5, kw: 6.6)))
        await h.runFor(31)
        let state = try await Self.lastState(h)
        #expect(state["phase"] as? String == "charging")
        #expect(state["sessionKw"] as? Double == 6.6)
        #expect(state["sessionMinutes"] as? Int == 10, "session_time 600000 ms")
        #expect(state["floors"] == nil && state["doneKind"] == nil)
    }

    @Test(arguments: [("PENDING_PLUG_OUT", "complete"), ("OVER_STAYED", "overdue")])
    func aDonePushSaysWhichItIs(_ status: String, _ kind: String) async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let inLine = try await Self.lastState(h)
        #expect(inLine["phase"] as? String == "in_line" && inLine["doneKind"] == nil)
        let body = #"{"user_status":{"waitlist":{"state":{"state":"\#(status)","deviceId":16235001,"portNo":1},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
        h.stub.setDefault(.userStatus, .http(200, body: body))
        await h.runFor(31)
        let done = try await Self.lastState(h)
        #expect(done["phase"] as? String == "done")
        #expect(done["doneKind"] as? String == kind)
        #expect(done["sessionKw"] == nil && done["floors"] == nil)
    }

    /// F-98a: charging when the sign-in lapses. The activity is updated ONCE with `signInLapsed`
    /// (not ended), from the last reading (its "Checked" time unchanged), then not again while
    /// nothing changes; signed in again, the next push has no such key.
    @Test func chargingThroughALapsedSignInAndBack() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: BrainLiveReadsTests.chargingInLine))
        h.stub.setDefault(.chargingDetail, .http(200, body: BrainLiveReadsTests.detail(kwh: 2.5, kw: 6.6)))
        await h.runFor(31)
        let charging = try await Self.lastState(h)
        #expect(charging["phase"] as? String == "charging" && charging["signInLapsed"] == nil)
        let checked = charging["checkedAt"] as? Double
        // The session lapses, and signing in again fails.
        h.stub.setDefault(.userStatus, .http(401, body: ""))
        h.stub.setDefault(.login, .http(401, body: ""))
        let before = await BrainLiveReadsTests.liveUpdates(h).count
        await h.runFor(60)
        #expect(await h.runtime.session.isLive == false, "the sign-in lapsed")
        let lapsedPushes = await BrainLiveReadsTests.liveUpdates(h).dropFirst(before)
        #expect(lapsedPushes.count == 1, "one update for the lapse: \(lapsedPushes.count)")
        let ended = await h.pushesSent().filter { $0.token == PushFixtures.activity && $0.event == "end" }
        #expect(ended.isEmpty, "never ended for a lapse")
        let lapsed = try await Self.lastState(h)
        #expect(lapsed["phase"] as? String == "charging" && lapsed["signInLapsed"] as? Bool == true)
        #expect(lapsed["kwh"] as? Double == 2.5 && lapsed["sessionKw"] as? Double == 6.6, "the last known numbers")
        #expect(lapsed["checkedAt"] as? Double == checked, "stamped with the last good read")
        // Nothing changes while lapsed: no further push.
        let quiet = await BrainLiveReadsTests.liveUpdates(h).count
        await h.runFor(600)
        #expect(await BrainLiveReadsTests.liveUpdates(h).count == quiet, "no push without a change")
        // Signed in again: the next push has no `signInLapsed`.
        h.stub.setDefault(.login, StubChargePoint.signInReply(9))
        h.stub.setDefault(.userStatus, .http(200, body: BrainLiveReadsTests.chargingInLine))
        await h.runtime.signInNow(requestId: UUID())
        await h.runFor(31)
        let back = try await Self.lastState(h)
        #expect(back["phase"] as? String == "charging" && back["signInLapsed"] == nil, "absent again")
    }

    /// ChargePoint's session reading has no power: the brain's own read of the session stands in.
    @Test func thePowerFallsBackToTheBrainsOwnRead() throws {
        let unread = CpCharging(sessionId: 7, powerKw: nil, energyKwh: 2.5, minutes: nil, canStop: true,
                                miles: nil, seconds: nil, vehicle: nil, charger: "MG - 29 P3")
        let site = CpLocation(name: "Building 3", address: "", deviceIds: [16_235_001],
                              bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: site,
                            now: nil, waitlist: .notQueued, charging: unread, autoOn: false)
        let view = BrainPhoneView(state: state, display: cpSnapshot(state, email: nil, checkedAt: ""), observedAt: t0)
            .withPower(ChargingPower(kw: 5.9, moveBy: nil, slowed: false, slowedKw: nil), note: nil)
        #expect(view.liveContent?.sessionKw == 5.9)
    }

    /// QA-73: the new numbers are quiet updates (priority 5), as kWh already is: the session's
    /// power and length while charging, the levels' plug counts while in line. A level appearing
    /// or going, or any other change, stays a visible (urgent) one.
    @Test func theNewNumbersAreQuietUpdates() {
        typealias R = AccountRuntime
        let p2 = CpFloor(level: "P2", free: 1, total: 12), p3 = CpFloor(level: "P3", free: 0, total: 14)
        var inLine = CpLiveContent(phase: .inLine, word: "In line", place: 3, chargers: 43, site: "B3", autoOn: true)
        inLine.floors = [p2, p3]
        var counts = inLine; counts.floors = [CpFloor(level: "P2", free: 4, total: 12), p3]
        #expect(R.onlyNumbersDiffer(shown: inLine, counts), "a level's count moved: quiet")
        var levels = inLine; levels.floors = [p2]
        #expect(!R.onlyNumbersDiffer(shown: inLine, levels), "a level went: visible")
        var place = counts; place.place = 2
        #expect(!R.onlyNumbersDiffer(shown: inLine, place), "the place moved: visible")
        var charging = CpLiveContent(phase: .charging, word: "Charging", site: "B3", kwh: 2.5, autoOn: false)
        charging.sessionKw = 6.6; charging.sessionMinutes = 10
        var later = charging; later.kwh = 3.1; later.sessionKw = 6.2; later.sessionMinutes = 15
        #expect(R.onlyNumbersDiffer(shown: charging, later), "the session's numbers: quiet")
        var unstoppable = later; unstoppable.canStop = false
        #expect(!R.onlyNumbersDiffer(shown: charging, unstoppable), "Stop ↔ Open app is a key change: visible (F-99a)")
        var lapsed = later; lapsed.signInLapsed = true
        #expect(!R.onlyNumbersDiffer(shown: charging, lapsed), "a lapse is visible")
    }

    // MARK: - The golden content states (for the iPhone lane)

    static func golden(_ name: String) throws -> NSDictionary {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/push/\(name).json")
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
    }

    static let chargingCard: CpLiveContent = {
        var content = CpLiveContent(phase: .charging, word: "Charging", level: "P3", charger: "MG-29", site: "Building 3",
                                    kwh: 2.5, autoOn: false, checkedAt: Date(timeIntervalSinceReferenceDate: 817_999_400))
        content.sessionKw = 6.6; content.sessionMinutes = 10; content.signInLapsed = true
        return content
    }()

    static let inLineCard: CpLiveContent = {
        var content = CpLiveContent(phase: .inLine, word: "In line", place: 3, chargers: 43, site: "Building 3",
                                    autoOn: true)
        content.floors = [CpFloor(level: "P2", free: 3, total: 12), CpFloor(level: "P3", free: 0, total: 14)]
        content.lineKind = CpLiveLineKind.blocked.rawValue
        return content
    }()

    /// Byte for byte what APNs carries (`content-state`), as the golden fixtures, and decoded back.
    @Test(arguments: ["content-state-charging", "content-state-in-line"])
    func theNewFieldsGoOutAsTheGoldenFixtures(_ name: String) async throws {
        let content = name == "content-state-charging" ? Self.chargingCard : Self.inLineCard
        let h = try await BrainPushSendTests.ready(BrainPushSendTests.phone)
        defer { h.cleanup() }
        await h.center.enqueue(.liveUpdate(content, alert: nil, urgent: true), for: PushFixtures.deviceA)
        await h.center.drain()
        let push = try #require(h.apns.sent.first)
        let state = try #require(push.aps["content-state"] as? NSDictionary)
        #expect(state == (try Self.golden(name)), "\(name)")
        #expect(try push.contentState() == content)
    }

    // MARK: - F-98b: the phone builds what the brain pushes

    /// Each case: a phone view (`phone`, as the snapshot sends it) and the content the brain pushes
    /// for it (`live`, origin aside). HearthKit's `CpCardParityTests` builds its own content from the
    /// same `phone` and must get `live`. `BRAIN_WRITE_PHONE_LIVE=1` rewrites them.
    static func parityCases() -> [(String, BrainPhoneView)] {
        let site = CpLocation(name: "Building 3", address: "", deviceIds: [16_235_001],
                              bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
        let account = cpAccount(hasSession: true, expired: false)
        let offer = CpOffer(deviceId: 16_235_001, port: 1, charger: "MG - 29 P3", untilMs: 0)
        func line(_ status: String, snoozes: Int? = nil) -> CpState {
            CpState(signedOut: false, account: account, location: site, now: nil,
                    waitlist: .inLine(place: 3, state: status, stations: 43, offer: offer, auto: true),
                    charging: nil, autoOn: true,
                    floors: [CpFloor(level: "P2", free: 3, total: 12), CpFloor(level: "P3", free: 0, total: 14)],
                    snoozesLeft: snoozes)
        }
        func charging(power: Double?, signedOut: Bool = false, canStop: Bool = true) -> CpState {
            CpState(signedOut: signedOut, account: signedOut ? cpAccount(hasSession: false, expired: false) : account,
                    location: site, now: nil, waitlist: .notQueued,
                    charging: CpCharging(sessionId: 7, powerKw: power, energyKwh: 2.5, minutes: power == nil ? nil : 10,
                                         canStop: canStop, miles: nil, seconds: nil, vehicle: nil, charger: "MG - 29 P3"),
                    autoOn: false)
        }
        func view(_ state: CpState) -> BrainPhoneView {
            BrainPhoneView(state: state, display: cpSnapshot(state, email: "person@example.invalid", checkedAt: "9:00 AM"),
                           observedAt: t0).stamped(t0.addingTimeInterval(5))
        }
        let brainPower = ChargingPower(kw: 5.9, moveBy: nil, slowed: false, slowedKw: nil)
        return [
            ("in-line-floors", view(line("WAITING"))),
            ("blocked", view(line("BLOCKED"))),
            ("overdue", view(line("OVER_STAYED"))),
            ("charging", view(charging(power: 6.6)).withPower(ChargingPower(kw: 6.6, moveBy: nil, slowed: false, slowedKw: nil),
                                                                note: nil)),
            ("charging-kw-only", view(charging(power: nil)).withPower(brainPower, note: nil)),
            ("charging-lapsed", view(charging(power: 6.6, signedOut: true)).withSignInLapsed(true)),
            ("charging-lapsed-signed-in", view(charging(power: 6.6)).withSignInLapsed(true)),
            ("charging-unstoppable", view(charging(power: 6.6, canStop: false))),
            ("held-snooze-failed", view(line("PENDING_PLUG_IN", snoozes: 1)).withAutoSnoozeFailed(true)),
        ]
    }

    @Test func thePhoneViewsAndTheirPushesAreTheParityFixtures() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/phone-live")
        let write = ProcessInfo.processInfo.environment["BRAIN_WRITE_PHONE_LIVE"] == "1"
        if write { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        for (name, view) in Self.parityCases() {
            let live = try #require(cpLiveContent(view.state, checkedAt: view.observedAt, updatedAt: view.updatedAt,
                                                  offerExcluded: view.offerExcluded, portNote: view.display.portNote,
                                                  sessionKw: view.sessionKw, signInLapsed: view.signInLapsed,
                                                  autoSnoozeFailed: view.autoSnoozeFailed), "\(name)")
            let phone = try JSONSerialization.jsonObject(with: BrainJSON.encoder(timeZone: losAngeles).encode(PhoneJSON(view: view)))
            let liveObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(live))
            let pair: NSDictionary = ["phone": phone, "live": liveObject]
            let url = folder.appendingPathComponent("\(name).json")
            if write {
                try JSONSerialization.data(withJSONObject: pair, options: [.prettyPrinted, .sortedKeys]).write(to: url)
            } else {
                let kept = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary, "\(name)")
                #expect(kept == pair, "\(name): the committed fixture is the brain's")
            }
        }
    }

    /// F-99a: the brain feeds the one key rule the same input as the phone: "Snooze now" first on
    /// its card, and the Live Activity says the snooze failed.
    @Test func aFailedAutoSnoozePutsSnoozeNowFirstOnTheBrainsCardToo() throws {
        let (_, view) = try #require(Self.parityCases().first { $0.0 == "held-snooze-failed" })
        #expect(view.display.keys.first?.label == "Snooze now", "\(view.display.keys.map(\.label))")
        #expect(view.liveContent?.autoSnoozeFailed == true)
        let phone = try #require(try JSONSerialization.jsonObject(
            with: BrainJSON.encoder(timeZone: losAngeles).encode(PhoneJSON(view: view))) as? [String: Any])
        #expect(phone["autoSnoozeFailed"] as? Bool == true)
    }

    // MARK: - The phone card

    @Test func theCardSaysItsHeroKindAndItsOneAction() async throws {
        var seen: [String: CpSnapshot] = [:]
        for name in ["not-queued", "waiting-3", "accept-pending", "charging"] {
            let served = try await S.serve(try S.phase(name))
            seen[name] = try S.decode(JSONSerialization.data(withJSONObject: served.phone)).display
        }
        #expect(seen["not-queued"]?.answerKind == .count && seen["not-queued"]?.primary == .join)
        #expect(seen["waiting-3"]?.answerKind == .count && seen["waiting-3"]?.primaryAction == nil, "keys: no action")
        #expect(seen["accept-pending"]?.answerKind == .words && seen["accept-pending"]?.primaryAction == nil)
        #expect(seen["charging"]?.answerKind == .count && seen["charging"]?.primaryAction == nil)
    }

    @Test func everyChargerExcludedIsItsOwnAction() throws {
        let site = CpLocation(name: "Building 3", address: "", deviceIds: [16_235_001],
                              bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
        let state = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: site,
                            now: CpNow(free: 3, inUse: 1, offline: 0, stations: 4), waitlist: .notQueued,
                            charging: nil, autoOn: false)
        let view = BrainPhoneView(state: state, display: cpSnapshot(state, email: nil, checkedAt: ""), observedAt: t0)
        #expect(view.display.primary == .join)
        let zero = view.withZeroIncluded(true)
        #expect(zero.display.actionLabel == cpExcludedChargersActionLabel)
        #expect(zero.display.primary == .excludedChargers)
    }
}
