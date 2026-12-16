import Foundation

/// The second tap on a ChargePoint confirm step hands its command off instead of waiting for it
/// (owner, 2026-12-15: the step stayed on the widget until the join finished, 11 s on the sandbox
/// and up to a minute). WidgetKit does not redraw a widget while the App Intent behind its button
/// runs, and a reload asked for inside it has no effect (the Lights finding, #181). So the intent
/// returns as soon as the brain has the request (its 202, `CpBrainCommandRun.run`'s `onSent`): the
/// widget then draws the step loading ("Joining…"), and the command goes on in its own task to its
/// outcome, which then settles the step (`CpConfirmSending`). The brain's widget and Live Activity
/// pushes carry the new state as well.
public enum CpCommandHandoff {
    /// The longest an intent waits for the hand-off: the sandbox's 202 took about 0.7 s
    /// (2026-12-15), so this only bounds a slow Home Assistant.
    public static let bound: TimeInterval = 4

    /// Starts `command` in its own task and returns once it calls `onSent`, once it ends, or at
    /// `bound`, whichever comes first. The command runs on after the return; the task is returned
    /// for a caller that keeps it (or cancels it, when its time runs out).
    /// `waitsForEnd` (owner bug, TestFlight 86): the intent returns at the command's end, not at
    /// the hand-off, still at most `bound`. The reload that follows an intent is free, so a fast
    /// command's final state is drawn with it; after the return only budgeted reloads can draw it,
    /// and a phone does not keep the extension's own wait running.
    @discardableResult
    public static func start(bound: TimeInterval = bound, waitsForEnd: Bool = false,
                             _ command: @escaping @Sendable (_ onSent: @escaping @Sendable () async -> Void) async -> Void)
        async -> Task<Void, Never> {
        let gate = HandoffGate()
        let task = Task {
            await command { if !waitsForEnd { await gate.open() } }
            await gate.open()
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(bound))
            await gate.open()
        }
        await gate.wait()
        timer.cancel()
        return task
    }
}

/// Opens once; every wait before or after that returns.
private actor HandoffGate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func open() {
        guard !opened else { return }
        opened = true
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiting.append($0) }
    }
}

/// Whether a confirm's intent waits for the result before it returns. The owner chose the loading
/// ring plus the brain's push for every confirm (2026-12-16, option A in live5/00-compare.mp4): no
/// intent waits; the command's own follow-up read (`CpBrainCommandRun.fastWait`) still runs after.
public func cpConfirmWaitsForResult(_ step: CpConfirmStep) -> Bool { false }

/// The longest a fast command keeps its intent.
public let cpConfirmWaitBound: TimeInterval = 10
