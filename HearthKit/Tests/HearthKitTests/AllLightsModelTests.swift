import Foundation
import Testing
@testable import HearthKit

/// All lights' actions against a fake service: never a real Home Assistant. No action flips a light
/// locally (ruling R5); rows wait as pending, then show what the re-read says.
@MainActor
@Suite("All lights actions wait for Home Assistant, then re-read and reload the widget")
struct AllLightsModelTests {
    private struct Call: Equatable {
        let service: String; let ids: [String]; let data: [String: Int]
    }

    /// Records calls and re-reads; a call can be held open until `release()`.
    private actor Fake {
        var calls: [Call] = []
        var rereads = 0
        var holding = false
        var failWith: HaError?
        private var waiter: CheckedContinuation<Void, Never>?

        func hold() { holding = true }
        func fail(_ error: HaError) { failWith = error }
        func record(_ call: Call) async throws {
            calls.append(call)
            if holding { await withCheckedContinuation { waiter = $0 } }
            if let failWith { throw failWith }
        }
        func release() { waiter?.resume(); waiter = nil; holding = false }
        func countReread() { rereads += 1 }
    }

    @MainActor private final class Reloads { var count = 0 }

    /// The model's clock: a wait moves it on by the time asked, with no real sleep.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = Date(timeIntervalSince1970: 1_800_000_000)
        private(set) var waits: [TimeInterval] = []
        var now: Date { lock.withLock { time } }
        func wait(_ seconds: TimeInterval) { lock.withLock { waits.append(seconds); time += seconds } }
        func set(_ date: Date) { lock.withLock { time = date } }
    }

    /// The re-reads in turn; the last repeats.
    private final class Rereads: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [[Light]]
        init(_ queue: [[Light]]) { self.queue = queue }
        func next() -> [Light] { lock.withLock { queue.count > 1 ? queue.removeFirst() : queue.first ?? [] } }
    }

    private func light(_ id: String, on: Bool = false, available: Bool = true, dimmable: Bool = false,
                       percent: Int? = nil) -> Light {
        Light(id: id, name: id, on: on, percent: percent, since: nil, available: available, area: "Den",
              dimmable: dimmable)
    }

    private func model(_ fake: Fake, first: [Light], after: [Light], hidden: Set<String> = [],
                       rereadError: String? = nil, reloads: Reloads = Reloads(), clock: Clock = Clock(),
                       rereads: [[Light]]? = nil, onWait: @escaping @MainActor @Sendable () -> Void = {},
                       hiddenPass: @escaping @MainActor @Sendable (AllLightsRead) async -> Set<String>? = { _ in nil })
        -> AllLightsModel {
        let queue = Rereads(rereads ?? [after])
        return AllLightsModel(service: AllLightsService(
            load: { (AllLightsRead(lights: first, error: nil), hidden) },
            hiddenPass: hiddenPass,
            reread: { await fake.countReread(); return AllLightsRead(lights: queue.next(), error: rereadError) },
            call: { service, ids, data in try await fake.record(Call(service: service, ids: ids, data: data)) },
            reloadWidget: { reloads.count += 1 },
            now: { clock.now },
            wait: { onWait(); clock.wait($0) }))
    }

    /// Lets the action's task reach its held call.
    private func waitForCall(_ fake: Fake) async {
        for _ in 0..<1_000 where await fake.calls.isEmpty { await Task.yield() }
    }

    @Test func togglePendsWithoutFlippingThenShowsTheReread() async {
        let fake = Fake(); await fake.hold()
        let reloads = Reloads()
        let m = model(fake, first: [light("light.a")], after: [light("light.a", on: true)], reloads: reloads)
        await m.load()
        let task = Task { await m.toggle("light.a") }
        await waitForCall(fake)
        #expect(m.pending == ["light.a"])
        #expect(m.lights.first?.on == false)   // real state while waiting
        #expect(reloads.count == 0)
        await fake.release(); await task.value
        #expect(await fake.calls == [Call(service: "turn_on", ids: ["light.a"], data: [:])])
        #expect(m.pending.isEmpty)
        #expect(m.lights.first?.on == true)
        #expect(await fake.rereads == 1); #expect(reloads.count == 1)
    }

    @Test func toggleOnLightSendsTurnOff() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a", on: true)], after: [light("light.a")])
        await m.load(); await m.toggle("light.a")
        #expect(await fake.calls.map(\.service) == ["turn_off"])
    }

    @Test func unavailableLightSendsNothing() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a", available: false)], after: [])
        await m.load(); await m.toggle("light.a"); await m.toggle("light.unknown")
        #expect(await fake.calls.isEmpty); #expect(await fake.rereads == 0)
    }

    @Test func failedCallShowsTheErrorAndTheRealState() async {
        let fake = Fake(); await fake.fail(HaError("Home Assistant replied 500", code: 500))
        let reloads = Reloads()
        let m = model(fake, first: [light("light.a")], after: [light("light.a")], reloads: reloads)
        await m.load(); await m.toggle("light.a")
        #expect(m.actionError == "Home Assistant replied 500")
        #expect(m.pending.isEmpty); #expect(m.lights.first?.on == false)
        #expect(await fake.rereads == 1); #expect(reloads.count == 1)
    }

    @Test func brightnessSendsClampedPercentOnRelease() async {
        let fake = Fake()
        let lit = light("light.a", on: true, dimmable: true, percent: 80)
        let m = model(fake, first: [lit], after: [lit])
        await m.load()
        await m.setBrightness("light.a", value: 0.2)
        await m.setBrightness("light.a", value: 42.6)
        #expect(await fake.calls == [Call(service: "turn_on", ids: ["light.a"], data: ["brightness_pct": 1]),
                                     Call(service: "turn_on", ids: ["light.a"], data: ["brightness_pct": 43])])
    }

    @Test func pendingBrightnessHoldsTheReleasedLevel() async {
        let fake = Fake(); await fake.hold()
        let lit = light("light.a", on: true, dimmable: true, percent: 80)
        let m = model(fake, first: [lit], after: [light("light.a", on: true, dimmable: true, percent: 43)])
        await m.load()
        let task = Task { await m.setBrightness("light.a", value: 42.6) }
        await waitForCall(fake)
        #expect(m.pendingBrightness == ["light.a": 43])
        #expect(m.lights.first?.percent == 80)   // HA's value is untouched while waiting
        await fake.release(); await task.value
        #expect(m.pendingBrightness.isEmpty)
        #expect(m.lights.first?.percent == 43)
    }

    @Test func failedBrightnessRestoresTheRealLevel() async {
        let fake = Fake(); await fake.hold(); await fake.fail(HaError("Home Assistant replied 500", code: 500))
        let lit = light("light.a", on: true, dimmable: true, percent: 80)
        let m = model(fake, first: [lit], after: [lit])
        await m.load()
        let task = Task { await m.setBrightness("light.a", value: 20) }
        await waitForCall(fake)
        #expect(m.pendingBrightness == ["light.a": 20])
        await fake.release(); await task.value
        #expect(m.pendingBrightness.isEmpty)
        #expect(m.lights.first?.percent == 80)
        #expect(m.actionError == "Home Assistant replied 500")
    }

    @Test func brightnessIgnoredForALightWithoutTheBar() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a", on: true)], after: [])
        await m.load(); await m.setBrightness("light.a", value: 50)
        #expect(await fake.calls.isEmpty)
    }

    @Test func allOffIsOneCallSkippingHidden() async {
        let fake = Fake()
        let m = model(fake, first: fixtureLights, after: fixtureLights, hidden: autoHiddenA)
        await m.load(); await m.allOff()
        #expect(await fake.calls == [Call(service: "turn_off",
                                          ids: ["light.kitchen_island", "light.floor_lamp", "light.desk_lamp"], data: [:])])
    }

    @Test func allOffWithNothingOnSendsNothing() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a")], after: [])
        await m.load(); await m.allOff()
        #expect(await fake.calls.isEmpty)
    }

    @Test func pendingLightIsNotSentTwice() async {
        let fake = Fake(); await fake.hold()
        let m = model(fake, first: [light("light.a", on: true)], after: [light("light.a")])
        await m.load()
        let first = Task { await m.toggle("light.a") }
        await waitForCall(fake)
        await m.toggle("light.a"); await m.allOff()
        await fake.release(); await first.value
        #expect(await fake.calls.count == 1)
    }

    @Test func failedRereadKeepsItsError() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a")], after: [light("light.a", available: false)],
                      rereadError: "Can't reach Home Assistant")
        await m.load()
        #expect(m.loaded); #expect(m.readError == nil)
        await m.toggle("light.a")
        #expect(m.readError == "Can't reach Home Assistant")
    }

    // MARK: - Waiting for Home Assistant to show the change (ruling P21)

    @Test func staleRereadKeepsThePendingUntilHomeAssistantShowsTheChange() async {
        let fake = Fake()
        let clock = Clock(), reloads = Reloads()
        let off = light("light.a"), on = light("light.a", on: true)
        let m = model(fake, first: [off], after: [], reloads: reloads, clock: clock, rereads: [[off], [off], [on]])
        await m.load()
        await m.toggle("light.a")
        #expect(await fake.rereads == 3)
        #expect(clock.waits == [lightsPendingReloadDelay, lightsPendingReloadDelay])
        #expect(m.pending.isEmpty)
        #expect(m.lights.first?.on == true)
        #expect(reloads.count == 1)
    }

    @Test func rowStaysPendingWhileTheRereadIsStale() async {
        let fake = Fake()
        let off = light("light.a"), on = light("light.a", on: true)
        let spy = Spy()
        let m = model(fake, first: [off], after: [], rereads: [[off], [on]], onWait: { spy.look() })
        spy.model = m
        await m.load(); await m.toggle("light.a")
        // While waiting between re-reads: still pending, still the real (stale) state, no reload yet.
        #expect(spy.pending == [["light.a"]])
        #expect(spy.on == [false])
        #expect(m.pending.isEmpty)
        #expect(m.lights.first?.on == true)
    }

    /// What the model showed each time it waited between re-reads.
    @MainActor private final class Spy {
        var model: AllLightsModel?
        var pending: [Set<String>] = []
        var on: [Bool?] = []
        func look() {
            pending.append(model?.pending ?? [])
            on.append(model?.lights.first?.on)
        }
    }

    @Test func pendingGivesUpAfterTheTTLAndShowsTheRealState() async {
        let fake = Fake()
        let clock = Clock(), reloads = Reloads()
        let m = model(fake, first: [light("light.a")], after: [light("light.a")], reloads: reloads, clock: clock)
        await m.load()
        await m.toggle("light.a")
        // One re-read at once, then one every delay until lightPendingTTL has passed.
        let expectedWaits = Int((lightPendingTTL / lightsPendingReloadDelay).rounded(.up))
        #expect(clock.waits.count == expectedWaits)
        #expect(await fake.rereads == expectedWaits + 1)
        #expect(m.pending.isEmpty)
        #expect(m.lights.first?.on == false)
        #expect(m.actionError == nil)
        #expect(reloads.count == 1)
    }

    @Test func clockMovedBackEndsTheWait() async {
        let fake = Fake(); await fake.hold()
        let clock = Clock()
        let m = model(fake, first: [light("light.a")], after: [light("light.a")], clock: clock)
        await m.load()
        let task = Task { await m.toggle("light.a") }
        await waitForCall(fake)
        clock.set(Date(timeIntervalSince1970: 1_000))
        await fake.release(); await task.value
        #expect(m.pending.isEmpty)
        #expect(clock.waits.isEmpty)
        #expect(await fake.rereads == 1)
    }

    @Test func failedCallRereadsOnceWithoutWaiting() async {
        let fake = Fake(); await fake.fail(HaError("Home Assistant replied 500", code: 500))
        let clock = Clock()
        let m = model(fake, first: [light("light.a")], after: [light("light.a")], clock: clock)
        await m.load(); await m.toggle("light.a")
        #expect(clock.waits.isEmpty)
        #expect(await fake.rereads == 1)
        #expect(m.actionError == "Home Assistant replied 500")
    }

    @Test func brightnessWithinOnePercentConfirms() async {
        let fake = Fake()
        let clock = Clock()
        let lit = light("light.a", on: true, dimmable: true, percent: 80)
        let m = model(fake, first: [lit], after: [light("light.a", on: true, dimmable: true, percent: 44)],
                      clock: clock)
        await m.load()
        await m.setBrightness("light.a", value: 43)
        #expect(clock.waits.isEmpty)
        #expect(await fake.rereads == 1)
        #expect(m.lights.first?.percent == 44)
    }

    @Test func staleBrightnessKeepsTheReleasedLevelUntilConfirmed() async {
        let fake = Fake()
        let clock = Clock()
        let lit = light("light.a", on: true, dimmable: true, percent: 80)
        let m = model(fake, first: [lit], after: [], clock: clock,
                      rereads: [[lit], [light("light.a", on: true, dimmable: true, percent: 43)]])
        await m.load()
        await m.setBrightness("light.a", value: 43)
        #expect(clock.waits == [lightsPendingReloadDelay])
        #expect(m.pendingBrightness.isEmpty)
        #expect(m.lights.first?.percent == 43)
    }

    @Test func allOffReleasesEachLightAsHomeAssistantShowsIt() async {
        let fake = Fake()
        let a = light("light.a", on: true), b = light("light.b", on: true)
        let m = model(fake, first: [a, b], after: [],
                      rereads: [[light("light.a"), b], [light("light.a"), light("light.b")]])
        await m.load()
        await m.allOff()
        #expect(await fake.rereads == 2)
        #expect(m.pending.isEmpty)
        #expect(m.lights.allSatisfy { !$0.on })
    }

    @Test func targetReachedRules() {
        let on80 = light("light.a", on: true, dimmable: true, percent: 80)
        #expect(allLightsTargetReached(on80, target: AllLightsTarget(on: true, percent: nil)))
        #expect(!allLightsTargetReached(on80, target: AllLightsTarget(on: false, percent: nil)))
        #expect(allLightsTargetReached(on80, target: AllLightsTarget(on: true, percent: 79)))
        #expect(allLightsTargetReached(on80, target: AllLightsTarget(on: true, percent: 81)))
        #expect(!allLightsTargetReached(on80, target: AllLightsTarget(on: true, percent: 78)))
        // A light that reports no level, is gone or is unavailable has nothing more to wait for.
        #expect(allLightsTargetReached(light("light.a", on: true, dimmable: true),
                                       target: AllLightsTarget(on: true, percent: 40)))
        #expect(allLightsTargetReached(nil, target: AllLightsTarget(on: true, percent: nil)))
        #expect(allLightsTargetReached(light("light.a", available: false), target: AllLightsTarget(on: true, percent: nil)))
    }

    // MARK: - The hidden-lights pass runs after the lights show

    @Test func loadShowsTheLightsBeforeThePassThenTakesItsHiddenIds() async {
        let fake = Fake()
        let gate = Gate()
        let m = model(fake, first: [light("light.a"), light("light.b")], after: [], hidden: ["light.a"],
                      hiddenPass: { _ in await gate.wait(); return ["light.b"] })
        let task = Task { await m.load() }
        for _ in 0..<1_000 where !m.loaded { await Task.yield() }
        #expect(m.loaded)
        #expect(m.lights.count == 2)
        #expect(m.hidden == ["light.a"])
        await gate.open(); await task.value
        #expect(m.hidden == ["light.b"])
    }

    @Test func passThatRecordsNothingKeepsTheStoredHiddenIds() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a")], after: [], hidden: ["light.a"], hiddenPass: { _ in nil })
        await m.load()
        #expect(m.hidden == ["light.a"])
    }

    @Test func failedReadSkipsThePass() async {
        let ran = Reloads()
        let m = AllLightsModel(service: AllLightsService(
            load: { (AllLightsRead(lights: [], error: "Can't reach Home Assistant"), []) },
            hiddenPass: { _ in ran.count += 1; return ["light.a"] },
            reread: { AllLightsRead(lights: [], error: nil) },
            call: { _, _, _ in }, reloadWidget: {}))
        await m.load()
        #expect(ran.count == 0)
        #expect(m.hidden.isEmpty)
    }

    // MARK: - All off waits for the pass when a light has no decision (ruling P27)

    @Test func allOffWaitsForThePassWhileALightIsUndecided() async {
        let fake = Fake()
        let gate = Gate()
        let lit = [light("light.led", on: true), light("light.lamp", on: true)]
        let m = AllLightsModel(service: AllLightsService(
            load: { (AllLightsRead(lights: lit, error: nil), []) },
            hiddenPass: { _ in await gate.wait(); return ["light.led"] },
            undecided: { lights in lights.contains { $0.id == "light.led" } },
            reread: { AllLightsRead(lights: [], error: nil) },
            call: { service, ids, data in try await fake.record(Call(service: service, ids: ids, data: data)) },
            reloadWidget: {}, now: { Date(timeIntervalSince1970: 1_800_000_000) }, wait: { _ in }))
        let task = Task { await m.load() }
        for _ in 0..<1_000 where !m.loaded { await Task.yield() }
        #expect(m.loaded)
        #expect(m.awaitingHiddenPass)
        #expect(!m.allOffAvailable)
        await m.allOff()
        #expect(await fake.calls.isEmpty)   // the LED the pass is about to hide is never turned off
        await gate.open(); await task.value
        #expect(!m.awaitingHiddenPass)
        #expect(m.allOffAvailable)
        await m.allOff()
        #expect(await fake.calls == [Call(service: "turn_off", ids: ["light.lamp"], data: [:])])
    }

    @Test func allOffIsReadyAtOnceWhenEveryLightIsDecided() async {
        let fake = Fake()
        let gate = Gate()
        let m = AllLightsModel(service: AllLightsService(
            load: { (AllLightsRead(lights: [light("light.lamp", on: true)], error: nil), []) },
            hiddenPass: { _ in await gate.wait(); return nil },
            undecided: { _ in false },
            reread: { AllLightsRead(lights: [], error: nil) },
            call: { _, _, _ in }, reloadWidget: {}))
        let task = Task { await m.load() }
        for _ in 0..<1_000 where !m.loaded { await Task.yield() }
        #expect(!m.awaitingHiddenPass)
        #expect(m.allOffAvailable)
        await gate.open(); await task.value
        _ = fake
    }

    @Test func allOffIsUnavailableBeforeTheLoadAndWithNothingOn() async {
        let fake = Fake()
        let m = model(fake, first: [light("light.a")], after: [])
        #expect(!m.allOffAvailable)
        await m.load()
        #expect(!m.allOffAvailable)
    }

    /// Holds the hidden-lights pass until opened.
    private actor Gate {
        private var opened = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async { if !opened { await withCheckedContinuation { waiter = $0 } } }
        func open() { opened = true; waiter?.resume(); waiter = nil }
    }
}
