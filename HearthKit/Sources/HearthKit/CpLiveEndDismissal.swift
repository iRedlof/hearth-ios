import Foundation

/// How an ended Live Activity leaves the Lock Screen (ActivityKit's `ActivityUIDismissalPolicy`,
/// mapped by the app): ruling F-68 (owner, 2026-12-17), it disappears as soon as its run ends, with
/// no "Complete" card lingering for up to 4 h. The final content is still the last drawn.
public enum CpLiveEndDismissal: Equatable, Sendable {
    case immediate
}

/// Every end, with final content (a done run) or without, is immediate.
public func cpLiveEndDismissal(hasFinalContent: Bool) -> CpLiveEndDismissal { .immediate }
