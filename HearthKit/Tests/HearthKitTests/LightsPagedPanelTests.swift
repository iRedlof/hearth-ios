import Foundation
import Testing
@testable import HearthKit

/// One page of the Lights widget, built from the parity fixture (Appendix B.4 and B.5).
@Suite("The Lights widget draws one page of lights under its header counts")
struct LightsPagedPanelTests {
    private let unreachable = "Can't reach Home Assistant"

    private func panel(_ snap: LightsSnapshot = snapA, hidden: Set<String> = autoHiddenA,
                       pending: [String: LightPending] = [:], stored: LightsPageState? = nil,
                       size: PanelSize = .large) -> (panel: LightsPagedPanel, page: LightsPageState,
                                                     remaining: [String: LightPending]) {
        lightsPagedPanel(snap, hidden: hidden, pending: pending, stored: stored, size: size, now: fixtureNow)
    }

    private func tile(_ panel: LightsPagedPanel, _ id: String) throws -> PanelTile {
        try #require(panel.tiles.first { $0.id == id })
    }

    @Test func headerScenarioA() throws {
        let (p, page, _) = panel()
        #expect(lightsHeaderCounts(onCount: p.onCount, total: p.total) == ("3 on", "of 35"))
        #expect(p.tiles.map(\.id) == Array(expectedOrderA.prefix(10)))
        #expect(p.pageCount == 4)
        #expect(p.page == 0)
        #expect(p.onSignature == fixtureOnSignature)
        #expect(page == LightsPageState(page: 0, onSignature: fixtureOnSignature))
        #expect(p.empty == nil)
        #expect(p.prompt == nil)
        #expect(p.notice == nil)
        #expect(p.checked == "10:00 AM")
    }

    @Test func headerScenarioB() {
        let (p, _, _) = panel(snapB, hidden: hiddenB, size: .medium)
        #expect(lightsHeaderCounts(onCount: p.onCount, total: p.total) == ("3 on", "of 36"))
        #expect(p.pageCount == 6)
        #expect(p.tiles.map(\.id) == Array(expectedOrderB.prefix(6)))
    }

    @Test func allOffHeader() {
        #expect(lightsHeaderCounts(onCount: 0, total: 35) == (nil, "All off · 35"))
    }

    @Test("A hidden light that is on counts nowhere: not in the pill, the total or the signature")
    func hiddenLitLightCountsNowhere() {
        let (p, _, _) = panel()
        #expect(autoHiddenA.contains("light.coffee_plug_led"))
        #expect(p.onCount == 3)
        #expect(p.total == 35)
        #expect(!p.onSignature.contains("coffee_plug_led"))
    }

    @Test func noVisibleLights() {
        let (p, page, _) = panel(hidden: Set(fixtureLights.map(\.id)), stored: LightsPageState(page: 3, onSignature: ""))
        #expect(p.tiles.isEmpty)
        #expect(p.empty == "No lights to show")
        #expect(p.pageCount == 1)
        #expect(p.page == 0)
        #expect(page.page == 0)
        #expect(p.prompt == nil)
        #expect((p.onCount, p.total) == (0, 0))
    }

