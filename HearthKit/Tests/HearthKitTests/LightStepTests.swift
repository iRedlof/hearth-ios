import Foundation
import Testing
@testable import HearthKit

/// QA-390: a light's tap waits only briefly for its result (`LightTapWait`). In time, the redraw after the tap shows it; if not, that
/// redraw says "Turning off…", the command and its reads run on by themselves (`runLightStep`), and one redraw at their end shows it.
@Suite("A light's command after its tap has ended")
struct LightStepTests {
    private static let tapped = Date(timeIntervalSince1970: 1_800_000_000)

    /// A made-up light on a clock that only `sleep` moves.
    private final class House: @unchecked Sendable {
        private let lock = NSLock()
        private var clock = LightStepTests.tapped
        private var log: [String] = []
        private let shows: @Sendable (_ reads: Int, _ age: TimeInterval) throws -> LightReading
        private let replaced: @Sendable (_ age: TimeInterval) -> Bool
        private let sending: @Sendable () throws -> Void
        private var reads = 0

        init(shows: @escaping @Sendable (Int, TimeInterval) throws -> LightReading,
             replaced: @escaping @Sendable (TimeInterval) -> Bool = { _ in false },
             sending: @escaping @Sendable () throws -> Void = {}) {
            self.shows = shows; self.replaced = replaced; self.sending = sending
        }

        var events: [String] { lock.withLock { log } }
        var age: TimeInterval { lock.withLock { clock.timeIntervalSince(LightStepTests.tapped) } }
        var sends: Int { events.count { $0 == "send" } }

        func run(turnOn: Bool, sleepFails: Bool = false, mayLeave: Bool = true) async -> LightStepEnding {
            await runLightStep(turnOn: turnOn, tappedAt: LightStepTests.tapped, isReplaced: { self.replaced(self.age) }, read: {
                let (n, age) = self.lock.withLock { () -> (Int, TimeInterval) in
                    self.reads += 1; self.log.append("read")
                    return (self.reads, self.clock.timeIntervalSince(LightStepTests.tapped))
                }
                return try self.shows(n, age)
            }, mayLeave: { mayLeave }, send: { leaves in
                guard leaves() else { throw Refused() }
                self.lock.withLock { self.log.append("send") }
                try self.sending()
            },
            now: { self.lock.withLock { self.clock } }, sleep: { seconds in
                if sleepFails { throw CancellationError() }
                self.lock.withLock { self.clock += seconds }
            })
        }
    }

    private struct Refused: Error {}
    /// A date so far on keeps no more than a tenth of a microsecond.
    private func near(_ a: TimeInterval, _ b: TimeInterval) -> Bool { abs(a - b) < 0.001 }

    /// A light that changes as it answers is read before the tap stops waiting, so its result needs no redraw of its own.
    @Test("The first reads come early enough for the tap itself to show a quick light")
    func quickLight() async {
        let house = House(shows: { _, age in LightReading(on: age < 0.3, available: true) })
        #expect(await house.run(turnOn: false) == .shown)
        #expect(house.age < 0.301)
        #expect(lightStepFirstReads.reduce(0, +) < lightTapWaitLimit)
    }

    // MARK: The tap's own short wait

    @Test("A result in time is the tap's to show: the step asks for no redraw")
    func endedInTime() async {
        let wait = LightTapWait()
        async let shown = wait.ending(within: 30)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(!wait.end(.shown))
        #expect(await shown == .shown)
    }

    @Test("A result that came before the tap looked is not lost")
    func endedBefore() async {
        let wait = LightTapWait()
        #expect(!wait.end(.failed))
        #expect(await wait.ending(within: 30) == .failed)
    }

    @Test("Out of time: the tap ends without a result, and the step asks for the redraw", arguments: [0.02, 0, -1])
    func outOfTime(seconds: TimeInterval) async {
        let wait = LightTapWait()
        #expect(await wait.ending(within: seconds) == nil)
        #expect(wait.end(.shown))
    }

    /// Neither side may rely on the other: a result both left alone would never be drawn.
    @Test("However the end and the limit meet, exactly one side redraws")
    func exactlyOneRedraws() async {
        for _ in 0..<50 {
            let wait = LightTapWait()
            async let tap = wait.ending(within: 0.001)
            let step = Task.detached { () -> Bool in
                try? await Task.sleep(for: .microseconds(Int.random(in: 500...1500)))
                return wait.end(.shown)
            }
            let tapRedraws = await tap != nil, stepRedraws = await step.value
            #expect(tapRedraws != stepRedraws)
        }
    }

    @Test("Read once, sent once, then read until the light shows it", arguments: [true, false])
    func sentOnceAndConfirmed(turnOn: Bool) async {
        let house = House(shows: { _, age in LightReading(on: age >= 1 ? turnOn : !turnOn, available: true) })
        #expect(await house.run(turnOn: turnOn) == .shown)
        #expect(house.events == ["read", "send", "read", "read", "read", "read"])
        #expect(near(house.age, 1))
    }

    /// It was given up after 3 s before, and a light that answered later waited for a timed refresh.
    @Test("A light that answers after 5 s is still shown by the same step")
    func slowAnswer() async {
        let house = House(shows: { _, age in LightReading(on: age < 5, available: true) })
        #expect(await house.run(turnOn: false) == .shown)
        #expect(near(house.age, 5))
        #expect(house.sends == 1)
    }

