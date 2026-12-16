import Foundation
import Testing
@testable import HearthKit

/// Owner bug, TestFlight 86 (2026-12-16): Leave's step loaded for 65 s though the brain finished at
/// +1 s. After the intent returned, nothing free could close it: the extension's own wait is not
/// kept running on a phone, and WidgetKit rations push reloads (five widget pushes in 65 s). A
/// fast command now keeps the intent until it is done, and its re-read too, at most
/// `cpConfirmWaitBound`: the reload that follows an intent is free, so the step closes with it.
@Suite struct CpConfirmCloseTests {
    private static let id = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"

    @Test func fastCommandsKeepTheIntentUntilTheyAreDone() {
        for step: CpConfirmStep in [.perform("leave"), .perform("snooze", snoozeMinutes: 30), .perform("accept"),
                                    .perform("unsnooze"), .perform("rejoin"), .perform("still"), .perform("done"),
                                    .setAuto(.pause), .setAuto(.resume)] {
            #expect(cpConfirmWaitsForResult(step), "\(step)")
        }
        for step: CpConfirmStep in [.perform("join"), .setAuto(.join), .perform("stop")] {
            #expect(!cpConfirmWaitsForResult(step), "\(step): loading, then the brain's push and read")
        }
        #expect(cpConfirmWaitBound == 10, "a sandbox leave (4 s) and its paced re-read (3 s) fit")
    }

    @Test func aFindingStepTheIntentLeftBeforeItsOwnEndStillEnds() {
        // Live4 (2026-12-15): the leave's intent returned at its cap with the row done and the
        // re-read still running; the step had no doneAt, so "finding" had no end but the step's.
        let start = Date(timeIntervalSince1970: 3_000_000)
        let sending = CpConfirmSending(answer: "leave", requestIds: ["r1"], runId: "run", startedAt: start)
        let ends = cpConfirmFindingEnds(sending)
        #expect(ends == start.addingTimeInterval(cpConfirmWaitBound + cpConfirmFindingFor))
    }

    @Test func aWaitingHandOffReturnsAtTheCommandsEndNotItsSentMark() async {
        let marks = Marks()
        let task = await CpCommandHandoff.start(bound: 5, waitsForEnd: true) { onSent in
            await marks.add("posted")
            await onSent()
            try? await Task.sleep(for: .milliseconds(400))
            await marks.add("finished")
        }
        #expect(await marks.all == ["posted", "finished"], "returned only once the command ended")
        await task.value
    }

    @Test func aWaitingHandOffStillEndsAtItsBound() async {
        let started = Date()
        let task = await CpCommandHandoff.start(bound: 0.3, waitsForEnd: true) { onSent in
            await onSent()
            try? await Task.sleep(for: .seconds(3))
        }
        #expect(Date().timeIntervalSince(started) < 1.5, "a slow command falls back to loading")
        task.cancel()
    }

    @Test func aFastWaitPollsOftenAndWaitsForTheBrainsReRead() async {
        let reads = CloseReads()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in .accepted(requestId: Self.id) }, snapshotJson: {
            let n = await reads.next()
            // Running, then finished while the brain still re-reads (readingAfter), then settled.
            let outcome = n < 2 ? "running" : "finished"
            let reading: Any = n < 4 ? Self.id : NSNull()
            let body: [String: Any] = ["readingAfter": reading,
                                       "requests": [["id": Self.id, "outcome": outcome, "steps": []]]]
            return try JSONSerialization.data(withJSONObject: body)
        })
        let slept = CloseSlept()
        let result = await CpBrainCommandRun.$fastWait.withValue(true) {
            await CpBrainCommandRun.run(.action("leave")!, target: nil, requestId: Self.id, calls: calls,
                                        sleep: { await slept.add($0) })
        }
        #expect(result == .done)
        #expect(await reads.value >= 5, "kept reading until the re-read was done")
        #expect(await slept.all.allSatisfy { $0 == CpBrainCommandRun.fastPollInterval })
        #expect(CpBrainCommandRun.fastPollInterval <= 0.3)
    }

    @Test func anOrdinaryWaitIsDoneAtTheRowAsBefore() async {
        let reads = CloseReads()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in .accepted(requestId: Self.id) }, snapshotJson: {
            _ = await reads.next()
            let body: [String: Any] = ["readingAfter": Self.id,
                                       "requests": [["id": Self.id, "outcome": "finished", "steps": []]]]
            return try JSONSerialization.data(withJSONObject: body)
        })
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.id, calls: calls,
                                                 sleep: { _ in })
        #expect(result == .done)
        #expect(await reads.value == 1)
    }
}

actor CloseReads {
    private(set) var value = 0
    func next() -> Int { defer { value += 1 }; return value }
}

actor CloseSlept {
    private(set) var all: [TimeInterval] = []
    func add(_ value: TimeInterval) { all.append(value) }
}
