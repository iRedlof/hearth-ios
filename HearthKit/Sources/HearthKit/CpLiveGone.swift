import Foundation

/// QA-58: one phone diagnostic (`liveActivity gone`) for each ActivityKit `.ended` / `.dismissed`
/// change of a Hearth card, so a card that vanished can be told apart afterwards: Hearth's own ends
/// already say "end" first, the brain's journal says "Live Activity end"; anything else was iOS or
/// a swipe. `.dismissed` is off the screen (a swipe, or iOS removing it); `.ended` is ended but
/// may still show. Never a token or account data.
public struct CpLiveGoneNote: Equatable, Sendable {
    public let name = "gone"
    /// "dismissed" / "ended".
    public let reason: String
    /// The phase it showed (`CpLivePhase`).
    public let state: String
    /// How long since its content's last state (the brain's time, else its reading's), bucketed:
    /// "s<60", "m<10", "m<60", "h<8", "h>=8" (ActivityKit's 8-hour cap), "noUpdate", "future".
    public let code: String

    public init(dismissed: Bool, phase: CpLivePhase, lastUpdateAt: Date?, now: Date) {
        reason = dismissed ? "dismissed" : "ended"
        state = phase.rawValue
        code = Self.bucket(lastUpdateAt.map { now.timeIntervalSince($0) })
    }

    static func bucket(_ age: TimeInterval?) -> String {
        guard let age else { return "noUpdate" }
        switch age {
        case ..<0: return "future"
        case ..<60: return "s<60"
        case ..<600: return "m<10"
        case ..<3_600: return "m<60"
        case ..<(8 * 3_600): return "h<8"
        default: return "h>=8"
        }
    }
}
