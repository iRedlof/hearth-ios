import Foundation
import Testing
@testable import HearthKit

/// A tapped light tile stays pending (never flipped, ruling R5) until Home Assistant shows the
/// requested state, the entry outlives `lightPendingTTL`, or the light is gone or unavailable.
@Suite("A tapped light stays pending until Home Assistant confirms it")
struct LightsPendingTests {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)

    private func light(_ id: String, on: Bool, percent: Int? = nil, available: Bool = true) -> Light {
        Light(id: id, name: id, on: on, percent: percent, since: nil, available: available)
    }

    @Test func pendingHoldsUntilHAAgrees() {
        let lights = [light("light.desk", on: false)]
        let pending = ["light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(-3))]
        let result = applyLightPending(lights, pending: pending, now: t)
        #expect(result.lights == lights)
        #expect(result.lights[0].on == false)
        #expect(result.pendingIds == ["light.desk"])
        #expect(result.remaining == pending)
    }

    @Test func pendingClearsWhenHAAgrees() {
        let lights = [light("light.desk", on: true, percent: 80)]
        let pending = ["light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(-3))]
        let result = applyLightPending(lights, pending: pending, now: t)
        #expect(result.lights == lights)
        #expect(result.pendingIds.isEmpty)
        #expect(result.remaining.isEmpty)
    }

    @Test func pendingExpiresAfterTTL() {
        let lights = [light("light.desk", on: false)]
        let pending = ["light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(-11))]
        let result = applyLightPending(lights, pending: pending, now: t)
        #expect(result.lights == lights)
        #expect(result.lights[0].on == false)
        #expect(result.pendingIds.isEmpty)
        #expect(result.remaining.isEmpty)
    }

    @Test func pendingNeverChangesOnOrBrightness() {
        let lights = [light("light.desk", on: true, percent: 40), light("light.porch", on: false)]
        let pending = [
            "light.desk": LightPending(turnOn: false, at: t.addingTimeInterval(-1)),
            "light.porch": LightPending(turnOn: true, at: t.addingTimeInterval(-1)),
        ]
        let result = applyLightPending(lights, pending: pending, now: t)
        #expect(result.lights == lights)
        #expect(result.lights.map(\.on) == [true, false])
        #expect(result.lights.map(\.percent) == [40, nil])
        #expect(result.pendingIds == ["light.desk", "light.porch"])
    }

    @Test func pendingDropsForAGoneOrUnavailableLight() {
        let lights = [light("light.desk", on: false, available: false)]
        let pending = [
            "light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(-1)),
            "light.removed": LightPending(turnOn: true, at: t.addingTimeInterval(-1)),
        ]
        let result = applyLightPending(lights, pending: pending, now: t)
        #expect(result.lights == lights)
        #expect(result.pendingIds.isEmpty)
        #expect(result.remaining.isEmpty)
    }

    @Test func pendingJustUnderTTLIsStillLive() {
        let lights = [light("light.desk", on: false)]
        let live = LightPending(turnOn: true, at: t.addingTimeInterval(-(lightPendingTTL - 0.5)))
        #expect(applyLightPending(lights, pending: ["light.desk": live], now: t).pendingIds == ["light.desk"])
        let expired = LightPending(turnOn: true, at: t.addingTimeInterval(-lightPendingTTL))
        #expect(applyLightPending(lights, pending: ["light.desk": expired], now: t).pendingIds.isEmpty)
    }

    @Test func pendingFromAClockThatMovedBackExpiresAtOnce() {
        let lights = [light("light.desk", on: false)]
        let pending = ["light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(60))]
        let result = applyLightPending(lights, pending: pending, now: t)
        #expect(result.lights == lights)
        #expect(result.pendingIds.isEmpty)
        #expect(result.remaining.isEmpty)
        #expect(lightsNextReload(remaining: result.remaining, now: t) == nil)
    }

    @Test func nextReloadOnlyWhilePending() {
        #expect(lightsNextReload(remaining: [:], now: t) == nil)
        let remaining = ["light.desk": LightPending(turnOn: true, at: t)]
        // The step itself redraws at its end; the timed read is only for a step iOS ended, so it comes after the wait is over (QA-390).
        #expect(lightsNextReload(remaining: remaining, now: t) == t.addingTimeInterval(lightPendingTTL + lightStepLostDelay))
        let older = ["light.desk": LightPending(turnOn: true, at: t), "light.porch": LightPending(turnOn: true, at: t.addingTimeInterval(-4))]
        #expect(lightsNextReload(remaining: older, now: t) == t.addingTimeInterval(lightPendingTTL + lightStepLostDelay - 4))
    }

    /// A waiting tile takes no tap, so without an answer the widget must draw it live again by itself.
    @Test("The widget redraws when each waiting tap runs out, and the tile is a key again then",
          arguments: [0, 0.1, 0.3, 1.0 / 3, 0.7777777, 123.456789])
    func redrawsWhenTheWaitRunsOut(offset: TimeInterval) {
        let now = t.addingTimeInterval(offset)
        let lights = [light("light.desk", on: false), light("light.porch", on: false), light("light.hall", on: false)]
        let pending = ["light.desk": LightPending(turnOn: true, at: now.addingTimeInterval(-3)),
                       "light.porch": LightPending(turnOn: true, at: now.addingTimeInterval(-1)),
                       "light.hall": LightPending(turnOn: true, at: now.addingTimeInterval(-1))]
        let dates = lightsRedrawDates(remaining: pending, after: now)
        #expect(dates.count == 2)   // two taps of one moment: one redraw
        #expect(zip(dates, [7.0, 9.0]).allSatisfy { abs($0.timeIntervalSince(now) - $1) < 0.1 })
        #expect(applyLightPending(lights, pending: pending, now: dates[0]).pendingIds == ["light.porch", "light.hall"])
        #expect(applyLightPending(lights, pending: pending, now: dates[1]).pendingIds.isEmpty)
    }

    @Test func noRedrawIsPlannedWithoutAWaitingTap() {
        #expect(lightsRedrawDates(remaining: [:], after: t).isEmpty)
        #expect(lightsRedrawDates(remaining: ["light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(-60))], after: t).isEmpty)
    }

    @Test func pendingRecordRoundTripsThroughJSON() throws {
        let all = ["light.desk": LightPending(turnOn: true, at: t)]
        let data = try JSONEncoder().encode(all)
        #expect(try JSONDecoder().decode([String: LightPending].self, from: data) == all)
    }

    // MARK: The widget's cleanup (LightsPendingStore.drop)

    private let renderRead = Date(timeIntervalSince1970: 1_000)

    @Test("A light tapped again while the widget drew keeps its new tap")
    func reSetMidRenderSurvives() {
        let evaluated = ["light.a": LightPending(turnOn: true, at: renderRead.addingTimeInterval(-30))]
        let retapped = LightPending(turnOn: false, at: renderRead.addingTimeInterval(1))
        let kept = lightsPendingAfterDrop(current: ["light.a": retapped], ids: ["light.a"], evaluated: evaluated)
        #expect(kept == ["light.a": retapped])
    }

    @Test("An expired tap nobody touched since the render read it is dropped")
    func untouchedExpiredIsDropped() {
        let stale = LightPending(turnOn: true, at: renderRead.addingTimeInterval(-30))
        let live = LightPending(turnOn: false, at: renderRead.addingTimeInterval(-1))
        let current = ["light.a": stale, "light.b": live]
        let kept = lightsPendingAfterDrop(current: current, ids: ["light.a"], evaluated: current)
        #expect(kept == ["light.b": live])
    }

    @Test("A light first tapped while the widget drew keeps its tap")
    func addedMidRenderSurvives() {
        let stale = LightPending(turnOn: true, at: renderRead.addingTimeInterval(-30))
        let added = LightPending(turnOn: true, at: renderRead.addingTimeInterval(1))
        let kept = lightsPendingAfterDrop(current: ["light.a": stale, "light.new": added], ids: ["light.a"],
                                          evaluated: ["light.a": stale])
        #expect(kept == ["light.new": added])
    }

    // MARK: - The widget tap's wait for Home Assistant (ruling P22; to the end of the tile's own wait, QA-390)

    @Test func togglePollStopsWhenHomeAssistantShowsTheTarget() {
        #expect(lightTogglePollStep(on: true, available: true, turnOn: true, elapsed: 0.5) == .reached)
        #expect(lightTogglePollStep(on: false, available: true, turnOn: false, elapsed: 0.5) == .reached)
    }

    @Test func togglePollWaitsWhileHomeAssistantIsStale() {
        #expect(lightTogglePollStep(on: false, available: true, turnOn: true, elapsed: 0.5) == .wait)
        #expect(lightTogglePollStep(on: false, available: true, turnOn: true, elapsed: lightTogglePollLimit - 0.1) == .wait)
        // An unreadable or unavailable reading is no answer yet.
        #expect(lightTogglePollStep(on: nil, available: false, turnOn: true, elapsed: 1) == .wait)
        #expect(lightTogglePollStep(on: true, available: false, turnOn: true, elapsed: 1) == .wait)
    }

    @Test func togglePollGivesUpAfterItsLimit() {
        #expect(lightTogglePollStep(on: false, available: true, turnOn: true, elapsed: lightTogglePollLimit) == .giveUp)
        // A clock that moved back ends the wait rather than stretching it.
        #expect(lightTogglePollStep(on: false, available: true, turnOn: true, elapsed: -1) == .giveUp)
        #expect(lightTogglePollLimit == lightPendingTTL)
        #expect(lightTogglePollInterval == 0.5)
    }

    @Test func togglePollReadGetsOnlyTheTimeLeft() {
        #expect(lightTogglePollTimeLeft(elapsed: 0) == lightTogglePollLimit)
        #expect(lightTogglePollTimeLeft(elapsed: 9.5) == 0.5)
        #expect(lightTogglePollTimeLeft(elapsed: 11) == 0)
        #expect(lightTogglePollTimeLeft(elapsed: -1) == 0)   // clock moved back: no time
    }

    @Test func timeLimitedReadAnswersInTime() async {
        let value = await withinTimeLimit(1) { "read" }
        #expect(value == "read")
    }

    /// The read never answers (an hour), so only the 0.05 s limit can return it (ordering, no wall clock).
    @Test(.timeLimit(.minutes(1)))
    func timeLimitedReadGivesUpWhenSlow() async {
        let value: String? = await withinTimeLimit(0.05) {
            try? await Task.sleep(for: .seconds(3600))
            return "late"
        }
        #expect(value == nil)
    }

    @Test func timeLimitedReadWithNoTimeDoesNotRun() async {
        let ran = Ran()
        let value: String? = await withinTimeLimit(0) { await ran.mark(); return "read" }
        #expect(value == nil)
        #expect(await ran.count == 0)
    }

    private actor Ran {
        var count = 0
        func mark() { count += 1 }
    }
}

/// QA-98 (F-105 Q16, W-LIGHTS-TILE-PENDING): a tap on a tile already "Turning on…" the same way
/// is ignored, never sent again.
@Suite("A tap while a light is pending is ignored")
struct LightTapRepeatTests {
    private let t = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aSecondTapTheSameWayWhilePendingIsARepeat() {
        let pending = LightPending(turnOn: true, at: t.addingTimeInterval(-2))
        #expect(lightTapIsRepeat(pending, turnOn: true, now: t))
        #expect(lightTapIsRepeat(LightPending(turnOn: true, at: t), turnOn: true, now: t), "at once, too")
    }

    @Test func aNewTapIsNot() {
        #expect(!lightTapIsRepeat(nil, turnOn: true, now: t), "nothing pending")
        #expect(!lightTapIsRepeat(LightPending(turnOn: false, at: t.addingTimeInterval(-2)), turnOn: true, now: t),
                "the other way")
        #expect(!lightTapIsRepeat(LightPending(turnOn: true, at: t.addingTimeInterval(-lightPendingTTL)), turnOn: true,
                                  now: t), "its pending tap ran out")
        #expect(!lightTapIsRepeat(LightPending(turnOn: true, at: t.addingTimeInterval(5)), turnOn: true, now: t),
                "dated after now: the clock moved back")
    }

    /// The tile's pending look and the repeat agree: a tile drawn pending ignores its tap.
    @Test func aTileDrawnPendingIgnoresItsTap() {
        let pending = ["light.desk": LightPending(turnOn: true, at: t.addingTimeInterval(-3))]
        let drawn = applyLightPending([Light(id: "light.desk", name: "Desk", on: false, percent: nil, since: nil)],
                                      pending: pending, now: t)
        #expect(drawn.pendingIds == ["light.desk"])
        #expect(lightTapIsRepeat(pending["light.desk"], turnOn: true, now: t))
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The widget's intent asks before any read or call, and claims the tap before its read.
    @Test func theIntentChecksBeforeItSends() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent("Shared/LightToggleIntent.swift"), encoding: .utf8)
        let check = try #require(text.range(of: "lightTapIsRepeat(LightsPendingStore.load()[id]"))
        let claim = try #require(text.range(of: "LightsPendingStore.set(id, pending)"))
        let read = try #require(text.range(of: "await client.stateJson(id)"))
        let call = try #require(text.range(of: "client.callService(domain: \"light\""))
        #expect(check.lowerBound < claim.lowerBound && claim.lowerBound < read.lowerBound && read.lowerBound < call.lowerBound)
    }

    /// This tap's failure clears only its own mark: a newer tap the other way keeps its own (#296 review).
    @Test func aFailedTapClearsOnlyItsOwnMark() throws {
        let mine = LightPending(turnOn: true, at: t), newer = LightPending(turnOn: false, at: t.addingTimeInterval(1))
        #expect(lightsPendingAfterDrop(current: ["light.desk": newer], ids: ["light.desk"],
                                       evaluated: ["light.desk": mine]) == ["light.desk": newer])
        #expect(lightsPendingAfterDrop(current: ["light.desk": mine], ids: ["light.desk"],
                                       evaluated: ["light.desk": mine]).isEmpty)
        let text = try String(contentsOf: Self.root.appendingPathComponent("Shared/LightToggleIntent.swift"), encoding: .utf8)
        #expect(!text.contains("LightsPendingStore.set(id, nil)"))
        // One place for every end that is over: the failed read or call, the unavailable light, the confirmed change.
        #expect(text.components(separatedBy: "LightsPendingStore.drop([id], evaluated: [id: pending])").count == 2)
    }
}
