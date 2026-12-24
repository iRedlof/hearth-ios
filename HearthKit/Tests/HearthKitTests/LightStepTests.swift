import Foundation
import Testing
@testable import HearthKit

/// QA-390: a light's tap ends as soon as it is recorded, so the redraw after it says "Turning off…" at once. The command and
/// the wait for its result run on in a task of their own (`runLightStep`), and one redraw at their end shows what came of it.
@Suite("A light's command after its tap has ended")
struct LightStepTests {
    private static let tapped = Date(timeIntervalSince1970: 1_800_000_000)

    /// A made-up light on a clock that only `sleep` moves.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var clock = LightStepTests.tapped
        private var log: [String] = []
        private let shows: @Sendable (_ reads: Int, _ age: TimeInterval) throws -> LightReading
        private let mark: @Sendable (_ age: TimeInterval) -> LightTapMark
        private let sending: @Sendable () throws -> Void
        private var reads = 0

        init(shows: @escaping @Sendable (Int, TimeInterval) throws -> LightReading,
             mark: @escaping @Sendable (TimeInterval) -> LightTapMark = { _ in .mine },
             sending: @escaping @Sendable () throws -> Void = {}) {
            self.shows = shows; self.mark = mark; self.sending = sending
        }

        var events: [String] { lock.withLock { log } }
        var age: TimeInterval { lock.withLock { clock.timeIntervalSince(LightStepTests.tapped) } }
        var sends: Int { events.count { $0 == "send" } }

        func run(turnOn: Bool, sleepFails: Bool = false) async -> LightStepEnding {
            await runLightStep(turnOn: turnOn, tappedAt: LightStepTests.tapped, mark: { self.mark(self.age) }, read: {
                let (n, age) = self.lock.withLock { () -> (Int, TimeInterval) in
                    self.reads += 1; self.log.append("read")
                    return (self.reads, self.clock.timeIntervalSince(LightStepTests.tapped))
                }
                return try self.shows(n, age)
            }, send: { self.lock.withLock { self.log.append("send") }; try self.sending() },
            now: { self.lock.withLock { self.clock } }, sleep: { seconds in
                if sleepFails { throw CancellationError() }
                self.lock.withLock { self.clock += seconds }
            })
        }
    }

    private struct Refused: Error {}

    @Test("Read once, sent once, then read until the light shows it", arguments: [true, false])
    func sentOnceAndConfirmed(turnOn: Bool) async {
        let house = House(shows: { _, age in LightReading(on: age >= 1 ? turnOn : !turnOn, available: true) })
        #expect(await house.run(turnOn: turnOn) == .shown)
        #expect(house.events == ["read", "send", "read", "read"])
        #expect(house.age == 1)
    }

    /// It was given up after 3 s before, and a light that answered later waited for a timed refresh.
    @Test("A light that answers after 5 s is still shown by the same step")
    func slowAnswer() async {
        let house = House(shows: { _, age in LightReading(on: age < 5, available: true) })
        #expect(await house.run(turnOn: false) == .shown)
        #expect(house.age == 5)
        #expect(house.sends == 1)
    }

    @Test("No answer: it ends when the tile stops waiting, never later, with one command sent")
    func noAnswer() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) })
        #expect(await house.run(turnOn: false) == .noAnswer)
        #expect(house.age == lightPendingTTL)
        #expect(house.sends == 1)
    }

    @Test("Reads that fail after the command are no answer yet")
    func failedReadsAreNoAnswer() async {
        let house = House(shows: { n, age in
            if n > 1, age < 2 { throw Refused() }
            return LightReading(on: age < 2, available: age != 2)
        })
        #expect(await house.run(turnOn: false) == .shown)
        #expect(house.age == 2.5)
    }

    @Test("A refused command ends at once and is never sent again")
    func refused() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, sending: { throw Refused() })
        #expect(await house.run(turnOn: false) == .failed)
        #expect(house.events == ["read", "send"])
    }

    @Test("An unavailable or unreadable light is sent nothing")
    func nothingSentBlind() async {
        let gone = House(shows: { _, _ in LightReading(on: false, available: false) })
        #expect(await gone.run(turnOn: true) == .unavailable)
        #expect(gone.events == ["read"])
        let unread = House(shows: { _, _ in throw Refused() })
        #expect(await unread.run(turnOn: true) == .failed)
        #expect(unread.events == ["read"])
    }

    @Test("A tap that no longer counts is sent nothing", arguments: [LightTapMark.gone, .replaced])
    func staleTapSendsNothing(mark: LightTapMark) async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, mark: { _ in mark })
        #expect(await house.run(turnOn: false) == (mark == .replaced ? .replaced : .failed))
        #expect(house.sends == 0)
    }

    /// The redraw after the tap can find the change first; a second size of the widget may still wait, so the end redraws.
    @Test("The mark dropped by a drawing that saw the change ends the wait")
    func confirmedByADrawing() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, mark: { $0 >= 1 ? .gone : .mine })
        #expect(await house.run(turnOn: false) == .shown)
        #expect(house.age == 1)
    }

    @Test("A newer tap takes over: the older step stops and leaves the redraw to it")
    func newerTap() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, mark: { $0 >= 1 ? .replaced : .mine })
        #expect(await house.run(turnOn: false) == .replaced)
        #expect(!LightStepEnding.replaced.redraws)
    }

    @Test("iOS taking the time back ends it without a redraw; the tile's own schedule reads")
    func stopped() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) })
        #expect(await house.run(turnOn: false, sleepFails: true) == .stopped)
        #expect(!LightStepEnding.stopped.redraws)
    }

    @Test("Every other end redraws once: the result or the failure needs no further tap")
    func everyEndRedraws() {
        #expect(LightStepEnding.allCases.filter(\.redraws) == [.shown, .noAnswer, .unavailable, .failed])
    }

    @Test("The mark is this tap's, a newer one's, or gone")
    func marks() {
        let mine = LightPending(turnOn: true, at: Self.tapped), newer = LightPending(turnOn: false, at: Self.tapped + 1)
        #expect(LightTapMark(stored: mine, tap: mine) == .mine)
        #expect(LightTapMark(stored: newer, tap: mine) == .replaced)
        #expect(LightTapMark(stored: nil, tap: mine) == .gone)
    }

    // MARK: The intent's wiring

    private static func source() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Shared/LightToggleIntent.swift"), encoding: .utf8)
    }

    /// iOS draws nothing while an intent runs, so nothing that talks to Home Assistant may be awaited in it.
    @Test("The tap's own code waits for nothing: the command runs in the handed-off step")
    func theIntentAwaitsNothing() throws {
        let text = try Self.source()
        let change = try #require(text.range(of: "private func change()")), run = try #require(text.range(of: "private static func run("))
        let body = text[change.lowerBound..<run.lowerBound]
        #expect(body.contains("widgetStepPerform(begin:"))
        #expect(body.components(separatedBy: "await ").count == 2, "only the step's own")
        #expect(body.contains("step: { pending in\n                await Self.run("))
        #expect(body.contains("awake.onExpiry { task.cancel() }"))
    }

    @Test("The send is stopped when late, signed out, or no longer this tap's; the end redraws")
    func theSendIsGuarded() throws {
        let text = try Self.source()
        #expect(text.contains("isAuthorized: { clock.inTime(id: \"light\") && isCurrent() }"))
        #expect(text.contains("if ending.redraws { WidgetReloads.changed(kind: LightsPageStore.widgetKind) }"))
    }
}
