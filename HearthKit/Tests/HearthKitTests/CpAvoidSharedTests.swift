import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// "Avoid shared chargers" and the other port's speed (brain 0.3.9, owner-approved mock
/// 2026-12-12): the snapshot's new settings, Settings' switch row, the Excluded chargers page's
/// shared rows and overrides, Accept offers' "Full speed only", the zero-included key, and the
/// speed line carried from the brain's card to the phone's own Live Activity update.
@Suite("Avoid shared chargers")
struct CpAvoidSharedTests {
    typealias S = CpExcludedChargersTests
    static let zone = TimeZone(identifier: "America/Los_Angeles")!
    static let en = Locale(identifier: "en_US")

    // MARK: - The snapshot's settings

    static let sharedSettings = #","excludedChargers":[29],"avoidShared":true,"includeShared":[16],"fullSpeedOnly":false,"sharedExcluded":[13,14],"sharedCheckedAt":"2026-12-07T09:22:00-08:00","zeroIncluded":false"#

    @Test func theSnapshotSaysWhatAvoidSharedLeavesOut() throws {
        let account = try #require(S.snapshot(settings: Self.sharedSettings).account)
        #expect(account.avoidShared == true)
        #expect(account.includeShared == [16])
        #expect(account.fullSpeedOnly == false)
        #expect(account.sharedExcluded == [13, 14])
        #expect(account.sharedCheckedAt == Date(timeIntervalSince1970: 1_796_664_120))
        #expect(account.zeroIncluded == false)
        #expect(account.effectiveExcluded == [13, 14, 29], "manual ∪ shared")
    }

    @Test func aBrainBeforeAvoidSharedShowsNoNewRows() throws {
        let account = try #require(S.snapshot().account)
        #expect(account.avoidShared == nil, "no switch row")
        #expect(account.fullSpeedOnly == nil, "no Full speed only switch")
        #expect(account.includeShared == [])
        #expect(account.sharedExcluded == [])
        #expect(account.sharedCheckedAt == nil)
        #expect(account.zeroIncluded == false)
        #expect(account.effectiveExcluded == [12, 29], "the manual list alone")
    }

