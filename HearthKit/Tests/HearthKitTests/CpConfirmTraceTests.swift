import Foundation
import Testing
@testable import HearthKit

/// The confirm trace (owner, 2026-12-16): the last confirms on this phone, with what closed each
/// step and when, kept privacy-safe so the next slow report carries its own evidence.
@Suite struct CpConfirmTraceTests {
    private static let tap = Date(timeIntervalSince1970: 1_800_000_000)
    private static let run = "6f1c2a9e-0d4b-4e7a-9c3f-1b2a3c4d5e6f"

    private static func event(_ kind: CpConfirmTraceEvent.Kind, after seconds: TimeInterval = 0,
                              run: String = run, closer: CpConfirmTraceEvent.Closer? = nil,
                              outcome: String? = nil) -> CpConfirmTraceEvent {
        CpConfirmTraceEvent(kind: kind, at: tap.addingTimeInterval(seconds), run: run, surface: "widget",
                            command: "leave", sinceTap: kind == .tap ? nil : seconds, closer: closer,
                            outcome: outcome, build: "88")
    }

    // MARK: - The ring

    @Test func theRingKeepsTheLastFiftyNewestLast() {
        var events: [CpConfirmTraceEvent] = []
        for n in 0..<60 { events = cpConfirmTrace(adding: Self.event(.tap, after: TimeInterval(n)), to: events) }
        #expect(events.count == cpConfirmTraceKept)
        #expect(cpConfirmTraceKept == 50)
        #expect(events.first?.at == Self.tap.addingTimeInterval(10), "the oldest went first")
        #expect(events.last?.at == Self.tap.addingTimeInterval(59))
    }

    @Test func aRunIsShortenedToEightCharacters() {
        let event = CpConfirmTraceEvent(kind: .tap, at: Self.tap, run: Self.run, surface: "widget", command: "join",
                                        build: "88")
        #expect(event.run == "6f1c2a9e")
    }

    @Test func aRunIsClosedOnce() {
        var events = cpConfirmTrace(adding: Self.event(.tap), to: [])
        #expect(!cpConfirmTraceClosed(events, run: Self.run))
        events = cpConfirmTrace(adding: Self.event(.closed, after: 2, closer: .push, outcome: "done"), to: events)
        #expect(cpConfirmTraceClosed(events, run: Self.run))
        #expect(cpConfirmTraceClosed(events, run: "6f1c2a9e"), "the short id matches too")
        #expect(!cpConfirmTraceClosed(events, run: "other-run"))
    }

    @Test func aCommandIsNamedByItsKindOnly() {
        #expect(cpConfirmTraceCommand(.perform("snooze", snoozeMinutes: 30)) == "snooze")
        #expect(cpConfirmTraceCommand(.setAuto(.join)) == "auto.join")
        #expect(cpConfirmTraceCommand(.openExcludedChargers) == "excludedChargers")
    }

    // MARK: - What closed the step

    @Test func noAnswerIsTheTimeout() {
        let closer = cpConfirmCloser(outcome: .noAnswer, stamp: CpConfirmReloadStamp(cause: .appForeground, at: Self.tap),
                                     expectedReloadAt: nil, now: Self.tap.addingTimeInterval(1))
        #expect(closer == .timeout)
    }

    @Test func aFreshStampNamesTheReload() {
        let now = Self.tap.addingTimeInterval(30)
        for cause: CpConfirmTraceEvent.Closer in [.appForeground, .ownWait, .intentReturn] {
            let stamp = CpConfirmReloadStamp(cause: cause, at: now.addingTimeInterval(-2))
            #expect(cpConfirmCloser(outcome: .done, stamp: stamp, expectedReloadAt: nil, now: now) == cause)
        }
    }

    @Test func anOldStampIsNotTheCause() {
        let now = Self.tap.addingTimeInterval(30)
        let stamp = CpConfirmReloadStamp(cause: .appForeground, at: now.addingTimeInterval(-cpConfirmStampFresh - 1))
        #expect(cpConfirmCloser(outcome: .done, stamp: stamp, expectedReloadAt: nil, now: now) == .push)
    }

    @Test func theWidgetsOwnScheduledReloadIsAnExtensionRead() {
        let now = Self.tap.addingTimeInterval(12.4)
        let scheduled = Self.tap.addingTimeInterval(12)
        #expect(cpConfirmCloser(outcome: .done, stamp: nil, expectedReloadAt: scheduled, now: now) == .extensionRead)
        // Well before the scheduled reload, nothing of the phone's own asked: the brain's push.
        #expect(cpConfirmCloser(outcome: .done, stamp: nil, expectedReloadAt: scheduled,
                                now: Self.tap.addingTimeInterval(4)) == .push)
    }

    // MARK: - The text

    @Test func theTextListsEachRunWithItsTimingsAndNothingPrivate() {
        var events: [CpConfirmTraceEvent] = []
        events = cpConfirmTrace(adding: Self.event(.tap), to: events)
        events = cpConfirmTrace(adding: Self.event(.intentReturned, after: 0.4), to: events)
        events = cpConfirmTrace(adding: Self.event(.commandEnded, after: 1.6, outcome: "done"), to: events)
        events = cpConfirmTrace(adding: Self.event(.closed, after: 2.1, closer: .push, outcome: "done"), to: events)
        let text = cpConfirmTraceText(events, timeZone: TimeZone(identifier: "UTC")!)
        #expect(text.hasPrefix("Confirm log (last 50, newest last)"))
        #expect(text.contains("leave · widget · build 88 · run 6f1c2a9e"), "\(text)")
        #expect(text.contains("tap 08:00:00"), "\(text)")
        #expect(text.contains("intent returned +0.4 s"), "\(text)")
        #expect(text.contains("command ended +1.6 s (done)"), "\(text)")
        #expect(text.contains("closed +2.1 s by push (done)"), "\(text)")
        #expect(!text.contains(Self.run), "only the short run id")
    }

    @Test func anEmptyTraceSaysSo() {
        #expect(cpConfirmTraceText([], timeZone: .current) == "Confirm log: no confirms recorded yet")
    }

    @Test func eventsRoundTripAsJSON() throws {
        let events = [Self.event(.tap), Self.event(.closed, after: 3, closer: .extensionRead, outcome: "done")]
        let data = try JSONEncoder().encode(events)
        #expect(try JSONDecoder().decode([CpConfirmTraceEvent].self, from: data) == events)
        let json = String(decoding: data, as: UTF8.self)
        for word in ["token", "origin", "email", "name"] { #expect(!json.contains(word), "\(word)") }
    }
}
