import Foundation

/// Coming to the foreground in brain mode (Simulator QA F13). A warm foreground inside the
/// 2-minute plug window sent no `checkPlugs`, and only that send bumped the app, so Home and the
/// Live Activity kept their last brain answer: opening Hearth from an offer alert could show a
/// stale "In line #3" card with no Accept. Every foreground in brain mode now reads the brain once
/// (read-only: never a ChargePoint call) and redraws; only `checkPlugs` keeps its gate.
public enum CpBrainForeground {
    /// One foreground at a time: a second one at the same moment shares the first's read.
    public static let gate = CpBrainPlugAskGate()

    /// `askPlugs`: `CpBrainPlugCheck`, true when it asked (its own re-read is then this
    /// foreground's one read). `redraw`: Home, the widget and the Live Activity, from that read.
    /// False outside brain mode, where nothing runs.
    @discardableResult
    public static func run(brainMode: Bool, askPlugs: () async -> Bool, read: () async -> Void,
                           redraw: () async -> Void) async -> Bool {
        guard brainMode else { return false }
        if !(await askPlugs()) { await read() }
        await redraw()
        return true
    }

    /// A good brain answer this young, since the alert arrived, is what a tap on it would read again.
    public static let justRead: TimeInterval = 10

    /// Whether a tap on a ChargePoint alert reads the brain itself (#292 review). With Hearth already
    /// open (`active`) nothing else does: no foreground follows the tap. Coming from the background
    /// one does, and reads. `lastRead`: when the last good read began; one asked before the alert may
    /// not show what the alert is about.
    public static func alertTapReads(active: Bool, alertAt: Date, lastRead: Date?, now: Date) -> Bool {
        guard active else { return false }
        guard let lastRead, lastRead >= alertAt else { return true }
        let age = now.timeIntervalSince(lastRead)
        return age < 0 || age >= justRead
    }

    /// A tapped alert's read. It joins a read already running; when that one began before the alert,
    /// its answer may miss what the alert is about, so it reads once more after it, at most once.
    public static func readForAlert(at alertAt: Date, gate: CpBrainPlugAskGate = gate,
                                    _ read: @escaping @Sendable () async -> Bool) async {
        let running = await gate.began
        let (joined, own) = AsyncStream<Void>.makeStream()
        _ = await gate.run { own.yield(); return await read() }
        own.finish()
        for await _ in joined { return }     // its own read ran
        if let running, running < alertAt { _ = await gate.run(read) }
    }
}