    @Test("No answer: it ends when the tile stops waiting, never later, with one command sent")
    func noAnswer() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) })
        #expect(await house.run(turnOn: false) == .noAnswer)
        #expect(near(house.age, lightPendingTTL) && house.age <= lightPendingTTL + 0.001)
        #expect(house.sends == 1)
    }

    @Test("Reads that fail after the command are no answer yet")
    func failedReadsAreNoAnswer() async {
        let house = House(shows: { n, age in
            if n > 1, age < 2 { throw Refused() }
            return LightReading(on: age < 2, available: age < 1 || age > 2.4)
        })
        #expect(await house.run(turnOn: false) == .shown)
        #expect(near(house.age, 2.5))
    }

    @Test("A refused command ends at once and is never sent again")
    func refused() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, sending: { throw HaError("Bad request", code: 400) })
        #expect(await house.run(turnOn: false) == .failed)
        #expect(house.events == ["read", "send"])
    }

    /// A timeout, a lost connection or a 5xx doesn't say that nothing was switched, nor does a 401 (QA-354).
    @Test("A command whose answer was lost may have arrived: read on, never sent again", arguments: [nil, 500, 504, 401] as [Int?])
    func unknownDelivery(code: Int?) async {
        let late = House(shows: { _, age in LightReading(on: age < 2, available: true) }, sending: { throw HaError("lost", code: code ?? 0) })
        #expect(await late.run(turnOn: false) == .shown)
        #expect(near(late.age, 2) && late.sends == 1)
        let never = House(shows: { _, _ in LightReading(on: true, available: true) }, sending: { throw HaError("lost", code: code ?? 0) })
        #expect(await never.run(turnOn: false) == .noAnswer)
        #expect(near(never.age, lightPendingTTL) && never.sends == 1)
    }

    @Test("A command stopped before it left ends at once")
    func neverLeft() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) })
        #expect(await house.run(turnOn: false, mayLeave: false) == .failed)
        #expect(house.events == ["read"])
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

    @Test("A tap a newer one replaced before the command is sent nothing")
    func replacedBeforeTheSend() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, replaced: { _ in true })
        #expect(await house.run(turnOn: false) == .replaced)
        #expect(house.sends == 0)
    }

    @Test("A newer tap takes over: the older step stops and leaves the redraw to it")
    func newerTap() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) }, replaced: { $0 >= 1 })
        #expect(await house.run(turnOn: false) == .replaced)
        #expect(!LightStepEnding.replaced.redraws)
    }

    @Test("iOS taking the time back: the tile waits on, and one redraw is asked for all the same")
    func stopped() async {
        let house = House(shows: { _, _ in LightReading(on: true, available: true) })
        #expect(await house.run(turnOn: false, sleepFails: true) == .stopped)
        #expect(LightStepEnding.stopped.redraws && !LightStepEnding.stopped.clearsMark)
    }

    @Test("Every end but a newer tap's redraws once: the result or the failure needs no further tap")
    func everyEndRedraws() {
        #expect(LightStepEnding.allCases.filter { !$0.redraws } == [.replaced])
        #expect(LightStepEnding.allCases.filter(\.clearsMark) == [.shown, .unavailable, .failed])
    }

    /// The redraw after the tap drops the mark when it finds the light changed, but also when Home Assistant didn't answer it.
    @Test("Only a newer tap replaces this one; a mark a drawing dropped doesn't hold the command back")
    func onlyANewerTapReplaces() {
        let mine = LightPending(turnOn: true, at: Self.tapped), newer = LightPending(turnOn: false, at: Self.tapped + 1)
        #expect(!lightTapIsReplaced(stored: mine, tap: mine))
        #expect(lightTapIsReplaced(stored: newer, tap: mine))
        #expect(!lightTapIsReplaced(stored: nil, tap: mine))
    }

    // MARK: The intent's wiring

    private static func source() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Shared/LightToggleIntent.swift"), encoding: .utf8)
    }

    /// iOS draws nothing while an intent runs, so nothing that talks to Home Assistant may be awaited in it but by the short wait,
    /// which is counted from the tap: a slow read or command can't stretch it.
    @Test("The tap's own code waits only its short time: the command runs in the handed-off step")
    func theIntentWaitsBriefly() throws {
        let text = try Self.source()
        let change = try #require(text.range(of: "private func change()")), run = try #require(text.range(of: "private static func run("))
        let body = text[change.lowerBound..<run.lowerBound]
        #expect(body.contains("widgetStepPerform(begin:"))
        #expect(body.components(separatedBy: "await ").count == 3, "only the step's own and the short wait")
        #expect(body.contains("await wait.ending(within: min(lightTapWaitLimit, lightTapWaitLimit - Date.now.timeIntervalSince(begun.at)))"))
        #expect(body.contains("ending.redraws { WidgetReloads.changed(kind: LightsPageStore.widgetKind) }"))
        #expect(body.contains("step: { pending in\n            await Self.run("))
        #expect(body.contains("awake.onExpiry { task.cancel() }"))
    }

    @Test("The send is stopped when late, signed out, or no longer this tap's; the end redraws")
    func theSendIsGuarded() throws {
        let text = try Self.source()
        #expect(text.contains("clock.inTime(id: \"light\") && isCurrent()\n"))
        #expect(text.contains("isAuthorized: mayLeave)"))
        #expect(text.contains("if wait.end(ending), ending.redraws { WidgetReloads.changed(kind: LightsPageStore.widgetKind) }"))
    }
}
