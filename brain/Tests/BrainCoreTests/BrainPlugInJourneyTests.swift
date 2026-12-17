import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The owner's whole charge on a fake ChargePoint and a fake clock (0.3.15): Join, an offer, Auto
/// accepts, the spot is held, the car is plugged in, it charges with numbers that move, and the
/// session ends. It pins what the owner feels on the phone, so a slower brain fails here: the
/// plug-in on the Live Activity within 60 s, the kW and kWh with it, then new numbers every
/// 2.5 min, and the run's end. On 0.3.9 to 0.3.14 the numbers moved every 5 min (and only every
/// 10 min when ChargePoint's numbers stood still, `PushPolicy.refreshAfter`): the fake clock gives
/// the same cadences on both, so the 12-14 / 12-16 difference was ChargePoint's numbers, not a
/// change in the brain.
@Suite struct BrainPlugInJourneyTests {
    enum Phase: Sendable { case inLine, offer, held, charging, finished }

    /// ChargePoint, scripted by phase: an accept moves the offer to the hold, as ChargePoint does.
    final class Journey: @unchecked Sendable {
        private let lock = NSLock()
        private var phase = Phase.inLine
        private var offerAt = Date()
        private var heldAt = Date()
        private var reads = 0
        var now: Phase { lock.withLock { phase } }
        var detailReads: Int { lock.withLock { reads } }

        func set(_ next: Phase, at date: Date) {
            lock.withLock {
                phase = next
                if next == .offer { offerAt = date }
            }
        }

        func install(on stub: StubChargePoint, clock: ManualClock) {
            stub.respond(.accept) { [self] _ in
                lock.withLock {
                    if phase == .offer { phase = .held; heldAt = clock.now() }
                }
                return .http(200, body: StubActionBodies.acknowledged)
            }
            stub.respond(.userStatus) { [self] _ in
                let (phase, offerAt, heldAt) = lock.withLock { (self.phase, self.offerAt, self.heldAt) }
                let body: String = switch phase {
                case .inLine: StubActionBodies.waiting
                case .offer: StubAutoBodies.offer(now: offerAt, secondsLeft: 600)
                case .held: StubAutoBodies.held(now: heldAt, secondsLeft: 1800)
                case .charging: BrainLiveReadsTests.chargingInLine
                case .finished: StubBodies.idle
                }
                return .http(200, body: body)
            }
            stub.respond(.chargingDetail) { [self] _ in
                let n = lock.withLock { reads += 1; return reads }
                return .http(200, body: BrainLiveReadsTests.detail(kwh: Double(n) * 0.6, kw: 6.0 + Double(n % 3)))
            }
        }
    }

    /// The Live Activity updates sent so far, with when they were sent (drained every 30 s, as the
    /// production sender drains at once).
    final class Sent: @unchecked Sendable {
        var updates: [(at: Date, content: CpLiveContent)] = []
        func take(_ h: RuntimeHarness) async {
            let all = await h.pushesSent().filter { $0.token == PushFixtures.activity && $0.event == "update" }
            for push in all.dropFirst(updates.count) {
                if let content = try? push.contentState() { updates.append((h.clock.now(), content)) }
            }
        }
    }

    static func runFor(_ h: RuntimeHarness, _ seconds: TimeInterval, _ sent: Sent) async {
        var left = seconds
        while left > 0 {
            let step = min(30, left)
            await h.runFor(step)
            await sent.take(h)
            left -= step
        }
    }

    @Test func joinOfferAcceptHoldPlugInChargeFinish() async throws {
        let h = try await BrainRunPushTests.phoneRun(acceptMode: .rightAway, auto: true)
        defer { h.cleanup() }
        let journey = Journey()
        journey.install(on: h.stub, clock: h.clock)
        let sent = Sent()
        await Self.runFor(h, 60, sent)

        // The offer: Auto accepts it at once, and the spot is held.
        journey.set(.offer, at: h.clock.now())
        await Self.runFor(h, 60, sent)
        #expect(h.stub.count(.accept) == 1, "Auto accepted")
        #expect(journey.now == .held)
        #expect(sent.updates.last?.content.phase == .held, "the activity shows the hold")

        // Held for a while, then plugged in.
        await Self.runFor(h, 5 * 60, sent)
        let pluggedIn = h.clock.now()
        journey.set(.charging, at: pluggedIn)
        await Self.runFor(h, 20 * 60, sent)

        let charging = sent.updates.filter { $0.at > pluggedIn && $0.content.phase == .charging }
        let first = try #require(charging.first)
        #expect(first.at.timeIntervalSince(pluggedIn) <= 60, "the plug-in is on the activity within a minute")
        #expect(first.content.kwh != nil, "with the kWh at once")
        #expect(first.content.portNote?.text.contains("kW") == true, "and the kW: \(String(describing: first.content.portNote))")
        let gaps = zip(charging, charging.dropFirst()).map { $1.at.timeIntervalSince($0.at) }
        #expect(gaps.count >= 6, "\(gaps)")
        #expect(gaps.allSatisfy { (120...180).contains($0) }, "new numbers every 2–3 min: \(gaps)")

        // The session ends: the run ends with it, and the activity is ended.
        journey.set(.finished, at: h.clock.now())
        await Self.runFor(h, 3 * 60, sent)
        #expect(await h.runtime.runRecord == nil)
        #expect(h.logs.lines.contains { $0.contains("Run ended: charging finished") })
        #expect(await h.pushesSent().contains { $0.event == "end" })
    }
}
