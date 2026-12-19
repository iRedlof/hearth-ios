import Foundation

/// QA-58: one phone diagnostic (`liveActivity gone`) for each ActivityKit `.ended` / `.dismissed`
/// change of a Hearth card, so a card that vanished can be told apart afterwards: Hearth's own ends
/// already say "end" first, the brain's journal says "Live Activity end"; anything else was iOS or
/// a swipe. `.dismissed` is off the screen (a swipe, or iOS removing it); `.ended` is ended but
/// may still show. Never a token or account data.
public struct CpLiveGoneNote: Equatable, Sendable {
    public let name = "gone"
    /// "dismissed" / "ended" as ActivityKit reports it; "atLaunch" for a card found gone after the
    /// app was away (`cpLiveDropGoneWhileAway`).
    public let reason: String
    /// "atLaunch" only: the ActivityKit state it is still listed in ("dismissed" / "ended"), nil
    /// when it is no longer listed.
    public let outcome: String?
    /// The phase it showed (`CpLivePhase`); nil when it is no longer listed.
    public let state: String?
    /// How long since its content's last state (the brain's time, else its reading's), bucketed:
    /// "s<60", "m<10", "m<60", "h<8", "h>=8" (ActivityKit's 8-hour cap), "noUpdate", "future".
    public let code: String

    public init(dismissed: Bool, phase: CpLivePhase, lastUpdateAt: Date?, now: Date) {
        reason = dismissed ? "dismissed" : "ended"
        outcome = nil
        state = phase.rawValue
        code = Self.bucket(lastUpdateAt.map { now.timeIntervalSince($0) })
    }

    /// A card that went while the app was away, as still listed (`listed`), or nil if it is not.
    public init(atLaunch listed: CpLiveListed?, now: Date) {
        reason = "atLaunch"
        outcome = listed.flatMap { [.ended, .dismissed].contains($0.state) ? $0.state.rawValue : nil }
        state = listed?.phase.rawValue
        code = Self.bucket(listed?.lastUpdateAt.map { now.timeIntervalSince($0) })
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

/// ActivityKit's `ActivityState`, as HearthKit sees it (ActivityKit is iOS only).
public enum CpLiveObservedState: String, Sendable {
    case active, stale, ended, dismissed
}

/// One card's ActivityKit state changes, followed to its end (QA-58): each `.ended` / `.dismissed`
/// is recorded (`record(dismissed, tokenHeld)`, `tokenHeld` this registration's own token state),
/// and its token dropped once, at the first. Staying on after `.ended` until `.dismissed` is
/// intended: an ended card may still show, and its removal is the second record.
public func cpLiveFollowGone(_ states: AsyncStream<CpLiveObservedState>,
                             record: (_ dismissed: Bool, _ tokenHeld: Bool) async -> Void,
                             drop: () async -> Void) async {
    var gone = false
    for await state in states where state == .ended || state == .dismissed {
        await record(state == .dismissed, !gone)
        if !gone {
            gone = true
            await drop()
        }
        // Off the screen: nothing more can happen to it.
        if state == .dismissed { break }
    }
}

/// A card ActivityKit lists, for `cpLiveDropGoneWhileAway`.
public struct CpLiveListed: Equatable, Sendable {
    public let id: String
    public let state: CpLiveObservedState
    public let phase: CpLivePhase
    public let lastUpdateAt: Date?

    public init(id: String, state: CpLiveObservedState, phase: CpLivePhase, lastUpdateAt: Date?) {
        self.id = id; self.state = state; self.phase = phase; self.lastUpdateAt = lastUpdateAt
    }
}

/// Review item 1 (QA-58): cards whose token the registration still holds (`tracked`) but that no
/// longer show went while the app was suspended, out of sight of their observer. Each is recorded
/// (`CpLiveGoneNote(atLaunch:)`), then its token dropped, in id order. Returns the showing ids.
public func cpLiveDropGoneWhileAway(tracked: Set<String>, listed: [CpLiveListed], now: Date,
                                    record: (CpLiveGoneNote) async -> Void,
                                    drop: (String) async -> Void) async -> Set<String> {
    let showing = Set(listed.filter { [.active, .stale].contains($0.state) }.map(\.id))
    for id in tracked.subtracting(showing).sorted() {
        await record(CpLiveGoneNote(atLaunch: listed.first { $0.id == id }, now: now))
        await drop(id)
    }
    return showing
}
