import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// "Avoid shared chargers" (0.3.9, plan rules 3–6): the effective excluded list, joins, Auto, the
/// offer's speed line, Full speed only, and the zero-included card.
@Suite struct AvoidSharedTests {
    static let shared = StationInfoTests.shared
    static let plain = StationInfoTests.plain

    /// The offer's notification detail with the other port's state and the site's limit.
    static func detail(left: Int, other: String = "inuse") -> String {
        #"{"response":{"token":"\#(StubActionBodies.offerToken)","remainingSnoozeCount":\#(left),"#
            + #""otherPortDetail":{"status":"\#(other)","outletNumber":"2"},"#
            + #""portQueue":{"PortQueueConfigMaxChargingTime":14400}}}"#
    }

    /// The site's station details read: `shared` flagged, the rest not.
    static func readShared(_ h: RuntimeHarness, shared: Set<Int64> = [shared]) async {
        StationInfoTests.answer(h.stub, shared: shared)
        _ = await h.runtime.locationStations(wantedBy: .phone)
        await h.runFor(65)
    }

    static func set(_ h: RuntimeHarness, _ change: (inout BrainSettings) -> Void) async throws {
        var settings = await h.runtime.settings
        change(&settings)
        try await h.runtime.saveSettings(settings)
    }

    /// "Full speed only" on for this runtime: the feature ships disabled (F-44), so the engine's
    /// tests turn it on through the seam, then set the owner's switch.
    static func fullSpeed(_ h: RuntimeHarness) async throws {
        await h.runtime.setFullSpeedEnabled(true)
        try await set(h) { $0.fullSpeedOnly = true }
    }

    static func alerts(_ h: RuntimeHarness) -> [String] { h.logs.lines.filter { $0.contains("Auto alert:") } }

    static func snapshotJSON(_ h: RuntimeHarness) async throws -> [String: Any] {
        let data = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: - Rule 3: the effective list

    @Test func effectiveIsManualPlusSharedLessIncluded() {
        var settings = BrainSettings()
        settings.location = BrainActionsTests.location
        settings.excludedChargers = [1]
        settings.includeShared = [3]
        #expect(SharedChargersPolicy.effective(settings, shared: [2, 3]) == [1], "off: the manual list only")
        settings.avoidShared = true
        #expect(SharedChargersPolicy.autoExcluded(settings, shared: [1, 2, 3]) == [2])
        #expect(SharedChargersPolicy.effective(settings, shared: [1, 2, 3]) == [1, 2])
    }

    @Test func autoExcludedChargersDoNotCountTowardTheCap() {
        var settings = BrainSettings()
        settings.avoidShared = true
        settings.excludedChargers = Array(1...Int64(ExcludedChargersPolicy.maxCount))
        #expect(APIInput.validExcluded(settings.excludedChargers))
        #expect(SharedChargersPolicy.effective(settings, shared: Set(100...104)).count == ExcludedChargersPolicy.maxCount + 5)
    }

    @Test func aJoinLeavesTheSharedChargersOut() async throws {
        let h = try await ExcludedChargersTests.acting(excluded: [])
        defer { h.cleanup() }
        try await Self.set(h) { $0.avoidShared = true }
        StationInfoTests.answer(h.stub, shared: [Self.shared])
        await h.runFor(65)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))

