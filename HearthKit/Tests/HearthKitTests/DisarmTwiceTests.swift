import Foundation
import Testing
@testable import HearthKit

/// Two quick taps on a Disarm that rests, both told that the alarm goes off, each all the way as the key's action goes it: the reading at the
/// tap, its answer handed on to the step, and the send.
@Suite("Two quick taps on a resting Disarm while the alarm goes off: one Disarm leaves")
struct DisarmTwiceTests {
    private static let panel = ArmHoldHome.panel, scope = "fixture"

    /// Opens once; whoever waits goes on then.
    private final class Gate: Sendable {
        private let stream: AsyncStream<Void>, end: AsyncStream<Void>.Continuation
        init() { (stream, end) = AsyncStream.makeStream(of: Void.self) }
        func open() { end.finish() }
        func wait() async { for await _ in stream {} }
    }

    /// What the home got, and what its alarm says: off once a Disarm has arrived.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var sends = 0, isOff = false
        var sent: Int { lock.withLock { sends } }
        func leaves() { lock.withLock { sends += 1 } }
        func arrives() { lock.withLock { isOff = true } }
        var reading: HaStateReading { ArmHoldHome.reading(DisarmTwiceTests.panel, lock.withLock { isOff } ? "disarmed" : "triggered", at: 1.2) }
    }

    /// One tap of the card with this number. `answers`: waited for before the home answers the tap's own reading; that answer is always from
    /// while the alarm went off. `out`: runs while the Disarm is on its way. Returns whether a Disarm began.
    private static func tap(_ store: HaStateStore, number: String, house: House, answers: @escaping @Sendable () async -> Void,
                            out: @escaping @Sendable () async -> Void = {}) async throws -> Bool {
        let tap = try await store.beginAlarmTap(expectedScope: scope, expectedRevision: number, entityID: panel, action: "disarm", limit: 60,
                                                now: { ArmHoldHome.at(1) }, read: {
            await answers()
            return ArmHoldHome.reading(panel, "triggered", at: 1.1)
        })
        guard let tap, let operation = tap.started.alarmOperation else { return false }
        let start = ContinuousClock().now
        let nobody = ArmNoticeKeeper(enabled: { false }, add: { _, _, _, _ in }, remove: { _, _ in }, failed: { _ in })
        _ = try await runAlarmStep(store: store, started: tap.started, operation: operation,
            clock: WidgetDispatchClock(tap: ArmHoldHome.at(1), now: { (ArmHoldHome.at(1), start) }, start: start), notices: nobody,
            signals: AlarmStepSignals(handedOver: {}, answered: {}), tapLook: tap.look, looks: 1, now: { ArmHoldHome.at(1) },
            read: { house.reading },
            send: { _, isAuthorized in
                guard isAuthorized() else { throw WidgetNotSent() }
                house.leaves()
                await out()
                house.arrives()
            }, wait: {}, redraw: {})
        return true
    }

    /// Both taps have asked the alarm before either is answered.
    @Test("The second answer comes with the first one's, while the first one's Disarm is on its way, or once that has ended",
          arguments: ["together", "on its way", "ended"])
    func oneLeaves(when: String) async throws {
        let home = ArmHoldHome(), store = home.store, house = House()
        try home.draw(at: -600)
        home.set(Self.panel, "armed_away")
        try home.draw(at: 0)
        #expect(home.card.actions == [.disarm] && home.card.disarmDimmed == true)
        let number = home.card.alarmRevision, firstAsks = Gate(), secondAsks = Gate(), secondAnswer = Gate(), secondIsOver = Gate()
        async let second = {
            defer { secondIsOver.open() }
            return try await Self.tap(store, number: number, house: house, answers: {
                secondAsks.open()
                await (when == "together" ? firstAsks : secondAnswer).wait()
            })
        }()
        let first = try await Self.tap(store, number: number, house: house, answers: {
            firstAsks.open()
            await secondAsks.wait()
        }, out: {
            guard when == "on its way" else { return }
            secondAnswer.open()
            await secondIsOver.wait()
        })
        secondAnswer.open()
        let begun = [first, try await second]
        #expect(house.sent == 1)
        #expect(begun.filter { $0 }.count == 1)
        #expect(when == "together" || begun == [true, false])
        #expect(try home.store.snapshot().alarmOperation == nil)        // `home`: its folder must stay until here
    }
}
