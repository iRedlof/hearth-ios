import Foundation
import HearthCore

public extension CpLiveContent {
    /// `planned` (`activityStaleDate`) as it may be sent at `now`: never a time already past. Cards
    /// started with one stayed off the Lock Screen (QA-429). The card says by itself that its time ran
    /// out. An open step then runs until its own end; past that, it stays stale.
    func sentStaleDate(_ planned: Date?, at now: Date) -> Date? {
        guard let planned, planned <= now else { return planned }
        return pendingStep == nil ? nil : stepUntil.flatMap { $0 > now ? $0 : nil }
    }
}