        #expect(try await h.command(.join).outcome == "finished")
        let sent = try #require(h.stub.requests(.join).first?.request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["deviceIds"] as? [Int] == [Int(Self.plain)])
    }

    @Test func anIncludedSharedChargerIsJoined() async throws {
        let h = try await ExcludedChargersTests.acting(excluded: [])
        defer { h.cleanup() }
        try await Self.set(h) { $0.avoidShared = true; $0.includeShared = [Self.shared] }
        StationInfoTests.answer(h.stub, shared: [Self.shared])
        await h.runFor(65)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        #expect(try await h.command(.join).outcome == "finished")
        let sent = try #require(h.stub.requests(.join).first?.request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["deviceIds"] as? [Int] == [Int(Self.plain), Int(Self.shared)])
    }

    // MARK: - Zero included

    @Test func zeroIncludedSendsNoJoinAndDrawsTheExcludedKey() async throws {
        let h = try await ExcludedChargersTests.acting(excluded: [Self.plain])
        defer { h.cleanup() }
        try await Self.set(h) { $0.avoidShared = true }
        StationInfoTests.answer(h.stub, shared: [Self.shared])
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(330)

        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.zeroIncluded)
        #expect(view.display.zeroIncluded == true)
        #expect(view.display.actionLabel == cpExcludedChargersActionLabel)
        #expect(view.display.statusLine == cpZeroIncludedLine)
        #expect(view.display.autoControl != .join, "no Join + Auto")
        #expect(!view.display.keys.contains { $0.command == "join" })

        let body = try await Self.snapshotJSON(h)
        let settings = try #require(body["settings"] as? [String: Any])
        #expect(settings["zeroIncluded"] as? Bool == true)
        #expect(settings["sharedExcluded"] as? [Int] == [Int(Self.shared)])
        #expect(settings["avoidShared"] as? Bool == true)
        #expect((body["phone"] as? [String: Any])?["zeroIncluded"] as? Bool == true)

        let before = h.stub.count(.join)
        let row = try await h.command(.join)
        #expect(row.outcome == "failed" && row.note == ActionNotes.allExcluded)
        #expect(h.stub.count(.join) == before, "nothing sent")
    }

    // MARK: - Rule 4: Auto

    @Test func autoNeverAcceptsAnAutoExcludedOffer() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await Self.set(h) { $0.avoidShared = true }
        StationInfoTests.answer(h.stub, shared: [Self.shared])
        await h.runFor(65)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: Self.shared)))
        await h.runFor(90)
        #expect(h.stub.count(.accept) == 0)
        #expect(Self.alerts(h).filter { $0.contains("(excluded): not accepted") }.count == 1, "\(Self.alerts(h))")
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.offerExcluded)
        #expect(view.display.portNote == nil, "no speed line on an offer let lapse")
    }

    // MARK: - Rule 5: the offer's speed line

    @Test(arguments: [
        (StationInfoTests.shared, "inuse", "Other port in use · about 3.3 kW", true),
        (StationInfoTests.shared, "available", "Other port free · full 6.6 kW", false),
        (StationInfoTests.plain, "inuse", "Full 6.6 kW", false),
    ])
    func theOfferShowsWhatTheOtherPortMeans(_ device: Int64, _ other: String, _ line: String, _ slowed: Bool)
        async throws {
        let h = try await BrainRunPushTests.phoneRun([PushFixtures.device(activities: [PushFixtures.activity])])
        defer { h.cleanup() }
        await Self.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: Self.detail(left: 1, other: other)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: device)))
        await h.runFor(31)

        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote == CpPortNote(line, slowed: slowed))
        let phone = try #require(try await Self.snapshotJSON(h)["phone"] as? [String: Any])
        #expect(phone["offerOtherPort"] as? String == (other == "inuse" ? "inUse" : "available"))
        #expect(phone["offerShared"] as? Bool == (device == Self.shared))
        #expect(phone["offerKw"] as? Double == 6.6)
        let display = try #require(phone["display"] as? [String: Any])
        #expect((display["portNote"] as? [String: Any])?["text"] as? String == line)

        let live = try #require(await h.pushesSent().last { $0.pushType == "liveactivity" })
        #expect(try live.contentState().portNote == CpPortNote(line, slowed: slowed))
    }

    @Test func anOfferOnAChargerNeverReadHasNoLine() async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: Self.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(view.display.portNote == nil)
        let phone = try #require(try await Self.snapshotJSON(h)["phone"] as? [String: Any])
        #expect(phone["offerShared"] == nil && phone["offerOtherPort"] as? String == "inUse")
    }

    // MARK: - Rule 6: Full speed only

    @Test func fullSpeedOnlySnoozesWhileSnoozesAreLeft() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await Self.fullSpeed(h)
        await Self.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: Self.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: Self.shared)))
        await h.runFor(31)
        #expect(h.stub.count(.snooze) == 1)
        #expect(h.stub.count(.accept) == 0)
        #expect(Self.alerts(h).contains { $0.contains("Snoozed: other port in use (about 3.3 kW)") }, "\(Self.alerts(h))")
    }

    @Test func fullSpeedOnlyAcceptsWithTheNoteWhenNoSnoozeIsLeft() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await Self.fullSpeed(h)
        await Self.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: Self.detail(left: 0)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: Self.shared)))
        await h.runFor(31)
        #expect(h.stub.count(.snooze) == 0)
        #expect(h.stub.count(.accept) == 1)
        #expect(Self.alerts(h).contains { $0.contains("Accepted at about 3.3 kW: no snoozes left") }, "\(Self.alerts(h))")
    }

    @Test func withoutFullSpeedOnlyASlowOfferIsAcceptedAsAlways() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        await Self.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: Self.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: Self.shared)))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1)
        #expect(h.stub.count(.snooze) == 0)
    }

    // MARK: - The stations route

    @Test func theStationsRouteCarriesTheBadges() async throws {
        let h = try await LocationTests.harness(stations: ExcludedChargersTests.portsMap)
        defer { h.cleanup() }
        StationInfoTests.answer(h.runtime.stub, shared: [101])
        await h.runtime.runtime.tick()
        try await h.test { client in
            let id = try #require(try await LocationTests.discover(client).first).id
            try await LocationTests.put(client, ["location": ["id": id], "avoidShared": true]) { #expect($0.status == .ok) }
            let check = BrainCommand(requestId: UUID(), source: .dashboard, kind: .checkPlugs)
            #expect(try await h.runtime.runtime.acceptCommand(check))
            await h.runtime.runtime.runPlugCheck(check)
            await h.runtime.runFor(65)
            try await client.execute(uri: "/v1/location/stations", method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                let json = try response.jsonObject()
                #expect(json["sharedRead"] as? Int == 2)
                #expect(json["sharedCheckedAt"] is String)
                let stations = try #require(json["stations"] as? [[String: Any]])
                let shared = try #require(stations.first { $0["deviceId"] as? Int == 101 })
                let badge = try #require(shared["shared"] as? [String: Any])
                #expect(badge["source"] as? String == "flag")
                #expect(badge["kw"] as? Double == 3.3)
                #expect(badge["measuredAt"] is NSNull)
                #expect(shared["autoExcluded"] as? Bool == true)
                #expect(shared["excluded"] as? Bool == false, "the manual list is unchanged")
                let plain = try #require(stations.first { $0["deviceId"] as? Int == 102 })
                #expect(plain["shared"] is NSNull)
                #expect(plain["autoExcluded"] as? Bool == false)
            }
        }
    }

    // MARK: - The settings

    static let badBodies: [(String, String)] = [
        (#"{"avoidShared":1}"#, APIInput.avoidSharedRule),
        (#"{"avoidShared":"true"}"#, APIInput.avoidSharedRule),
        (#"{"fullSpeedOnly":null}"#, APIInput.unsupportedSetting),
        (#"{"fullSpeedOnly":true}"#, APIInput.unsupportedSetting),
        (#"{"includeShared":[0]}"#, APIInput.includeSharedRule),
        (#"{"includeShared":[101,101]}"#, APIInput.includeSharedRule),
        (#"{"includeShared":"101"}"#, APIInput.includeSharedRule),
        (#"{"includeShared":[1.5]}"#, APIInput.includeSharedRule),
    ]

    @Test(arguments: badBodies) func badValuesAre400(_ body: String, _ rule: String) async throws {
        #expect(ExcludedChargersTests.refusal(body) == rule, "the phone's body: \(body)")
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                     body: ByteBuffer(string: body)) { response in
                #expect(response.status == .badRequest, "\(body)")
                let reply = try response.jsonObject()
                #expect(reply["error"] as? String == rule)
            }
        }
    }

    @Test func theSettingsRoundTrip() async throws {
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            let found = try await LocationTests.discover(client)
            try await LocationTests.put(client, ["location": ["id": found[0].id], "avoidShared": true,
                                                 "includeShared": [102, 101]]) { response in
                #expect(response.status == .ok)
                let reply = try response.jsonObject()
                #expect(reply["avoidShared"] as? Bool == true)
                #expect(reply["includeShared"] as? [Int] == [101, 102])
                #expect(reply["fullSpeedOnly"] == nil, "F-44: not offered while disabled")
            }
            try await LocationTests.put(client, ["includeShared": [999]]) { #expect($0.status == .conflict) }
        }
        let settings = await h.runtime.runtime.settings
        #expect(settings.avoidShared && !settings.fullSpeedOnly && settings.includeShared == [101, 102])
        let decoded = try JSONDecoder().decode(BrainSettings.self, from: try JSONEncoder().encode(settings))
        #expect(decoded == settings, "kept in settings.json")
    }

    @Test func anOldSettingsFileReadsAvoidSharedOff() throws {
        let old = #"{"version":1,"watchOnly":false,"acceptMode":"rightAway","excludedChargers":[1]}"#
        let settings = try JSONDecoder().decode(BrainSettings.self, from: Data(old.utf8))
        #expect(!settings.avoidShared && settings.includeShared.isEmpty && !settings.fullSpeedOnly)
    }

    @Test func thePhonesSettingsBodyCarriesTheNewKeys() throws {
        let body = try SettingsRequest.decoded(from: Data(#"{"avoidShared":true,"includeShared":[5]}"#.utf8))
        #expect(body.avoidShared == true && body.includeShared == [5] && body.fullSpeedOnly == nil)
    }

    // MARK: - F-44: Full speed only ships disabled

    @Test func fullSpeedIsDisabledInThisRelease() {
        #expect(FullSpeedPolicy.fullSpeedEnabled == false)
    }

    /// Disabled, the snapshot never shows the setting, even when a settings file has it on.
    @Test func theSnapshotHasNoFullSpeedSettingWhileDisabled() async throws {
        let h = try await RuntimeHarness.auto(run: false, auto: false)
        defer { h.cleanup() }
        try await Self.set(h) { $0.fullSpeedOnly = true }
        let settings = try #require(try await Self.snapshotJSON(h)["settings"] as? [String: Any])
        #expect(settings["fullSpeedOnly"] == nil)
        #expect(settings["avoidShared"] != nil, "the rest of Avoid shared ships")
        await h.runtime.setFullSpeedEnabled(true)
        let shown = try #require(try await Self.snapshotJSON(h)["settings"] as? [String: Any])
        #expect(shown["fullSpeedOnly"] as? Bool == true, "the seam shows it")
    }

    /// Disabled, a settings change naming it is a 400 `unsupported-setting`, and nothing changes.
    @Test func aSettingsChangeNamingFullSpeedIsRefusedWhileDisabled() async throws {
        #expect(ExcludedChargersTests.refusal(#"{"fullSpeedOnly":true,"avoidShared":true}"#)
            == APIInput.unsupportedSetting, "the phone's body")
        let h = try await LocationTests.harness()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()
        try await h.test { client in
            try await client.execute(uri: "/v1/settings", method: .put, headers: authorized(),
                                     body: ByteBuffer(string: #"{"fullSpeedOnly":true,"avoidShared":true}"#)) { response in
                #expect(response.status == .badRequest)
                let reply = try response.jsonObject()
                #expect(reply["error"] as? String == "unsupported-setting")
            }
        }
        let settings = await h.runtime.runtime.settings
        #expect(!settings.fullSpeedOnly && !settings.avoidShared, "the whole body is refused")
    }

    /// Disabled, Auto follows the Accept offers mode exactly on a shared charger whose other port
    /// is in use, even with the owner's switch on in the file: Right away accepts on sight, with
    /// no snooze and no Full-speed note.
    @Test(arguments: [CpAcceptMode.rightAway, .lastTwoMinutes])
    func autoNeverTakesTheFullSpeedPathWhileDisabled(_ mode: CpAcceptMode) async throws {
        let h = try await RuntimeHarness.auto(acceptMode: mode)
        defer { h.cleanup() }
        try await Self.set(h) { $0.fullSpeedOnly = true }
        await Self.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: Self.detail(left: 1)))
        let deadline = h.clock.now() + 600
        let times = CallTimes(h)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: Self.shared)))
        await h.runFor(620)
        #expect(h.stub.count(.snooze) == 0)
        let accepts = times.times(.accept)
        #expect(accepts.count == 1, "\(mode)")
        if let at = accepts.first {
            if mode == .rightAway {
                #expect(deadline.timeIntervalSince(at) > 560, "Right away: on sight")
            } else {
                #expect(deadline.timeIntervalSince(at) <= 121 && at < deadline, "the last 2 minutes")
            }
        }
        #expect(!Self.alerts(h).contains { $0.contains("Accepted at about") || $0.contains("Snoozed: other port") })
    }
}
