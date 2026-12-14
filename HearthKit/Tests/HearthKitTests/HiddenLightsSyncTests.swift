import Foundation
import Testing
@testable import HearthKit

/// The Hidden lights page's first-pass sync (suggester → stored decisions) and its rows. Expected
/// values are Appendix B.3 (first pass) and B.2 (scenario B's manual choices).
@Suite("Hidden lights sync records the first pass only after good reads, and lists suggested lights first")
struct HiddenLightsSyncTests {
    private var firstPassA: [String: LightVisibility] {
        syncedLightVisibility(existing: [:], lights: fixtureLights, registry: .success(fixtureRegistry)) ?? [:]
    }

    private func visibilityB() throws -> [String: LightVisibility] {
        let manual = try LightsParityFixture.scenarioBManual().compactMapValues(LightVisibility.init(rawValue:))
        return try #require(syncedLightVisibility(existing: manual, lights: fixtureLights,
                                                  registry: .success(fixtureRegistry)))
    }

    private func light(_ id: String, area: String?) -> Light {
        Light(id: id, name: id, on: false, percent: nil, since: nil, area: area)
    }

    // MARK: - Sync

    @Test func syncFirstPassFromFixture() throws {
        let synced = try #require(syncedLightVisibility(existing: [:], lights: fixtureLights,
                                                        registry: .success(fixtureRegistry)))
        #expect(synced.count == 41)
        #expect(Set(synced.filter { $0.value == .autoHidden }.keys) == autoHiddenA)
        #expect(synced.values.filter { $0 == .autoShown }.count == 35)
        #expect(synced["light.porch_motion_led"] == nil)
    }

    @Test func failedRegistryRecordsNothing() {
        #expect(syncedLightVisibility(existing: [:], lights: fixtureLights, registry: .failure(HaError("x"))) == nil)
    }

    @Test func noLightsRecordsNothing() {
        #expect(syncedLightVisibility(existing: [:], lights: [], registry: .success(fixtureRegistry)) == nil)
    }

    @Test func laterPassKeepsManualAndFrozenAutoDecisions() throws {
        // The user showed a suggested light and hid one the suggester left alone; an auto decision
        // the suggester would now reverse stays as recorded.
        let existing: [String: LightVisibility] = [
            "light.living_tv_backlight": .manualShown, "light.window_candles": .manualHidden,
            "light.coffee_plug_led": .autoShown,
        ]
        let synced = try #require(syncedLightVisibility(existing: existing, lights: fixtureLights,
                                                        registry: .success(fixtureRegistry)))
        #expect(synced["light.living_tv_backlight"] == .manualShown)
        #expect(synced["light.window_candles"] == .manualHidden)
        #expect(synced["light.coffee_plug_led"] == .autoShown)
        #expect(synced["light.garage_router_status_led"] == .autoHidden)
        #expect(synced.count == 41)
    }

    @Test func newLightIsEvaluatedAndOthersKept() throws {
        let known = firstPassA
        let newLed = Light(id: "light.new_switch_status_led", name: "Switch Status LED", on: false, percent: nil, since: nil)
        let synced = try #require(syncedLightVisibility(existing: known, lights: fixtureLights + [newLed],
                                                        registry: .success(fixtureRegistry)))
        #expect(synced["light.new_switch_status_led"] == .autoHidden)
        #expect(synced.filter { $0.key != newLed.id } == known)
    }

    /// Ruling P23: an "Always show" pin was an explicit choice, so the first pass records it as one.
    @Test func pinsSeedManualShownBeforeTheMerge() throws {
        let pinned: Set<String> = ["light.coffee_plug_led", "light.floor_lamp", "light.gone"]
        let synced = try #require(syncedLightVisibility(existing: [:], lights: fixtureLights,
                                                        registry: .success(fixtureRegistry), pinned: pinned))
        #expect(synced["light.coffee_plug_led"] == .manualShown)
        #expect(synced["light.floor_lamp"] == .manualShown)
        #expect(synced["light.gone"] == .manualShown)
        #expect(synced["light.garage_router_status_led"] == .autoHidden)
        #expect(synced.filter { $0.value == .autoHidden }.count == 5)
    }

    @Test func pinsNeverOverrideARecordedDecision() throws {
        let existing: [String: LightVisibility] = ["light.coffee_plug_led": .autoHidden, "light.floor_lamp": .manualHidden]
        let synced = try #require(syncedLightVisibility(existing: existing, lights: fixtureLights,
                                                        registry: .success(fixtureRegistry),
                                                        pinned: ["light.coffee_plug_led", "light.floor_lamp"]))
        #expect(synced["light.coffee_plug_led"] == .autoHidden)
        #expect(synced["light.floor_lamp"] == .manualHidden)
    }

    @Test func pinsAloneRecordNothingWhenTheRegistryFails() {
        #expect(syncedLightVisibility(existing: [:], lights: fixtureLights, registry: .failure(HaError("x")),
                                      pinned: ["light.floor_lamp"]) == nil)
    }

    // MARK: - Rows

    @Test func rowsPutSuggestedFirst() {
        let suggestions = suggestHiddenLights(fixtureLights, registry: fixtureRegistry)
        let rows = hiddenLightsRows(fixtureLights, visibility: firstPassA, suggestions: suggestions)
        #expect(rows.count == 41)
        #expect(rows.prefix(6).allSatisfy { $0.suggestion != nil && !$0.shown })
        #expect(rows.dropFirst(6).allSatisfy { $0.suggestion == nil && $0.shown })
        #expect(rows.prefix(6).map(\.id) == lightIds([
            "bedroom_speaker_ring", "garage_router_status_led", "hall_thermostat_screen",
            "coffee_plug_led", "living_tv_backlight", "office_printer_status",
        ]))
        #expect(rows.first?.name == "Bedroom Speaker Ring")
        #expect(rows.first?.room == "Bedroom")
        #expect(rows.first?.suggestion == "Hidden in Home Assistant")
        // After the suggested group: room A–Z, then name.
        #expect(rows.dropFirst(6).prefix(5).map(\.id) == lightIds([
            "bedroom_ceiling", "closet_light", "left_bedside_lamp", "primary_bedroom_reading_nook_lamp",
            "right_bedside_lamp",
        ]))
    }

    @Test func manualRowHasNoTag() throws {
        let suggestions = suggestHiddenLights(fixtureLights, registry: fixtureRegistry)
        let rows = hiddenLightsRows(fixtureLights, visibility: try visibilityB(), suggestions: suggestions)
        let tv = try #require(rows.first { $0.id == "light.living_tv_backlight" })
        #expect(tv.shown)
        #expect(tv.suggestion == nil)
        let candles = try #require(rows.first { $0.id == "light.window_candles" })
        #expect(!candles.shown)
        #expect(candles.suggestion == nil)
        // Scenario B's row counts: 5 hidden · 4 suggested (Appendix B.5).
        #expect(rows.filter { !$0.shown }.count == 5)
        #expect(rows.filter { $0.suggestion != nil }.count == 4)
    }

    @Test func autoHiddenWithoutSuggestionTextHasNoTag() {
        // A registry that could not be read this time: the decision still hides it, untagged.
        let rows = hiddenLightsRows(fixtureLights, visibility: firstPassA, suggestions: [:])
        #expect(rows.allSatisfy { $0.suggestion == nil })
        #expect(rows.filter { !$0.shown }.count == 6)
    }

    @Test func hiddenRowsLeadWithoutTheirTags() {
        // Without this visit's reasons the hidden rows still lead (room, then name), not scattered.
        let rows = hiddenLightsRows(fixtureLights, visibility: firstPassA, suggestions: [:])
        #expect(rows.prefix(6).allSatisfy { !$0.shown })
        #expect(rows.prefix(6).map(\.id) == lightIds([
            "bedroom_speaker_ring", "garage_router_status_led", "hall_thermostat_screen",
            "coffee_plug_led", "living_tv_backlight", "office_printer_status",
        ]))
    }

    @Test func taggedRowsLeadTheHiddenRows() throws {
        // Scenario B: the 4 suggested rows, then the manually hidden window_candles, then the shown.
        let suggestions = suggestHiddenLights(fixtureLights, registry: fixtureRegistry)
        let rows = hiddenLightsRows(fixtureLights, visibility: try visibilityB(), suggestions: suggestions)
        #expect(rows.prefix(4).allSatisfy { $0.suggestion != nil && !$0.shown })
        #expect(rows[4].id == "light.window_candles")
        #expect(!rows[4].shown)
        #expect(rows.dropFirst(5).allSatisfy { $0.shown })
    }

    @Test func failureCopyNamesWhatFailed() {
        #expect(HiddenLightsFailure.registryRead.message
            == "Couldn't read Home Assistant's entity list. Suggestions will run next time.")
        #expect(HiddenLightsFailure.lightsRead.message == "Couldn't read your lights from Home Assistant.")
        #expect(HiddenLightsFailure.save.message == "Couldn't save. Try again.")
    }

    @Test func lightWithoutDecisionIsShown() {
        let rows = hiddenLightsRows(fixtureLights, visibility: [:], suggestions: [:])
        #expect(rows.allSatisfy { $0.shown })
    }

    @Test func noAreaRoomIsOtherAndSortsLast() {
        let lights = [light("light.a", area: nil), light("light.b", area: "Zen"), light("light.c", area: " ")]
        let rows = hiddenLightsRows(lights, visibility: [:], suggestions: [:])
        #expect(rows.map(\.id) == ["light.b", "light.a", "light.c"])
        #expect(rows.map(\.room) == ["Zen", lightsRoomFallback, lightsRoomFallback])
    }

    // MARK: - Throttle

    @Test func syncIsDueWithoutAStampOrAfterSixHours() {
        let stamp = fixtureNow
        #expect(hiddenLightsSyncDue(lastRun: nil, now: stamp))
        #expect(!hiddenLightsSyncDue(lastRun: stamp, now: stamp.addingTimeInterval(6 * 3600 - 1)))
        #expect(hiddenLightsSyncDue(lastRun: stamp, now: stamp.addingTimeInterval(6 * 3600)))
    }

    @Test func syncIsDueWhenTheClockMovedBack() {
        #expect(hiddenLightsSyncDue(lastRun: fixtureNow, now: fixtureNow.addingTimeInterval(-60)))
    }

    // MARK: - Stored decisions

    @Test func droppedEntriesCountUnknownValues() {
        #expect(lightVisibilityDroppedEntries(#"{"light.a":"autoHidden","light.b":"sideways"}"#) == 1)
        #expect(lightVisibilityDroppedEntries(#"{"light.a":"autoHidden"}"#) == 0)
        #expect(lightVisibilityDroppedEntries("{}") == 0)
        #expect(lightVisibilityDroppedEntries("") == 0)
    }

    @Test func unreadableStoreReadsAsUnknownLoss() {
        #expect(lightVisibilityDroppedEntries("{not json") == nil)
        #expect(lightVisibilityDroppedEntries(#"["light.a"]"#) == nil)
    }
}