    @Test("A stored page is kept, and clamps to the last page when the count shrinks")
    func storedPageClamps() {
        let kept = panel(stored: LightsPageState(page: 3, onSignature: fixtureOnSignature)).panel
        #expect(kept.page == 3)
        #expect(kept.tiles.map(\.id) == lightIds(["reading_lamp", "front_door_sconces", "path_lights",
                                                  "porch_light", "string_lights"]))
        let clamped = panel(stored: LightsPageState(page: 9, onSignature: fixtureOnSignature), size: .large)
        #expect(clamped.panel.page == 3)
        #expect(clamped.page.page == 3)
    }

    @Test("A changed lit set returns to the first page")
    func changedLitSetResets() {
        let (p, page, _) = panel(stored: LightsPageState(page: 2, onSignature: "light.desk_lamp"))
        #expect(p.page == 0)
        #expect(page == LightsPageState(page: 0, onSignature: fixtureOnSignature))
    }

    @Test("Tiles read as today's: On · 80%, On, Off, Unavailable; each carries its toggle target")
    func tileReadings() throws {
        let (p, _, _) = panel()
        let island = try tile(p, "light.kitchen_island")
        #expect(island.reading == "On · 80%")
        #expect(island.lit && island.live && !island.turnOn)
        let chandelier = try tile(p, "light.dining_chandelier")
        #expect(chandelier.reading == "Off")
        #expect(!chandelier.lit && chandelier.live && chandelier.turnOn)
        let closet = try tile(p, "light.closet_light")
        #expect(closet.reading == "Unavailable")
        #expect(!closet.lit && !closet.live)
        #expect(p.tiles.allSatisfy { $0.icon == "lightbulb.fill" })
        #expect(p.pending.isEmpty)
    }

    @Test func pendingTileReads() throws {
        let pending = ["light.pantry_light": LightPending(turnOn: true, at: fixtureNow.addingTimeInterval(-2))]
        let (p, _, remaining) = panel(pending: pending, stored: LightsPageState(page: 1, onSignature: fixtureOnSignature))
        let pantry = try tile(p, "light.pantry_light")
        #expect(pantry.reading == "Turning on…")
        #expect(!pantry.lit)
        #expect(pantry.turnOn)
        #expect(pantry.live)
        #expect(p.pending == ["light.pantry_light"])
        #expect(remaining == pending)
        #expect(p.onCount == 3)
    }

    @Test("A pending turn-off keeps the light lit and on its page, reading Turning off…")
    func pendingTurnOffReads() throws {
        let pending = ["light.desk_lamp": LightPending(turnOn: false, at: fixtureNow.addingTimeInterval(-2))]
        let (p, _, _) = panel(pending: pending)
        let desk = try tile(p, "light.desk_lamp")
        #expect(desk.reading == "Turning off…")
        #expect(desk.lit)
        #expect(!desk.turnOn)
        #expect(p.pending == ["light.desk_lamp"])
    }

    /// The entry a timeline already holds for the moment a tap runs out: iOS may refuse the redraw its step asks for, and what was
    /// read before the light answered must not then stand there as if it were still so (QA-390).
    @Test("A tap that runs out with nothing read since says No answer, never the old state", arguments: [true, false])
    func ranOutUnread(turnOn: Bool) throws {
        let id = turnOn ? "light.pantry_light" : "light.desk_lamp"
        let tap = LightPending(turnOn: turnOn, at: fixtureNow.addingTimeInterval(-1))
        let stored = turnOn ? LightsPageState(page: 1, onSignature: fixtureOnSignature) : nil
        let end = try #require(lightsRedrawDates(remaining: [id: tap], after: fixtureNow).first)
        let later = lightsPagedPanel(snapA, hidden: autoHiddenA, pending: [id: tap], stored: stored, size: .large,
                                     readAt: fixtureNow, now: end).panel
        let shown = try tile(later, id)
        #expect(shown.reading == "No answer")
        #expect(shown.showsTap && shown.live)
        #expect(shown.turnOn == turnOn, "its tap asks for the same again")
        #expect(later.pending.isEmpty, "a key again")
        let others = later.tiles.filter { $0.id != id }
        #expect(!others.isEmpty && others.allSatisfy { $0.reading != "No answer" })
    }

    @Test("A light read after its tap ran out shows what was read")
    func ranOutThenRead() throws {
        let old = ["light.desk_lamp": LightPending(turnOn: false, at: fixtureNow.addingTimeInterval(-lightPendingTTL - 1))]
        let (p, _, remaining) = panel(pending: old)
        #expect(try tile(p, "light.desk_lamp").reading.hasPrefix("On"))
        #expect(remaining.isEmpty)
    }

    @Test("Only the page's pending lights are marked; an expired tap is dropped")
    func pendingScopedToPage() {
        let pending = [
            "light.porch_light": LightPending(turnOn: true, at: fixtureNow.addingTimeInterval(-2)),
            "light.pantry_light": LightPending(turnOn: true, at: fixtureNow.addingTimeInterval(-60)),
        ]
        let (p, _, remaining) = panel(pending: pending)
        #expect(p.pending.isEmpty)
        #expect(Set(remaining.keys) == ["light.porch_light"])
    }

    @Test("Not set up: the connect prompt, no tiles, no stamp")
    func setup() {
        let snap = LightsSnapshot(summary: lightsSummary([], now: fixtureNow), checkedAt: "", state: .setup)
        let (p, _, _) = panel(snap)
        #expect(p.prompt == PanelPrompt(message: "Connect Home Assistant", action: .connect, keyOnly: true))
        #expect(p.tiles.isEmpty)
        #expect(p.checked == nil)
        #expect(p.empty == nil)
    }

    @Test("Loading shows the checking prompt")
    func loading() {
        let (p, _, _) = panel(.loading)
        #expect(p.prompt == PanelPrompt(message: "Checking…", action: nil))
        #expect(p.empty == nil)
    }

    @Test("A failed read keeps the last-known lights, unavailable and untappable, with the reason and time")
    func failedLastKnown() {
        let failed = LightsSnapshot(summary: snapA.summary, checkedAt: "10:00 AM", state: .failed,
                                    error: unreachable, lights: fixtureLights)
        let (p, _, _) = panel(failed)
        #expect(p.prompt == nil)
        #expect(p.notice == "\(unreachable) · last checked 10:00 AM")
        #expect(p.checked == nil)
        #expect(p.tiles.count == 10)
        #expect(p.tiles.allSatisfy { !$0.live && !$0.lit && $0.reading == "Unavailable" })
    }

    @Test("A home with no lights says none were found, in place of the tiles")
    func emptyHome() {
        let empty = LightsSnapshot(summary: lightsSummary([], now: fixtureNow), checkedAt: "10:00 AM", state: .empty)
        let (p, _, _) = panel(empty)
        #expect(p.prompt?.message == "No lights found")
        #expect(p.tiles.isEmpty)
        #expect(p.empty == nil)
    }

    /// A failed read as the widget gets it: `mapLightsSnapshot` keeps the last good reading's lights
    /// (`lightsLastKnown`), every one unavailable and off, with no check time.
    private var failedA: LightsSnapshot {
        mapLightsSnapshot(HaConfig(baseUrl: "https://example.com", token: "inert", entityId: ""),
                          reply: .failure(HaError(unreachable)), previous: snapA, now: fixtureNow)
    }

    @Test("A failed read says how many lights there are, never a false All off")
    func failedHeaderCountsLights() {
        let snap = failedA
        #expect(snap.state == .failed)
        #expect(snap.checkedAt == "")
        #expect(snap.lights.count == fixtureLights.count)
        #expect(snap.lights.allSatisfy { !$0.available })
        let (p, _, _) = panel(snap)
        #expect(p.lastKnown)
        #expect(p.onCount == 0)
        #expect(p.total == 35)
        #expect(p.header == (nil, "35 lights"))
        #expect(lightsHeaderCounts(onCount: 0, total: 1, lastKnown: true) == (nil, "1 light"))
        #expect(lightsHeaderCounts(onCount: 0, total: 35, lastKnown: false) == (nil, "All off · 35"))
    }

    @Test("A good read is not last known, and its header is the counts")
    func readyHeaderIsCounts() {
        let (p, _, _) = panel()
        #expect(!p.lastKnown)
        #expect(p.header == ("3 on", "of 35"))
    }

    @Test("A failed read keeps the stored page (clamped) instead of resetting to the first")
    func failedKeepsStoredPage() {
        let stored = LightsPageState(page: 2, onSignature: fixtureOnSignature)
        let (p, page, _) = panel(failedA, stored: stored)
        #expect(p.page == 2)
        #expect(page == stored)
        #expect(p.onSignature == fixtureOnSignature)
        let clamped = panel(failedA, stored: LightsPageState(page: 9, onSignature: fixtureOnSignature))
        #expect(clamped.panel.page == 3)
        #expect(clamped.page == LightsPageState(page: 3, onSignature: fixtureOnSignature))
    }

    @Test("A failed read with no stored page draws the first")
    func failedWithoutStoredPage() {
        let (p, page, _) = panel(failedA)
        #expect(p.page == 0)
        #expect(page.page == 0)
    }

    @Test("A failed read with nothing last known shows the reason in place of the tiles")
    func failedEmpty() {
        let failed = LightsSnapshot(summary: lightsSummary([], now: fixtureNow), checkedAt: "", state: .failed,
                                    error: unreachable)
        let (p, _, _) = panel(failed)
        #expect(p.prompt == PanelPrompt(message: unreachable, action: nil))
        #expect(p.notice == nil)
        #expect(p.empty == nil)
    }
}
