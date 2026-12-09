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
}
