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

    private func light(_ id: String, on: Bool = false, available: Bool = true, dimmable: Bool = false,
                       percent: Int? = nil) -> Light {
        Light(id: id, name: id, on: on, percent: percent, since: nil, available: available, area: "Den",
              dimmable: dimmable)
    }

    private func model(_ fake: Fake, first: [Light], after: [Light], hidden: Set<String> = [],
                       rereadError: String? = nil, reloads: Reloads = Reloads()) -> AllLightsModel {
        AllLightsModel(service: AllLightsService(
            load: { (AllLightsRead(lights: first, error: nil), hidden) },
            reread: { await fake.countReread(); return AllLightsRead(lights: after, error: rereadError) },
            call: { service, ids, data in try await fake.record(Call(service: service, ids: ids, data: data)) },
            reloadWidget: { reloads.count += 1 }))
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
}
