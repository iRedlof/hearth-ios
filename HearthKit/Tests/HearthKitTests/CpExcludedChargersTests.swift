import Foundation
import Testing
@testable import HearthKit

/// Settings → ChargePoint → Excluded chargers (brain 0.3.6), as the Sandbox Brain page has it:
/// the saved site's chargers by level, a switch each (on: a join includes it), "Joining N of M
/// chargers" and Save; Check plugs before the first map read; and, while in line, what
/// ChargePoint queued. The Join step counts only the included chargers.
@Suite("Excluded chargers")
struct CpExcludedChargersTests {
    static func station(_ id: Int64, _ name: String, _ level: String, ports: Int = 1, kw: Double? = 6.6,
                        twoPort: Bool = false, excluded: Bool = false) -> CpBrainStation {
        CpBrainStation(deviceId: id, name: name, level: level, ports: ports, maxPowerKw: kw, twoPort: twoPort,
                       excluded: excluded)
    }

    /// The Sandbox render's site: 8 chargers on P1-P3, 12 and 29 excluded.
    static let site: [CpBrainStation] = [
        station(29, "SEA41 - 29 P3", "P3", excluded: true),
        station(11, "SEA41 - 11 P1", "P1"),
        station(110, "SEA41 - 110 P10", "P10"),
        station(13, "SEA41 - 13 P1", "P1", ports: 2, twoPort: true),
        station(12, "SEA41 - 12 P1", "P1", excluded: true),
        station(27, "SEA41 - 27 P3", "P3", ports: 2, twoPort: true),
        station(21, "SEA41 - 21 P2", "P2"),
        station(28, "SEA41 - 28 P3", "P3"),
        station(9, "SEA41 - 9 P1", "P1", kw: nil),
    ]

    // MARK: - The snapshot

    static func snapshot(settings extra: String = #","excludedChargers":[12,29]"#, top: String = "") -> CpBrainSnapshotRead {
        CpBrainSnapshotRead(json: Data("""
        {"health":"signedIn","run":{"active":true,"auto":false}\(top),
         "settings":{"acceptMode":"rightAway","watchOnly":true,"alerts":{},
                     "location":{"id":"loc-00000000fa4e0001","name":"SEA41"}\(extra)}}
        """.utf8))
    }

