import Foundation
import HearthCore

/// QA-183: whether this account's brain takes Leave's target (its last snapshot's
/// `capabilities.leaveTarget`). Without it, for another scope, or once refused, Leave reads first.
public struct CpLeaveTargetFlag: Codable, Equatable, Sendable {
    public private(set) var scope: String
    private var takes: Bool
    /// What the brain last refused a target for (a brain rolled back since): it stays on the
    /// re-read path whatever a later snapshot says, so Leave can't get stuck on it.
    private var refused: HaBrainTarget?

    public init(scope: String, takes: Bool) { self.scope = scope; self.takes = takes }

    /// After a snapshot read for `scope`.
    public static func noting(_ kept: CpLeaveTargetFlag?, scope: String, takes: Bool) -> CpLeaveTargetFlag {
        var next = CpLeaveTargetFlag(scope: scope, takes: takes)
        if kept?.scope == scope { next.refused = kept?.refused }
        return next
    }

    /// After the brain refused `target`: off for the whole scope until a later snapshot.
    public static func refusing(_ target: HaBrainTarget?, scope: String) -> CpLeaveTargetFlag {
        var next = CpLeaveTargetFlag(scope: scope, takes: false)
        next.refused = target
        return next
    }

    public func names(_ target: HaBrainTarget?, scope: String) -> Bool {
        guard let target else { return false }
        return takes && self.scope == scope && refused != target
    }
}