    /// Ruling F-44: brain 0.3.9 ships Full speed only disabled. Its snapshot has Avoid shared but no
    /// `fullSpeedOnly`, so the row is hidden and Accept offers' Save never names the key (the brain
    /// refuses it with 400 `unsupported-setting`).
    @Test func fullSpeedOnlyIsHiddenAndNeverSentWhenTheSnapshotLacksIt() throws {
        let shipping = Self.sharedSettings.replacingOccurrences(of: #","fullSpeedOnly":false"#, with: "")
        let account = try #require(S.snapshot(settings: shipping).account)
        #expect(account.avoidShared == true, "Avoid shared itself still shows")
        #expect(account.fullSpeedOnly == nil, "no Full speed only row")
        for owner in [true, false] {
            let patch = cpAcceptOffersPatch(mode: .rightAway, fullSpeedOnly: owner, opened: account.fullSpeedOnly)
            #expect(patch.fullSpeedOnly == nil)
            #expect(!String(decoding: try patch.body(), as: UTF8.self).contains("fullSpeedOnly"))
        }
    }

    @Test func aSwitchItCannotReadIsNoSwitch() throws {
        let account = try #require(S.snapshot(settings: #","avoidShared":1,"fullSpeedOnly":"yes","includeShared":[0]"#).account)
        #expect(account.avoidShared == nil)
        #expect(account.fullSpeedOnly == nil)
        #expect(account.includeShared == [])
    }

    @Test func theExcludedRowCountsTheSharedOnesToo() throws {
        let account = try #require(S.snapshot(settings: Self.sharedSettings).account)
        #expect(CpExcludedChargersText.rowSubtitle(try #require(account.effectiveExcluded)) == "3 excluded")
    }

    // MARK: - Settings' switch row

    @Test func theSwitchRowSaysWhatItDoes() {
        let monday = Date(timeIntervalSince1970: 1_796_664_120)   // Mon Dec 7 2026, 9:22 AM PST
        #expect(CpAvoidSharedText.rowSubtitle(on: true, leavingOut: 9, checkedAt: monday, locale: Self.en, timeZone: Self.zone)
                == "Leaving out 9 shared chargers · checked Mon")
        #expect(CpAvoidSharedText.rowSubtitle(on: true, leavingOut: 1, checkedAt: monday, locale: Self.en, timeZone: Self.zone)
                == "Leaving out 1 shared charger · checked Mon")
        #expect(CpAvoidSharedText.rowSubtitle(on: true, leavingOut: 0, checkedAt: monday, locale: Self.en, timeZone: Self.zone)
                == "No shared chargers here · checked Mon")
        #expect(CpAvoidSharedText.rowSubtitle(on: true, leavingOut: 2, checkedAt: nil, locale: Self.en, timeZone: Self.zone)
                == "Leaving out 2 shared chargers")
        #expect(CpAvoidSharedText.rowSubtitle(on: true, leavingOut: 0, checkedAt: nil, locale: Self.en, timeZone: Self.zone)
                == "Checking the chargers for shared power")
        #expect(CpAvoidSharedText.rowSubtitle(on: false, leavingOut: 9, checkedAt: monday, locale: Self.en, timeZone: Self.zone)
                == "Shared chargers split power: about 3.3 kW when both ports are busy")
    }

    @Test func theSwitchSendsOnlyItsOwnKey() throws {
        let body = try CpBrainSettingsPatch(avoidShared: true).body()
        #expect(String(decoding: body, as: UTF8.self) == #"{"avoidShared":true}"#)
    }

    // MARK: - Accept offers: Full speed only

    /// Against the value the sheet opened with, not a read that landed while it was open.
    @Test func acceptOffersSendsFullSpeedOnlyOnlyWhenItChangedSinceTheSheetOpened() throws {
        #expect(cpAcceptOffersPatch(mode: .rightAway, fullSpeedOnly: false, opened: false)
                == CpBrainSettingsPatch(acceptMode: .rightAway))
        #expect(cpAcceptOffersPatch(mode: .lastTwoMinutes, fullSpeedOnly: true, opened: false)
                == CpBrainSettingsPatch(acceptMode: .lastTwoMinutes, fullSpeedOnly: true))
        // A read saying true landed while the sheet (opened at false) was open: the owner's true still goes.
        #expect(cpAcceptOffersPatch(mode: .rightAway, fullSpeedOnly: true, opened: false).fullSpeedOnly == true)
        #expect(cpAcceptOffersPatch(mode: .rightAway, fullSpeedOnly: false, opened: true).fullSpeedOnly == false)
        #expect(cpAcceptOffersPatch(mode: .rightAway, fullSpeedOnly: nil, opened: nil)
                == CpBrainSettingsPatch(acceptMode: .rightAway), "an older brain is never sent the key")
        let account = try #require(S.snapshot(settings: Self.sharedSettings).account)
        #expect(account.fullSpeedOnly == false)
        #expect(CpAvoidSharedText.fullSpeedTitle == "Full speed only")
        #expect(CpAvoidSharedText.fullSpeedSubtitle == "Auto snoozes an offer when the other port is in use")
    }

    // MARK: - The Excluded chargers page

    static func shared(_ source: CpBrainShared.Source, kw: Double? = 3.3, at: Date? = nil) -> CpBrainShared {
        CpBrainShared(source: source, measuredAt: at, kw: kw)
    }

    static let measuredAt = Date(timeIntervalSince1970: 1_796_342_400)   // Dec 3 2026, 4 PM PST

    /// P1: 11 plain, 12 manual, 13 and 14 shared (auto-excluded), 16 shared and included by you,
    /// 18 measured (auto-excluded), 19 shared but in the manual list too.
    static let sharedSite: [CpBrainStation] = [
        CpBrainStation(deviceId: 11, name: "SEA41 - 11 P1", level: "P1", ports: 1, maxPowerKw: 6.6, twoPort: false, excluded: false),
        CpBrainStation(deviceId: 12, name: "SEA41 - 12 P1", level: "P1", ports: 1, maxPowerKw: 6.6, twoPort: false, excluded: true),
        CpBrainStation(deviceId: 13, name: "SEA41 - 13 P1", level: "P1", ports: 2, maxPowerKw: 6.6, twoPort: true, excluded: false,
                       shared: shared(.flag), autoExcluded: true),
        CpBrainStation(deviceId: 14, name: "SEA41 - 14 P1", level: "P1", ports: 2, maxPowerKw: 6.6, twoPort: true, excluded: false,
                       shared: shared(.reduced), autoExcluded: true),
        CpBrainStation(deviceId: 16, name: "SEA41 - 16 P1", level: "P1", ports: 2, maxPowerKw: 6.6, twoPort: true, excluded: false,
                       shared: shared(.flag), includedShared: true),
        CpBrainStation(deviceId: 18, name: "SEA41 - 18 P1", level: "P1", ports: 2, maxPowerKw: 6.6, twoPort: false, excluded: false,
                       shared: shared(.measured, kw: 3.3, at: measuredAt), autoExcluded: true),
        CpBrainStation(deviceId: 19, name: "SEA41 - 19 P1", level: "P1", ports: 2, maxPowerKw: 6.6, twoPort: true, excluded: true,
                       shared: shared(.flag)),
    ]

    static func draft(avoidShared: Bool = true, include: [Int64] = []) -> CpExcludedChargersDraft {
        CpExcludedChargersDraft(stations: sharedSite,
                                saved: CpExcludedChargersSaved(excluded: [12, 19], avoidShared: avoidShared, includeShared: include))
    }

    @Test func theJoiningLineCountsWhatAvoidSharedLeavesOut() {
        let draft = Self.draft()
        #expect(draft.joiningLine == "Joining 2 of 7 chargers", "11 and 16; 12/19 manual, 13/14/18 auto")
        #expect(!draft.isIncluded(13) && !draft.isIncluded(18) && draft.isIncluded(16))
        #expect(draft.effectiveExcluded == [12, 13, 14, 18, 19])
        #expect(draft.patch == nil, "nothing changed")
    }

    @Test func withAvoidSharedOffASharedChargerIsAnOrdinaryOne() {
        // As the brain reads it with the switch off: nothing auto-excluded.
        let site = Self.sharedSite.map {
            CpBrainStation(deviceId: $0.deviceId, name: $0.name, level: $0.level, ports: $0.ports, maxPowerKw: $0.maxPowerKw,
                           twoPort: $0.twoPort, excluded: $0.excluded, shared: $0.shared, includedShared: $0.includedShared)
        }
        let draft = CpExcludedChargersDraft(stations: site, saved: CpExcludedChargersSaved(excluded: [12, 19],
                                                                                          includeShared: [16]))
        #expect(draft.joiningLine == "Joining 5 of 7 chargers")
        #expect(draft.caption(Self.sharedSite[2], locale: Self.en, timeZone: Self.zone) == nil, "no auto caption")
        #expect(draft.badge(Self.sharedSite[2]) == CpAvoidSharedText.badge, "the badge shows whenever the data is there")
        #expect(draft.caption(Self.sharedSite[5], locale: Self.en, timeZone: Self.zone) == "Measured · ran at 3.3 kW on Dec 3")
        let off = draft.setting(13, included: false)
        #expect(off.patch == CpBrainSettingsPatch(excludedChargers: [12, 13, 19]), "the manual list, as before")
    }

    @Test func eachSharedRowSaysWhyItIsOnOrOff() {
        let draft = Self.draft()
        let rows = Dictionary(uniqueKeysWithValues: Self.sharedSite.map { ($0.deviceId, $0) })
        #expect(draft.caption(rows[11]!, locale: Self.en, timeZone: Self.zone) == nil)
        #expect(draft.caption(rows[13]!, locale: Self.en, timeZone: Self.zone) == "Auto-excluded · shared power")
        #expect(draft.caption(rows[14]!, locale: Self.en, timeZone: Self.zone) == "Auto-excluded · shared power")
        #expect(draft.caption(rows[16]!, locale: Self.en, timeZone: Self.zone) == "Included by you")
        #expect(draft.caption(rows[18]!, locale: Self.en, timeZone: Self.zone) == "Measured · ran at 3.3 kW on Dec 3")
        #expect(draft.caption(rows[19]!, locale: Self.en, timeZone: Self.zone) == nil, "off by the owner's own list")
        #expect(draft.badge(rows[11]!) == nil)
        #expect(draft.badge(rows[13]!) == "Shared")
        #expect(draft.badge(rows[18]!) == "Shared")
        let twoPort = CpExcludedChargersTests.station(27, "SEA41 - 27 P3", "P3", ports: 2, twoPort: true)
        #expect(draft.badge(twoPort) == "2-port")
        #expect(CpAvoidSharedText.explainer
                == "Shared chargers split one circuit between two ports. When both are in use each gets about half (≈3.3 kW).")
    }

    /// The measured day is the owner's own: the caption is formatted in the time zone it is given
    /// (the app passes the current one), never the machine's. Dec 3, 4 PM in Seattle is already
    /// Dec 4 in UTC and in Auckland.
    @Test func theMeasuredDayIsInTheGivenTimeZone() throws {
        let draft = Self.draft()
        let measured = Self.sharedSite[5]
        #expect(draft.caption(measured, locale: Self.en, timeZone: Self.zone) == "Measured · ran at 3.3 kW on Dec 3")
        #expect(draft.caption(measured, locale: Self.en, timeZone: try #require(TimeZone(identifier: "UTC")))
                == "Measured · ran at 3.3 kW on Dec 4")
        #expect(draft.caption(measured, locale: Self.en, timeZone: try #require(TimeZone(identifier: "Pacific/Auckland")))
                == "Measured · ran at 3.3 kW on Dec 4")
        #expect(CpAvoidSharedText.measured(kw: 3.3, on: Self.measuredAt, locale: Self.en, timeZone: Self.zone)
                == "Measured · ran at 3.3 kW on Dec 3")
    }

    @Test func switchingOnAnAutoExcludedChargerIncludesItByYou() throws {
        let on = Self.draft().setting(13, included: true)
        #expect(on.isIncluded(13))
        #expect(on.caption(Self.sharedSite[2], locale: Self.en, timeZone: Self.zone) == "Included by you")
        #expect(on.joiningLine == "Joining 3 of 7 chargers")
        #expect(on.patch == CpBrainSettingsPatch(includeShared: [13, 16]), "only the overrides change")
        // And off again: auto-excluded once more, never into the manual list.
        let back = on.setting(13, included: false)
        #expect(back.patch == nil)
        let offByYou = Self.draft().setting(16, included: false)
        #expect(offByYou.patch == CpBrainSettingsPatch(includeShared: []))
        #expect(offByYou.caption(Self.sharedSite[4], locale: Self.en, timeZone: Self.zone) == "Auto-excluded · shared power")
    }

    @Test func aSharedChargerInTheManualListComesBackIncludedByYou() {
        let on = Self.draft().setting(19, included: true)
        #expect(on.isIncluded(19))
        #expect(on.patch == CpBrainSettingsPatch(excludedChargers: [12], includeShared: [16, 19]))
    }

    /// Review of #173: on then off again on a shared charger the owner had excluded by hand puts
    /// it back in the manual list, so nothing changed.
    @Test func onThenOffAgainKeepsAManualExclusion() {
        let back = Self.draft().setting(19, included: true).setting(19, included: false)
        #expect(back.patch == nil)
        #expect(!back.isDirty)
        #expect(back.excluded == [12, 19])
        #expect(back.caption(Self.sharedSite[6], locale: Self.en, timeZone: Self.zone) == nil, "off by the owner's own list again")
    }

    @Test func autoExcludedChargersNeverCountTowardTheTwenty() {
        let many = (1...19).map { CpExcludedChargersTests.station(Int64(100 + $0), "SEA41 - \(100 + $0) P9", "P9", excluded: true) }
        let shared = (1...30).map {
            CpBrainStation(deviceId: Int64(200 + $0), name: "SEA41 - \(200 + $0) P8", level: "P8", ports: 2, maxPowerKw: 6.6,
                           twoPort: true, excluded: false, shared: Self.shared(.flag), autoExcluded: true)
        }
        let draft = CpExcludedChargersDraft(stations: many + shared,
                                            saved: CpExcludedChargersSaved(excluded: (1...19).map { Int64(100 + $0) },
                                                                           avoidShared: true, includeShared: []))
        #expect(draft.effectiveExcluded.count == 49)
        #expect(!draft.isTooMany, "19 manual, 30 auto")
        let twenty = draft.setting(201, included: true).setting(201, included: false)
        #expect(!twenty.isTooMany)
        let plain = CpExcludedChargersDraft(stations: many + [CpExcludedChargersTests.station(99, "SEA41 - 99 P9", "P9"),
                                                              CpExcludedChargersTests.station(98, "SEA41 - 98 P9", "P9")],
                                            saved: CpExcludedChargersSaved(excluded: (1...19).map { Int64(100 + $0) },
                                                                           avoidShared: true, includeShared: []))
        #expect(plain.setting(99, included: false).setting(98, included: false).isTooMany, "the manual list's 20 still holds")
    }

    /// The read's own flags are the truth for a charger it lists (#172: the fresh read wins).
    @Test func theFreshReadWinsOverTheSnapshotsOverrides() {
        let draft = CpExcludedChargersDraft(stations: Self.sharedSite,
                                            saved: CpExcludedChargersSaved(excluded: [12, 19], avoidShared: true,
                                                                           includeShared: [13, 77]))
        #expect(!draft.isIncluded(13), "the read says 13 is auto-excluded")
        #expect(draft.isIncluded(16), "the read says 16 is included by you")
        #expect(draft.setting(11, included: false).patch?.includeShared == nil, "the overrides are not sent")
        // 77 is not at the site any more: kept, never dropped by a save that changes the overrides.
        #expect(draft.setting(14, included: true).patch == CpBrainSettingsPatch(includeShared: [14, 16, 77]))
    }

    @Test func anAutoExcludedFlagMeansTheSwitchIsOn() {
        let draft = CpExcludedChargersDraft(stations: Self.sharedSite,
                                            saved: CpExcludedChargersSaved(excluded: [12, 19], avoidShared: false,
                                                                           includeShared: []))
        #expect(draft.avoidShared, "the read's auto-excluded chargers say so")
    }

    @Test func everyChargerOffRefusesTheSave() {
        var draft = Self.draft()
        for id: Int64 in [11, 16] { draft = draft.setting(id, included: false) }
        #expect(draft.isNoneIncluded)
        #expect(draft.patch == nil)
    }

    // MARK: - The page's calls

    final class Brain: @unchecked Sendable {
        let lock = NSLock()
        var account = "sandbox|acc_FAKE0001"
        var excluded: [Int64] = [12, 19]
        var include: [Int64] = [16]
        var saveFail: Error?
        var sent: [CpBrainSettingsPatch] = []
        var cached: [[Int64]] = []

        func stations() -> CpBrainLocationStations {
            lock.lock(); defer { lock.unlock() }
            let list = CpAvoidSharedTests.sharedSite.map { s in
                let included = include.contains(s.deviceId)
                return CpBrainStation(deviceId: s.deviceId, name: s.name, level: s.level, ports: s.ports,
                                      maxPowerKw: s.maxPowerKw, twoPort: s.twoPort, excluded: excluded.contains(s.deviceId),
                                      shared: s.shared,
                                      autoExcluded: s.shared != nil && !included && !excluded.contains(s.deviceId),
                                      includedShared: s.shared != nil && included)
            }
            return CpBrainLocationStations(locationName: "SEA41", checkedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                           stations: list, sharedCheckedAt: CpAvoidSharedTests.measuredAt)
        }

        var calls: CpExcludedChargersCalls {
            CpExcludedChargersCalls(
                account: { self.lock.withLock { self.account } },
                saved: {
                    self.lock.withLock {
                        CpExcludedChargersSaved(excluded: self.excluded, avoidShared: true, includeShared: self.include)
                    }
                },
                stations: { self.stations() },
                save: { patch in
                    try self.lock.withLock {
                        if let saveFail = self.saveFail { throw saveFail }
                        self.sent.append(patch)
                        if let ids = patch.excludedChargers { self.excluded = ids }
                        if let ids = patch.includeShared { self.include = ids }
                    }
                },
                didSave: { ids in self.lock.withLock { self.cached.append(ids) } })
        }
    }

    @Test func aSaveSendsTheOverridesAndTheJoinCountFollows() async throws {
        let brain = Brain()
        let opened = await CpExcludedChargersPageModel.initial.reloaded(brain.calls)
        #expect(opened.draft?.joiningLine == "Joining 2 of 7 chargers")
        let saved = await opened.editing(13, included: true).saving(brain.calls)
        #expect(brain.sent == [CpBrainSettingsPatch(includeShared: [13, 16])])
        #expect(brain.cached == [[12, 14, 18, 19]], "the effective list, for the Join step")
        #expect(saved.notice == "Saved — 4 excluded")
        #expect(saved.draft?.isDirty == false)
        #expect(saved.draft?.isIncluded(13) == true)
        #expect(saved.draft?.caption(Self.sharedSite[2], locale: Self.en, timeZone: Self.zone) == "Included by you")
    }

    @Test func onThenOffAgainThroughThePageSendsNothing() async throws {
        let brain = Brain()
        let opened = await CpExcludedChargersPageModel.initial.reloaded(brain.calls)
        let back = opened.editing(19, included: true).editing(19, included: false)
        #expect(back.draft?.patch == nil)
        let saved = await back.saving(brain.calls)
        #expect(brain.sent.isEmpty)
        #expect(saved.draft?.excluded == [12, 19])
    }

    /// A 409 `unknown-charger` caused by an `includeShared` id recovers as the manual list's does.
    @Test func anUnknownIncludedSharedChargerRecoversLikeAManualOne() async throws {
        let brain = Brain()
        let edited = await CpExcludedChargersPageModel.initial.reloaded(brain.calls).editing(13, included: true)
        #expect(edited.draft?.patch == CpBrainSettingsPatch(includeShared: [13, 16]), "only includeShared is sent")
        brain.saveFail = HaError(HaBrainText.unknownCharger, code: 409)
        brain.include = []   // the brain's list moved on meanwhile
        let recovered = await edited.saving(brain.calls)
        #expect(recovered.alert == CpExcludedChargersText.listChanged)
        #expect(recovered.draft?.isDirty == false)
        #expect(recovered.draft?.isIncluded(13) == false)
        #expect(recovered.draft?.isIncluded(16) == false, "rebuilt from the brain's new answer")
    }

    @Test func anOutOfDateOverrideReloadsWithoutTheChanges() async throws {
        let brain = Brain()
        let edited = await CpExcludedChargersPageModel.initial.reloaded(brain.calls).editing(14, included: true)
        brain.saveFail = HaError(HaBrainText.unknownCharger, code: 409)
        let recovered = await edited.saving(brain.calls)
        #expect(recovered.alert == CpExcludedChargersText.listChanged)
        #expect(recovered.draft?.isDirty == false)
        #expect(recovered.draft?.isIncluded(14) == false)
    }

    @Test func aChangedAccountIsNeverSentTheOldOverrides() async throws {
        let brain = Brain()
        let edited = await CpExcludedChargersPageModel.initial.reloaded(brain.calls).editing(14, included: true)
        brain.account = "sandbox|acc_FAKE0002"
        let refused = await edited.saving(brain.calls)
        #expect(brain.sent.isEmpty)
        #expect(refused.alert == CpExcludedChargersText.accountChanged)
    }

    // MARK: - The kept brain answer counts the effective list

    @Test func theKeptAnswerCountsTheSharedChargersAvoidSharedLeavesOut() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-avoid-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CpBrainFixture.viewStore(url)
        let state = CpBrainFixture.state(.notQueued)
        let view = CpBrainPhoneView(state: state, display: CpBrainFixture.iPhoneDisplay(state), observedAt: CpBrainFixture.t0)
        var body = try #require(try JSONSerialization.jsonObject(with: CpBrainFixture.brainBody(
            now: CpBrainFixture.t0, phone: CpBrainFixture.phoneJson(view))) as? [String: Any])
        body["settings"] = ["acceptMode": "rightAway", "watchOnly": false, "alerts": [:] as [String: Any],
                            "excludedChargers": [104], "avoidShared": true, "sharedExcluded": [102, 103]]
        _ = await CpBrainFixture.read(try JSONSerialization.data(withJSONObject: body), store: store)
        let record = try #require(store.current(scope: CpBrainFixture.scope, since: nil))
        #expect(record.excludedChargers == [102, 103, 104])
        #expect(cpIncludedChargerCount(deviceIds: CpBrainFixture.location.deviceIds, excluded: record.excludedChargers) == 1)
    }

    // MARK: - The offer's speed line, from the brain's card to the phone's Live Activity

    static func body(_ state: CpState, note: CpPortNote?, zeroIncluded: Bool = false) throws -> Data {
        var display = CpBrainFixture.iPhoneDisplay(state, now: CpBrainFixture.t0)
        display.portNote = note
        if zeroIncluded {
            display.zeroIncluded = true
            display.actionLabel = cpExcludedChargersActionLabel
            display.statusLine = cpZeroIncludedLine
            display.autoControl = .disabled
        }
        let view = CpBrainPhoneView(state: state, display: display, observedAt: CpBrainFixture.t0)
        return try CpBrainFixture.brainBody(now: CpBrainFixture.t0, phone: CpBrainFixture.phoneJson(view))
    }

    @Test func theCardKeepsTheBrainsSpeedLineAndTheLiveActivityGetsIt() async throws {
        let note = try #require(cpOfferPortNote(shared: true, otherPort: .inUse, portKw: 6.6))
        #expect(note == CpPortNote("Other port in use · about 3.3 kW", slowed: true))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-note-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CpBrainFixture.viewStore(url)
        _ = await CpBrainFixture.read(try Self.body(CpBrainFixture.offered, note: note), store: store)
        let record = try #require(store.current(scope: CpBrainFixture.scope, since: nil))
        #expect(record.display.portNote == note)
        let state = try #require(record.state)
        let content = try #require(cpLiveContent(state, portNote: record.display.portNote))
        #expect(content.portNote == note)
    }

    /// The phone's own update at the same brain time as the brain's push keeps the push's line.
    @Test func aPhoneUpdateAtTheBrainPushsTimeKeepsItsSpeedLine() async throws {
        let note = try #require(cpOfferPortNote(shared: true, otherPort: .available, portKw: 6.6))
        let pushedAt = CpBrainFixture.t0
        let pushed = try #require(cpLiveContent(CpBrainFixture.offered, checkedAt: pushedAt, updatedAt: pushedAt,
                                                portNote: note))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cp-note-same-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CpBrainFixture.viewStore(url)
        var display = CpBrainFixture.iPhoneDisplay(CpBrainFixture.offered, now: pushedAt)
        display.portNote = note
        let view = CpBrainPhoneView(state: CpBrainFixture.offered, display: display, observedAt: pushedAt, updatedAt: pushedAt)
        _ = await CpBrainFixture.read(try CpBrainFixture.brainBody(now: pushedAt, phone: CpBrainFixture.phoneJson(view)),
                                      store: store)
        let record = try #require(store.current(scope: CpBrainFixture.scope, since: nil))
        let state = try #require(record.state)
        let action = cpLiveDecide(state, origin: "", current: pushed, canStart: false, offerAlert: false,
                                  checkedAt: record.observedAt, updatedAt: record.liveStateTime,
                                  portNote: record.display.portNote)
        switch action {
        case .none: break
        case .update(let next, _): #expect(next.portNote == note)
        default: Issue.record("expected no change or an update, got \(action)")
        }
        let followUp = cpLiveFollowUp(written: pushed, fresh: state, origin: "", freshCheckedAt: record.observedAt,
                                      freshUpdatedAt: record.liveStateTime, freshPortNote: record.display.portNote)
        if case .update(let next, _) = followUp { #expect(next.portNote == note) }
    }

    /// Review of #173 (render 08): ActivityKit's 160 pt expanded island clips the keys under a time
    /// bar, a lead line and the speed line, so the island leaves the line out then; the Lock Screen keeps it.
    @Test func theIslandDropsTheSpeedLineUnderATimeBarAndKeys() throws {
        let note = try #require(cpOfferPortNote(shared: true, otherPort: .inUse, portKw: 6.6))
        let offer = try #require(cpLiveContent(CpBrainFixture.offered, portNote: note))
        #expect(offer.isTimed && offer.deadline != nil && !offer.keys.isEmpty)
        #expect(!cpLiveIslandShowsPortNote(offer))
        let charging = CpBrainFixture.state(.inLine(place: nil, state: "CHARGING", stations: 4, offer: nil, auto: false),
                                            charging: CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65,
                                                                 canStop: true, miles: 24, vehicle: "Model Y",
                                                                 charger: "MG-29 P3"))
        let session = try #require(cpLiveContent(charging, portNote: CpPortNote("Charging · 6.6 kW", slowed: false)))
        #expect(!session.isTimed, "no time bar while charging")
        #expect(cpLiveIslandShowsPortNote(session), "with room, the line shows")
        var plain = offer
        plain.portNote = nil
        #expect(!cpLiveIslandShowsPortNote(plain))
    }

    @Test func aBrainBeforeTheSpeedLineDrawsNone() async throws {
        let data = try CpBrainFixture.body(CpBrainFixture.offered)
        guard case .view(_, let view) = CpBrainViewDecoder.decode(data) else {
            Issue.record("expected a view")
            return
        }
        #expect(view.display.portNote == nil)
        #expect(view.display.zeroIncluded == nil)
    }

    // MARK: - Every charger excluded: the key opens Excluded chargers

    @Test func everyChargerExcludedOffersNoJoinButTheExcludedChargersPage() throws {
        let data = try Self.body(CpBrainFixture.state(.notQueued), note: nil, zeroIncluded: true)
        guard case .view(_, let view) = CpBrainViewDecoder.decode(data) else {
            Issue.record("expected a view")
            return
        }
        let card = view.display
        #expect(card.statusLine == "Every charger is excluded")
        #expect(cpPrimaryKeyRoute(card, origin: "o", brainMode: true) == .excludedChargers)
        #expect(!card.offersJoinWithAuto)
        #expect(cpAutoPillRoute(card, origin: "o", brainMode: true) == .off)
    }

    /// Render 09: the idle rail's "Join" word over the plugs free would contradict the card, so the
    /// phone drops it from a zero-included brain card.
    @Test func aZeroIncludedCardSaysNoJoinOnTheRail() throws {
        let data = try Self.body(CpBrainFixture.state(.notQueued), note: nil, zeroIncluded: true)
        guard case .view(_, let view) = CpBrainViewDecoder.decode(data) else {
            Issue.record("expected a view")
            return
        }
        #expect(view.display.railHeadline == "Join", "the iPhone mapping's idle word, as the brain sends it")
        let card = CpBrainNotice.card(for: view, checkedAt: CpBrainFixture.t0)
        #expect(card.railHeadline == nil)
        #expect(card.statusLine == cpZeroIncludedLine)
        let ordinary = try CpBrainFixture.body(CpBrainFixture.state(.notQueued))
        guard case .view(_, let plain) = CpBrainViewDecoder.decode(ordinary) else { return }
        #expect(CpBrainNotice.card(for: plain, checkedAt: CpBrainFixture.t0).railHeadline == "Join")
    }

    @Test func aJoinKeyOnAZeroIncludedCardStillOpensTheExcludedChargersPage() {
        var card = CpBrainFixture.iPhoneDisplay(CpBrainFixture.state(.notQueued))
        #expect(card.actionLabel == "Join")
        #expect(cpPrimaryKeyRoute(card, origin: "o", brainMode: true) != .excludedChargers)
        card.zeroIncluded = true
        #expect(cpPrimaryKeyRoute(card, origin: "o", brainMode: true) == .excludedChargers, "never a Join with none to join")
    }

    /// Review of #173: a Join or Auto-run step opened on a zero-included card offers the page, not a join.
    @Test(arguments: [CpConfirmKind.join, .auto])
    func aJoinStepWithEveryChargerExcludedOpensExcludedChargers(kind: CpConfirmKind) throws {
        let request = try #require(CpConfirmRequest(kind: kind, origin: "o", autoMode: kind == .auto ? .join : nil))
        var context = CpConfirmContext(site: "SEA41", address: "", chargers: 0, snoozesLeft: nil, autoArmed: false,
                                       siteChargers: 43)
        context.zeroIncluded = true
        let content = cpConfirmContent(request, context: context, now: Date(timeIntervalSince1970: 0))
        #expect(content.title == "Every charger is excluded")
        #expect(content.choices.map(\.title) == ["Excluded chargers"])
        #expect(content.choices.map(\.step) == [.openExcludedChargers])
        #expect(!content.choices.contains { if case .perform("join", _) = $0.step { true } else { false } })
        #expect(CpConfirmAnswer(wire: CpConfirmAnswer.choose(.openExcludedChargers).wire) == .choose(.openExcludedChargers))
        context.zeroIncluded = false
        #expect(cpConfirmContent(request, context: context, now: Date(timeIntervalSince1970: 0)).title != "Every charger is excluded")
    }

    @Test func theExcludedChargersLinkIsItsOwn() {
        #expect(cpIsExcludedChargersLink(cpExcludedChargersLink))
        #expect(!cpIsExcludedChargersLink(cpBrainPageLink))
        #expect(!cpIsExcludedChargersLink(URL(string: "hearth://chargepoint-excluded/extra")!))
        #expect(CpConfirmRequest(url: cpExcludedChargersLink) == nil, "never read as a confirm step")
    }
}