    @Test func theSnapshotSaysWhichChargersAreExcludedAndWhatWasQueued() throws {
        let read = Self.snapshot(top: #","stations":{"queued":6,"excludedQueued":1}"#)
        let account = try #require(read.account)
        #expect(account.excludedChargers == [12, 29])
        #expect(account.queuedStations == CpBrainQueuedStations(queued: 6, excludedQueued: 1))
    }

    @Test func aBrainBeforeExcludedChargersHasNoList() throws {
        let account = try #require(Self.snapshot(settings: "").account)
        #expect(account.excludedChargers == nil, "the row is not shown")
        #expect(account.queuedStations == nil)
    }

    @Test(arguments: [#","excludedChargers":[12,"29"]"#, #","excludedChargers":[0]"#, #","excludedChargers":{}"#,
                      #","excludedChargers":[true]"#, #","excludedChargers":[1.5]"#])
    func anExcludedListItCannotReadIsNoList(extra: String) throws {
        #expect(try #require(Self.snapshot(settings: extra).account).excludedChargers == nil)
    }

    @Test func notInLineThereIsNothingQueued() throws {
        let account = try #require(Self.snapshot(top: #","stations":null"#).account)
        #expect(account.queuedStations == nil)
    }

    // MARK: - The Settings row

    @Test func theRowSaysHowManyAreExcluded() {
        #expect(CpExcludedChargersText.rowTitle == "Excluded chargers")
        #expect(CpExcludedChargersText.rowSubtitle([]) == "None")
        #expect(CpExcludedChargersText.rowSubtitle([4, 5, 6]) == "3 excluded")
        #expect(CpExcludedChargersText.rowSubtitle([4]) == "1 excluded")
    }

    // MARK: - The page

    @Test func chargersAreGroupedByLevelInNaturalOrder() {
        let page = CpExcludedChargersDraft(stations: Self.site)
        #expect(page.levels.map(\.level) == ["P1", "P2", "P3", "P10"])
        #expect(page.levels.first?.stations.map(\.name) == ["SEA41 - 9 P1", "SEA41 - 11 P1", "SEA41 - 12 P1", "SEA41 - 13 P1"])
        #expect(page.levels.last?.stations.map(\.deviceId) == [110])
    }

    @Test func theSwitchIsOnForAnIncludedCharger() {
        let page = CpExcludedChargersDraft(stations: Self.site)
        #expect(page.isIncluded(11))
        #expect(!page.isIncluded(12))
        #expect(!page.isIncluded(29))
        #expect(page.joiningLine == "Joining 7 of 9 chargers")
        #expect(!page.isDirty)
    }

    @Test func aSwitchChangesOnlyTheDraftAndSaveSendsTheWholeList() throws {
        let page = CpExcludedChargersDraft(stations: Self.site)
        let changed = page.setting(11, included: false).setting(12, included: true)
        #expect(page.isIncluded(11), "a new draft: the old one is unchanged")
        #expect(!changed.isIncluded(11))
        #expect(changed.isIncluded(12))
        #expect(changed.isDirty)
        #expect(changed.joiningLine == "Joining 7 of 9 chargers")
        #expect(try #require(changed.patch).excludedChargers == [11, 29])
        let back = changed.setting(11, included: true).setting(12, included: false)
        #expect(!back.isDirty, "switched back: nothing to save")
        #expect(back.patch == nil)
    }

    @Test func includingEveryChargerSavesAnEmptyList() throws {
        let page = CpExcludedChargersDraft(stations: Self.site).setting(12, included: true).setting(29, included: true)
        #expect(page.joiningLine == "Joining 9 of 9 chargers")
        #expect(try #require(page.patch).excludedChargers == [])
        #expect(page.savedLine == "Saved — every charger is joined")
    }

    @Test func pastTwentyExcludedNothingIsSaved() {
        let many = (1...21).map { Self.station(Int64($0), "SEA41 - \($0) P1", "P1") }
        var page = CpExcludedChargersDraft(stations: many)
        for id in 1...20 { page = page.setting(Int64(id), included: false) }
        #expect(!page.isTooMany)
        #expect(page.patch?.excludedChargers?.count == 20)
        let past = page.setting(21, included: false)
        #expect(past.isTooMany)
        #expect(past.patch == nil)
        #expect(CpExcludedChargersText.tooMany == "Exclude at most 20 chargers")
    }

    @Test func aSavedDraftSaysWhatIsExcluded() {
        let page = CpExcludedChargersDraft(stations: Self.site).setting(11, included: false)
        #expect(page.savedLine == "Saved — 3 excluded")
    }

    /// Android review: Save never drops a saved excluded id the last read did not list. It shows as
    /// its own row, switched off, and counts in "of M".
    @Test func aSavedIdMissingFromTheLastReadIsKeptAndShown() throws {
        let page = CpExcludedChargersDraft(stations: Self.site, savedExcluded: [12, 29, 77, 5])
        #expect(page.kept.map(\.deviceId) == [5, 77])
        #expect(page.kept.map(\.name) == ["Charger 5 (not in the last read)", "Charger 77 (not in the last read)"])
        #expect(!page.isIncluded(77) && !page.isIncluded(5))
        #expect(page.joiningLine == "Joining 7 of 11 chargers")
        #expect(!page.isDirty)
        let changed = page.setting(11, included: false)
        #expect(try #require(changed.patch).excludedChargers == [5, 11, 12, 29, 77], "the kept ids go back")
        let dropped = page.setting(77, included: true)
        #expect(try #require(dropped.patch).excludedChargers == [5, 12, 29], "switched on: dropped on purpose")
        #expect(dropped.joiningLine == "Joining 8 of 11 chargers")
    }

    /// Review #172: for a listed charger the fresh read's flag wins over the snapshot's list, so a
    /// stale snapshot can't re-exclude charger 12 behind the owner's back.
    @Test func theReadsFlagWinsForAListedCharger() throws {
        var fresh = Self.site
        fresh[4] = Self.station(12, "SEA41 - 12 P1", "P1", excluded: false)   // included since the snapshot
        let page = CpExcludedChargersDraft(stations: fresh, savedExcluded: [12, 29, 77])
        #expect(page.isIncluded(12), "the read says included")
        #expect(!page.isIncluded(29))
        #expect(page.kept.map(\.deviceId) == [77], "only an id the read doesn't list comes from the snapshot")
        let save = try #require(page.setting(11, included: false).patch)
        #expect(save.excludedChargers == [11, 29, 77])
    }

    @Test func aStationsOwnFlagCountsWithNoSnapshotList() {
        let page = CpExcludedChargersDraft(stations: Self.site, savedExcluded: [])
        #expect(!page.isIncluded(12) && !page.isIncluded(29))
        #expect(page.kept.isEmpty)
    }

    @Test func everyChargerOffWarnsAndIsNotSaved() {
        var page = CpExcludedChargersDraft(stations: Self.site)
        for station in Self.site { page = page.setting(station.deviceId, included: false) }
        #expect(page.includedCount == 0)
        #expect(page.isNoneIncluded)
        #expect(page.patch == nil)
        #expect(CpExcludedChargersText.noneIncluded == "Every charger is off. Join won’t work until you include at least one.")
        #expect(!page.setting(11, included: true).isNoneIncluded)
    }

    @Test func eachChargerSaysItsPortsAndPower() {
        let en = Locale(identifier: "en_US")
        #expect(CpExcludedChargersText.detail(Self.station(1, "A", "P1"), locale: en) == "1 port · 6.6 kW")
        #expect(CpExcludedChargersText.detail(Self.station(1, "A", "P1", ports: 2, kw: 7), locale: en) == "2 ports · 7 kW")
        #expect(CpExcludedChargersText.detail(Self.station(1, "A", "P1", kw: nil), locale: en) == "1 port")
        #expect(CpExcludedChargersText.twoPort == "2-port")
    }

    @Test func theEmptyStateAsksForAPlugCheck() {
        #expect(CpExcludedChargersText.noList == "Check plugs once to load the charger list")
        #expect(CpExcludedChargersText.checkPlugs == "Check plugs")
        #expect(CpExcludedChargersText.footnote == "Off: a join leaves the charger out, and Auto never accepts it.")
    }

    @Test func whileInLineItSaysWhatChargePointQueued() {
        #expect(CpExcludedChargersText.queued(CpBrainQueuedStations(queued: 6, excludedQueued: 0))
                == "ChargePoint queued 6 chargers (no excluded ones)")
        #expect(CpExcludedChargersText.queued(CpBrainQueuedStations(queued: 43, excludedQueued: 3))
                == "ChargePoint queued 43 chargers (3 excluded ones still queued)")
        #expect(CpExcludedChargersText.queued(CpBrainQueuedStations(queued: 1, excludedQueued: 1))
                == "ChargePoint queued 1 charger (1 excluded one still queued)")
    }

