import Foundation
import Testing
@testable import HearthCore

/// QA-73 (F-97, brain 0.3.40): the structured fields the unified ChargePoint card draws from, so no
/// phone reads a word to decide a layout or a key.
/// - The Live Activity content: `floors` (in line), `sessionKw` / `sessionMinutes` (charging) and
///   `doneKind` (done: "complete" | "overdue", from one table as `holdKind`).
/// - The widget card: `primaryAction` (the one action when there are no keys) and `heroKind`.
/// Every field is optional and ABSENT (never null) when it doesn't apply; older phones decode the
/// new payloads unchanged, and newer phones decode older ones. (These read the encoded JSON.)
@Suite struct CpCardFieldsTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let site = CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                 bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
    static let floors = [CpFloor(level: "P2", free: 3, total: 12), CpFloor(level: "P3", free: 0, total: 14),
                         CpFloor(level: "P4", free: 5, total: 17)]
    static let session = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 42, canStop: true,
                                    miles: nil, seconds: 2520, vehicle: nil, charger: "SEA41 - 29 P3")

    static func state(_ status: String?, charging: CpCharging? = nil, floors: [CpFloor] = Self.floors,
                      place: Int? = 3, signedOut: Bool = false, location: CpLocation? = Self.site,
                      now reading: CpNow? = nil) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: signedOut, account: cpAccount(hasSession: !signedOut, expired: false),
                       location: location, now: reading,
                       waitlist: status.map { .inLine(place: place, state: $0, stations: 43, offer: offer, auto: true) }
                           ?? .notQueued,
                       charging: charging, autoOn: true, floors: floors, snoozesLeft: 1)
    }

    static func json<T: Encodable>(_ value: T?) throws -> [String: Any] {
        let value = try #require(value)
        return try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    // MARK: - floors

    @Test func inLineCarriesTheSitesLevels() throws {
        let content = try #require(cpLiveContent(Self.state("WAITING")))
        #expect(content.phase == .inLine)
        #expect(content.floors == Self.floors)
        let object = try Self.json(content)
        let levels = try #require(object["floors"] as? [[String: Any]])
        #expect(levels.count == 3)
        #expect(levels[0]["level"] as? String == "P2" && levels[0]["free"] as? Int == 3 && levels[0]["total"] as? Int == 12)
    }

    @Test func noLevelsNoFloorsKey() throws {
        #expect(try Self.json(cpLiveContent(Self.state("WAITING", floors: [])))["floors"] == nil, "absent, not null")
    }

    @Test(arguments: ["ACCEPT_PENDING", "PENDING_PLUG_IN", "PASS", "PENDING_PLUG_OUT", "OVER_STAYED", "CHARGING_FAULT"])
    func noOtherPhaseCarriesFloors(_ status: String) throws {
        #expect(try Self.json(cpLiveContent(Self.state(status)))["floors"] == nil, "\(status)")
    }

    // MARK: - sessionKw / sessionMinutes

    @Test func chargingCarriesItsPowerAndLength() throws {
        let content = try #require(cpLiveContent(Self.state(nil, charging: Self.session)))
        #expect(content.phase == .charging)
        #expect(content.sessionKw == 6.6 && content.sessionMinutes == 42)
        #expect(content.floors == nil, "charging draws no levels")
        let object = try Self.json(content)
        #expect(object["sessionKw"] as? Double == 6.6 && object["sessionMinutes"] as? Int == 42)
    }

    /// ChargePoint's reading first; without one, the brain's own session read (`sessionKw:`).
    @Test func thePowerFallsBackToTheBrainsReading() throws {
        let unread = CpCharging(sessionId: 7, powerKw: nil, energyKwh: 3.2, minutes: nil, canStop: true,
                                miles: nil, seconds: nil, vehicle: nil, charger: "SEA41 - 29 P3")
        let fallback = try #require(cpLiveContent(Self.state(nil, charging: unread), sessionKw: 5.9))
        #expect(fallback.sessionKw == 5.9)
        let read = try #require(cpLiveContent(Self.state(nil, charging: Self.session), sessionKw: 5.9))
        #expect(read.sessionKw == 6.6, "ChargePoint's own reading wins")
        let none = try Self.json(cpLiveContent(Self.state(nil, charging: unread)))
        #expect(none["sessionKw"] == nil && none["sessionMinutes"] == nil, "absent when not known")
    }

    @Test(arguments: ["WAITING", "ACCEPT_PENDING", "PENDING_PLUG_IN", "PENDING_PLUG_OUT"])
    func noOtherPhaseCarriesSessionNumbers(_ status: String) throws {
        let object = try Self.json(cpLiveContent(Self.state(status), sessionKw: 5.9))
        #expect(object["sessionKw"] == nil && object["sessionMinutes"] == nil, "\(status)")
    }

    // MARK: - doneKind

    @Test(arguments: [("PENDING_PLUG_OUT", "complete"), ("OVER_STAYED", "overdue")])
    func eachDoneStateSaysWhichItIs(_ status: String, _ kind: String) throws {
        let content = try #require(cpLiveContent(Self.state(status)))
        #expect(content.phase == .done)
        #expect(try Self.json(content)["doneKind"] as? String == kind)
        #expect(content.done?.rawValue == kind)
    }

    @Test(arguments: ["WAITING", "ACCEPT_PENDING", "PENDING_PLUG_IN", "CHARGING_FAULT", "PASS"])
    func noOtherPhaseCarriesADoneKind(_ status: String) throws {
        #expect(try Self.json(cpLiveContent(Self.state(status)))["doneKind"] == nil, "\(status)")
    }

    /// One table drives both the phase and the kind, as `cpLiveHoldStatuses` does.
    @Test func everyDoneStatusComesFromTheOneTable() throws {
        #expect(Set(cpLiveDoneStatuses.keys) == ["PENDING_PLUG_OUT", "OVER_STAYED"])
        for (status, kind) in cpLiveDoneStatuses {
            #expect(cpLivePhase(status: status, charging: false) == .done, "\(status)")
            #expect(CpLiveDoneKind.of(status: status) == kind)
        }
        for status in ["WAITING", "ACCEPT_PENDING", "PASS", "PENDING_PLUG_IN", "CHARGING", "SOMETHING_NEW"] {
            #expect(cpLivePhase(status: status, charging: false) != .done, "\(status)")
            #expect(CpLiveDoneKind.of(status: status) == nil)
        }
    }

    @Test func anUnknownDoneKindReadsAsComplete() throws {
        var object = try Self.json(cpLiveContent(Self.state("OVER_STAYED")))
        object["doneKind"] = "somethingNew"
        let decoded = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.phase == .done && decoded.done == .complete, "unknown reads as complete")
        object["doneKind"] = nil
        let absent = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(absent.done == nil, "absent stays absent (an older brain)")
    }

    // MARK: - lineKind (F-98a)

    @Test(arguments: [("PENDING", "pending"), ("BLOCKED", "blocked"), ("UNKNOWN", "unknown")])
    func eachOtherLineSaysWhichItIs(_ status: String, _ kind: String) throws {
        let content = try #require(cpLiveContent(status == "PENDING" ? Self.card("PENDING") : Self.state(status)))
        #expect(content.phase == .inLine, "\(status)")
        #expect(try Self.json(content)["lineKind"] as? String == kind)
        #expect(content.line?.rawValue == kind)
    }

    @Test func plainWaitingHasNoLineKind() throws {
        let content = try #require(cpLiveContent(Self.state("WAITING")))
        #expect(content.phase == .inLine)
        #expect(try Self.json(content)["lineKind"] == nil, "absent, not null")
        #expect(content.line == nil)
    }

    @Test(arguments: ["ACCEPT_PENDING", "PENDING_PLUG_IN", "PASS", "PENDING_PLUG_OUT", "CHARGING_FAULT"])
    func noOtherPhaseHasALineKind(_ status: String) throws {
        #expect(try Self.json(cpLiveContent(Self.state(status)))["lineKind"] == nil, "\(status)")
    }

    /// One table, read by both the kind and nothing else that could drift: every in-line status
    /// but WAITING is in it, and every status in it is in line.
    @Test func everyLineKindComesFromTheOneTable() throws {
        #expect(Set(cpLiveLineStatuses.keys) == ["PENDING", "BLOCKED", "UNKNOWN"])
        for (status, kind) in cpLiveLineStatuses {
            #expect(cpLivePhase(status: status, charging: false) == .inLine, "\(status)")
            #expect(CpLiveLineKind.of(status: status) == kind)
        }
        #expect(CpLiveLineKind.of(status: "WAITING") == nil)
    }

    @Test func anUnknownLineKindReadsAsPlainInLine() throws {
        var object = try Self.json(cpLiveContent(Self.state("BLOCKED")))
        object["lineKind"] = "somethingNew"
        let decoded = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.phase == .inLine && decoded.line == nil, "plain in line")
    }

    // MARK: - signInLapsed (F-98a)

    /// Charging when the sign-in lapses: the content is still built (Charging, with the warning),
    /// from the last reading, its "Checked" time the last good read's. Signed in again: absent.
    @Test func chargingWithTheSignInLapsedStillShowsTheSession() throws {
        let checked = Self.now.addingTimeInterval(-600)
        let lapsed = try #require(cpLiveContent(Self.state(nil, charging: Self.session, signedOut: true),
                                                checkedAt: checked, updatedAt: Self.now))
        #expect(lapsed.phase == .charging)
        #expect(lapsed.signInLapsed == true)
        #expect(lapsed.kwh == 3.2 && lapsed.sessionKw == 6.6, "the last known numbers")
        #expect(lapsed.checkedAt == checked, "stamped with the last good read, never as fresh")
        #expect(try Self.json(lapsed)["signInLapsed"] as? Bool == true)
        let restored = try #require(cpLiveContent(Self.state(nil, charging: Self.session), checkedAt: Self.now))
        #expect(restored.signInLapsed == nil)
        #expect(try Self.json(restored)["signInLapsed"] == nil, "absent once signed in again")
        #expect(!restored.showsSame(as: lapsed), "each transition is a change (one update each way)")
        // The same lapsed state again draws the same: no update for it.
        let again = try #require(cpLiveContent(Self.state(nil, charging: Self.session, signedOut: true),
                                               checkedAt: checked, updatedAt: Self.now))
        #expect(again.showsSame(as: lapsed))
    }

    /// Only charging survives a lapsed sign-in: every other phase still shows nothing (as before).
    @Test(arguments: ["WAITING", "ACCEPT_PENDING", "PENDING_PLUG_IN", "PENDING_PLUG_OUT"])
    func noOtherPhaseIsShownSignedOut(_ status: String) throws {
        #expect(cpLiveContent(Self.state(status, signedOut: true)) == nil, "\(status)")
    }

    /// The decision follows: charging → lapsed is one update (not an end), lapsed again is none,
    /// and signed in again is one update.
    @Test func theActivityIsUpdatedOnceEachWayNotEnded() throws {
        let checked = Self.now.addingTimeInterval(-600)
        let live = try #require(cpLiveContent(Self.state(nil, charging: Self.session), checkedAt: checked))
        let lapsedState = Self.state(nil, charging: Self.session, signedOut: true)
        guard case .update(let lapsed, _) = cpLiveDecide(lapsedState, origin: "", current: live, canStart: true,
                                                          offerAlert: false, checkedAt: checked) else {
            Issue.record("a lapse updates the activity"); return
        }
        #expect(lapsed.signInLapsed == true)
        #expect(cpLiveDecide(lapsedState, origin: "", current: lapsed, canStart: true, offerAlert: false,
                             checkedAt: checked) == .none, "no further update while nothing changes")
        guard case .update(let back, _) = cpLiveDecide(Self.state(nil, charging: Self.session), origin: "",
                                                        current: lapsed, canStart: true, offerAlert: false,
                                                        checkedAt: Self.now) else {
            Issue.record("signed in again updates it"); return
        }
        #expect(back.signInLapsed == nil)
    }

    // MARK: - F-98b: a lapse's stale date, its cap, and the warning until a good read

    /// While lapsed the card goes stale 30 min after the LAST GOOD READ, never the lapse's own time.
    @Test func aLapsedCardGoesStaleFromItsLastGoodRead() throws {
        let checked = Self.now.addingTimeInterval(-600)
        let lapsed = try #require(cpLiveContent(Self.state(nil, charging: Self.session, signedOut: true),
                                                checkedAt: checked, updatedAt: Self.now))
        #expect(lapsed.activityStaleDate == checked.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS))
        let live = try #require(cpLiveContent(Self.state(nil, charging: Self.session), checkedAt: checked, updatedAt: Self.now))
        #expect(live.activityStaleDate == Self.now.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS), "unchanged otherwise")
    }

    /// 60 min with no good reading while lapsed: the card ends (`cpLiveDecide` → end, not kept).
    @Test func aLapseNeverKeepsACardPastTheCap() throws {
        let checked = Self.now
        let lapsedState = Self.state(nil, charging: Self.session, signedOut: true)
        let shown = try #require(cpLiveContent(lapsedState, checkedAt: checked))
        let early = Self.now.addingTimeInterval(CP_LIVE_LAPSE_CAP_SECONDS - 1)
        #expect(cpLiveContent(lapsedState, checkedAt: checked, now: early)?.signInLapsed == true)
        let late = Self.now.addingTimeInterval(CP_LIVE_LAPSE_CAP_SECONDS)
        #expect(cpLiveContent(lapsedState, checkedAt: checked, now: late) == nil)
        #expect(cpLiveDecide(lapsedState, origin: "", current: shown, canStart: true, offerAlert: false,
                             checkedAt: checked, now: late) == .end(final: nil), "ended, not kept")
    }

    /// Signed in again but no good reading yet (the caller's `signInLapsed`): the warning stays on
    /// a charging card; any other phase is drawn as usual (never ended for it).
    @Test func theWarningStaysUntilAGoodReading() throws {
        let charging = try #require(cpLiveContent(Self.state(nil, charging: Self.session), signInLapsed: true))
        #expect(charging.signInLapsed == true)
        let inLine = try #require(cpLiveContent(Self.state("WAITING"), signInLapsed: true))
        #expect(inLine.signInLapsed == nil && inLine.phase == .inLine)
    }

    // MARK: - F-98b: one set of status tables

    /// Every known status: the phase, the kinds and the words come from the same tables.
    @Test func everyKnownStatusAgreesAcrossTheTables() throws {
        let known = ["UNKNOWN", "NOT_QUEUED", "WAITING", "PENDING", "ACCEPT_PENDING", "PENDING_PLUG_IN",
                     "DIB_PENDING_PLUG_IN", "PASS", "CHARGING", "CHARGING_FAULT", "DIB_PLUG_OUT", "PENDING_PLUG_OUT",
                     "OVER_STAYED", "BLOCKED"]
        for status in known {
            let phase = cpLivePhase(status: status, charging: false)
            let hold = CpLiveHoldKind.of(status: status), done = CpLiveDoneKind.of(status: status)
            let line = CpLiveLineKind.of(status: status)
            #expect((phase == .held) == (hold != nil), "\(status)")
            #expect((phase == .done) == (done != nil), "\(status)")
            if line != nil { #expect(phase == .inLine, "\(status)") }
            #expect([hold != nil, done != nil, line != nil].filter { $0 }.count <= 1, "\(status): one table at most")
            let headline = cpRailHeadline(status)
            switch hold {
            case .held?: #expect(headline == "On hold")
            case .notCharging?: #expect(headline == "Not charging")
            case .unplugged?: #expect(headline == "Unplugged")
            case nil: break
            }
            switch done {
            case .complete?: #expect(headline == "Complete")
            case .overdue?: #expect(headline == "Overdue")
            case nil: break
            }
            // The live content's word is the rail's state word wherever there is one.
            if status != "NOT_QUEUED", let content = cpLiveContent(Self.state(status)) {
                #expect(content.word == (headline ?? (content.phase == .charging ? "Charging" : "In line")), "\(status)")
            }
        }
    }

    /// UNKNOWN in line uses the words a plain line uses: no new copy for it.
    @Test func anUnknownLineUsesThePlainLinesWords() throws {
        let unknown = try #require(cpLiveContent(Self.state("UNKNOWN")))
        let waiting = try #require(cpLiveContent(Self.state("WAITING")))
        #expect(unknown.word == waiting.word && unknown.unitLine == waiting.unitLine && unknown.hero == waiting.hero)
        #expect(unknown.goToLabel == waiting.goToLabel && unknown.keys == waiting.keys)
        #expect(cpRailHeadline("UNKNOWN") == nil, "the widget adds no word for it either")
    }

    // MARK: - canStop (F-99a)

    /// Present (false) only while a session ChargePoint can't stop is live; the card's keys read the
    /// same `canStop` (Open app instead of Stop).
    @Test func aSessionThatCantBeStoppedSaysSo() throws {
        let unstoppable = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 42, canStop: false,
                                     miles: nil, seconds: nil, vehicle: nil, charger: "SEA41 - 29 P3")
        let content = try #require(cpLiveContent(Self.state(nil, charging: unstoppable)))
        #expect(content.canStop == false)
        #expect(try Self.json(content)["canStop"] as? Bool == false)
        let card = cpSnapshot(Self.state(nil, charging: unstoppable), email: nil, checkedAt: "", now: Self.now)
        #expect(!card.keys.contains { $0.command == "stop" }, "the card offers no Stop either")
        let stoppable = try #require(cpLiveContent(Self.state(nil, charging: Self.session)))
        #expect(try Self.json(stoppable)["canStop"] == nil, "absent when it can be stopped")
        for status in ["WAITING", "ACCEPT_PENDING", "PENDING_PLUG_OUT"] {
            #expect(try Self.json(cpLiveContent(Self.state(status)))["canStop"] == nil, "\(status): no session")
        }
    }

    // MARK: - autoSnoozeFailed (F-99a)

    /// The one source (`cpAutoSnoozeFailed`) feeds both the card's "Snooze now" first and the Live
    /// Activity's field: present (true) only on the hold whose snooze failed.
    @Test func aFailedAutoSnoozeIsSaidOnTheHold() throws {
        let held = Self.state("PENDING_PLUG_IN")
        guard case .inLine(_, _, _, let offer?, _) = held.waitlist else { Issue.record("no offer"); return }
        let armed = cpResumeRun(CpRun(), nil, 0)
        let failed = cpRecordAutoFailure(armed, "PENDING_PLUG_IN", offer.untilMs, "snooze refused")
        #expect(cpAutoSnoozeFailed(run: failed, waitlist: held.waitlist))
        #expect(!cpAutoSnoozeFailed(run: armed, waitlist: held.waitlist), "no failure kept")
        #expect(!cpAutoSnoozeFailed(run: failed, waitlist: Self.state("WAITING").waitlist), "not that hold")
        let content = try #require(cpLiveContent(held, autoSnoozeFailed: true))
        #expect(content.autoSnoozeFailed == true)
        #expect(try Self.json(content)["autoSnoozeFailed"] as? Bool == true)
        #expect(try Self.json(cpLiveContent(held))["autoSnoozeFailed"] == nil, "absent otherwise")
        #expect(try Self.json(cpLiveContent(Self.state("WAITING"), autoSnoozeFailed: true))["autoSnoozeFailed"] == nil,
                "never outside an offer or a hold")
        #expect(cpSnoozeNowFirst(cpSnapshot(held, email: nil, checkedAt: "", now: Self.now).keys).first?.label == "Snooze now")
    }

    // MARK: - Old phones, new brains (and the other way)

    /// A phone from before 0.3.40 decodes the new payload exactly as before (its ContentState, the
    /// 0.3.39 `CpLiveContent`, mirrored field for field, ignores the new keys); and a new phone
    /// decodes an older brain's payload, with the new fields nil.
    @Test(arguments: ["WAITING", "BLOCKED", "OVER_STAYED", "CHARGING", "CHARGING-lapsed", "CHARGING-unstoppable"])
    func oldPhonesDecodeTheNewContentUnchanged(_ status: String) throws {
        let state = status == "CHARGING" ? Self.state(nil, charging: Self.session)
            : status == "CHARGING-lapsed" ? Self.state(nil, charging: Self.session, signedOut: true)
            : status == "CHARGING-unstoppable" ? Self.state(nil, charging: CpCharging(
                sessionId: 7, powerKw: 6.6, energyKwh: 3.2, minutes: 42, canStop: false, miles: nil, seconds: nil,
                vehicle: nil, charger: "SEA41 - 29 P3")) : Self.state(status)
        let content = try #require(cpLiveContent(state, origin: "o", checkedAt: Self.now, updatedAt: Self.now))
        let data = try JSONEncoder().encode(content)
        let old = try JSONDecoder().decode(LiveContentBefore040.self, from: data)
        #expect(old.phase == content.phase && old.word == content.word && old.place == content.place)
        #expect(old.chargers == content.chargers && old.kwh == content.kwh && old.deadline == content.deadline)
        #expect(old.site == content.site && old.origin == content.origin && old.updatedAt == content.updatedAt)
        var bare = try Self.json(content)
        for key in ["floors", "sessionKw", "sessionMinutes", "doneKind", "lineKind", "signInLapsed", "canStop", "autoSnoozeFailed"] { bare[key] = nil }
        let again = try JSONDecoder().decode(CpLiveContent.self, from: JSONSerialization.data(withJSONObject: bare))
        #expect(again.phase == content.phase && again.word == content.word)
        #expect(again.floors == nil && again.sessionKw == nil && again.sessionMinutes == nil && again.doneKind == nil)
        #expect(again.canStop == nil && again.autoSnoozeFailed == nil)
    }

    // MARK: - The payload stays inside ActivityKit's limit

    /// The worst case: 6 levels with long names, every other field at its longest, a long origin.
    /// It stays inside the content's budget (3,072 B), so inside ActivityKit's 4 KB.
    @Test func theWorstCaseFitsTheBudget() throws {
        let six = (1...6).map { CpFloor(level: "Level P\($0) North", free: 999, total: 999) }
        var content = try #require(cpLiveContent(Self.state("WAITING", floors: six), origin: String(repeating: "A", count: 600),
                                                 checkedAt: Self.now, updatedAt: Self.now,
                                                 portNote: CpPortNote(String(repeating: "x", count: 60), slowed: true)))
        content.sessionKw = 19.2; content.sessionMinutes = 9999; content.doneKind = CpLiveDoneKind.overdue.rawValue
        content.holdKind = CpLiveHoldKind.notCharging.rawValue; content.offerExcluded = true
        content.lineKind = CpLiveLineKind.unknown.rawValue; content.signInLapsed = true; content.canStop = false
        content.autoSnoozeFailed = true
        content.pendingStep = CpLiveStep(kind: "snooze", token: String(repeating: "t", count: 64))
        content.stepUntil = Self.now; content.stepRevision = 99
        content.level = "Level P6 North"; content.charger = "SEA41 - 129 P6"; content.kwh = 99.99
        let size = content.encodedSize
        print("QA73 worst-case ContentState: \(size) B (budget \(CpLiveContent.payloadBudgetBytes), limit \(CpLiveContent.payloadLimitBytes))")
        #expect(size <= CpLiveContent.payloadBudgetBytes, "\(size) B")
        #expect(content.floors?.count == 6, "all six levels kept")
        #expect(content.origin.count == 600, "the origin kept: the keys still work")
    }

    // MARK: - The widget card: primaryAction and heroKind

    @Test(arguments: [
        ("idle", CpPrimaryAction.join), ("unread", .join), ("noSite", .location), ("signedOut", .signIn),
        ("signedOutCharging", .signIn),
    ])
    func aCardWithNoKeysSaysItsOneAction(_ name: String, _ action: CpPrimaryAction) throws {
        let snap = cpSnapshot(Self.card(name), email: "driver@example.com", checkedAt: "9:41 AM", now: Self.now)
        #expect(snap.keys.isEmpty, "\(name)")
        #expect(snap.primary == action, "\(name)")
        #expect(try Self.json(snap)["primaryAction"] as? String == action.rawValue)
        #expect(snap.actionLabel == action.label, "the words come from the same table")
    }

    @Test(arguments: ["WAITING", "ACCEPT_PENDING", "PENDING_PLUG_IN", "PASS", "PENDING_PLUG_OUT", "OVER_STAYED",
                      "CHARGING_FAULT"])
    func aCardWithKeysHasNoPrimaryAction(_ status: String) throws {
        let snap = cpSnapshot(Self.state(status), email: "driver@example.com", checkedAt: "9:41 AM", now: Self.now)
        #expect(!snap.keys.isEmpty)
        #expect(try Self.json(snap)["primaryAction"] == nil, "\(status): absent, not null")
    }

    @Test(arguments: [
        ("idle", CpHeroKind.count), ("unread", .count), ("noSite", .words), ("signedOut", .words),
        ("WAITING", .count), ("WAITING-noPlace", .words), ("ACCEPT_PENDING", .words), ("PENDING_PLUG_IN", .words),
        ("PASS", .words), ("PENDING_PLUG_OUT", .words), ("OVER_STAYED", .words), ("CHARGING_FAULT", .words),
        ("BLOCKED", .words), ("charging", .count), ("PENDING", .time), ("PENDING-soon", .words),
    ])
    func everyHeroSaysWhatItIs(_ name: String, _ kind: CpHeroKind) throws {
        let snap = cpSnapshot(Self.card(name), email: "driver@example.com", checkedAt: "9:41 AM", now: Self.now)
        #expect(snap.answerKind == kind, "\(name): \(snap.bigAnswer)")
        #expect(try Self.json(snap)["heroKind"] as? String == kind.rawValue)
        // The kind agrees with the hero's characters, the check it replaces: a count has no letter.
        #expect((kind == .count) == !snap.bigAnswer.contains(where: \.isLetter), "\(name): \(snap.bigAnswer)")
    }

    /// The reading overlays that change the hero change its kind with it: an aged place reads
    /// "In line" (words); an elapsed offer reads "—" (a count's dash) and gets keys (no action).
    @Test func theOverlaysKeepTheKindWithTheHero() throws {
        let waiting = Self.state("WAITING")
        let kept = CpStoredReading(CpProviderReading(waitlist: waiting.waitlist), observedAt: Self.now)
        let aged = cpApplyReadingOverlays(cpSnapshot(waiting, email: nil, checkedAt: "", now: Self.now), reading: kept,
                                          failure: nil, providerActionable: true, operationPending: false,
                                          autoArmed: true, signedIn: true, now: Self.now.addingTimeInterval(CP_PLACE_STALE_SECONDS))
        #expect(aged.bigAnswer == "In line" && aged.answerKind == .words)
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(Self.now.addingTimeInterval(-60).timeIntervalSince1970 * 1000))
        let offered = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: Self.site,
                              now: nil, waitlist: .inLine(place: 1, state: "ACCEPT_PENDING", stations: 43, offer: offer, auto: true),
                              charging: nil, autoOn: true, snoozesLeft: 1)
        let gone = cpApplyReadingOverlays(cpSnapshot(offered, email: nil, checkedAt: "", now: Self.now),
                                          reading: CpStoredReading(CpProviderReading(waitlist: offered.waitlist), observedAt: Self.now),
                                          failure: nil, providerActionable: true, operationPending: false,
                                          autoArmed: true, signedIn: true, now: Self.now)
        #expect(gone.bigAnswer == "—" && gone.answerKind == .count)
        #expect(!gone.keys.isEmpty && gone.primaryAction == nil)
    }

    @Test func oldPhonesDecodeTheNewCardUnchanged() throws {
        let snap = cpSnapshot(Self.card("idle"), email: "driver@example.com", checkedAt: "9:41 AM", now: Self.now)
        var object = try Self.json(snap)
        #expect(object["primaryAction"] != nil && object["heroKind"] != nil)
        // A new phone reads an older brain's card (no such keys): both nil, everything else as is.
        object["primaryAction"] = nil; object["heroKind"] = nil
        let old = try JSONDecoder().decode(CpSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.primary == nil && old.answerKind == nil && old.bigAnswer == snap.bigAnswer)
        // An unknown kind (a later brain) never fails the card.
        object["primaryAction"] = "somethingNew"; object["heroKind"] = "somethingNew"
        let later = try JSONDecoder().decode(CpSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(later.primary == nil && later.answerKind == nil && later.actionLabel == snap.actionLabel)
    }

    /// The fixture states by name.
    static func card(_ name: String) -> CpState {
        let reading = CpNow(free: 12, inUse: 70, offline: 4, stations: 43)
        switch name {
        case "idle": return state(nil, now: reading)
        case "unread": return state(nil)
        case "noSite": return state(nil, location: nil)
        case "signedOut": return state(nil, signedOut: true)
        case "signedOutCharging": return state(nil, charging: session, signedOut: true)
        case "charging": return state(nil, charging: session)
        case "WAITING-noPlace": return state("WAITING", place: nil)
        case "PENDING": return pending(startMs: Int64(now.addingTimeInterval(3600).timeIntervalSince1970 * 1000))
        case "PENDING-soon": return pending(startMs: 0)
        default: return state(name)
        }
    }

    static func pending(startMs: Int64) -> CpState {
        let offer = CpOffer(deviceId: 0, port: 0, charger: "", untilMs: 0, startMs: startMs)
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false), location: site, now: nil,
                       waitlist: .inLine(place: nil, state: "PENDING", stations: 43, offer: offer, auto: false),
                       charging: nil, autoOn: false)
    }
}

/// `CpLiveContent` as 0.3.39 shipped it: the fields a phone from before 0.3.40 decodes.
private struct LiveContentBefore040: Decodable {
    var phase: CpLivePhase
    var word: String
    var place: Int?
    var chargers: Int?
    var deadline: Date?
    var level: String?
    var charger: String?
    var site: String
    var snoozesLeft: Int?
    var kwh: Double?
    var autoOn: Bool
    var origin: String
    var checkedAt: Date?
    var updatedAt: Date?
    var pendingStep: CpLiveStep?
    var stepUntil: Date?
    var stepRevision: Int?
    var offerExcluded: Bool?
    var portNote: CpPortNote?
    var holdKind: String?
}