    @Test func aSingleChargerSiteSaysCharger() {
        let page = CpExcludedChargersDraft(stations: [Self.station(1, "A", "P1")])
        #expect(page.joiningLine == "Joining 1 of 1 charger")
    }

    // MARK: - The Join step's count

    @Test func theJoinStepCountsOnlyTheIncludedChargers() {
        let site: [Int64] = Array(1...43)
        #expect(cpIncludedChargerCount(deviceIds: site, excluded: [2, 3, 4]) == 40)
        #expect(cpIncludedChargerCount(deviceIds: site, excluded: nil) == 43)
        #expect(cpIncludedChargerCount(deviceIds: site, excluded: [99]) == 43, "an id not at the site excludes none")
        #expect(cpIncludedChargerCount(deviceIds: [1, 1, 2], excluded: [1]) == 1)
    }

    // MARK: - The kept brain answer

    @Test func theKeptBrainAnswerCarriesTheExcludedList() throws {
        let record = CpBrainViewRecord(scope: "s", brainNow: Date(timeIntervalSince1970: 1_800_000_000), state: nil,
                                       display: .sample, requestedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                       receivedAt: Date(timeIntervalSince1970: 1_800_000_000), excludedChargers: [2, 3])
        let data = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(CpBrainViewRecord.self, from: data).excludedChargers == [2, 3])
        // A record written before the list reads as none excluded.
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["excludedChargers"] = nil
        let old = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(CpBrainViewRecord.self, from: old).excludedChargers == nil)
    }
}
