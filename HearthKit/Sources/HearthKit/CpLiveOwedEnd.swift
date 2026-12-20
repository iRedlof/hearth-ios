import Foundation

// F-69 ("Owed Live Activity end"): a late end must never kill a new, wanted activity. An activity
// ends only when the state read has nothing live and the activity is from before that state.
// F-72: the account-mismatch end is the foreground's alone; a background wake never ends another
// account's card. QA-49 review: a wake handles every showing card, and never replaces a tokenless
// card (nor waits out its grace).

/// Whether a state has a live run: in line (an offer, a hold and a snooze too) or charging. Done
/// ("PENDING_PLUG_OUT", "OVER_STAYED") or not queued is not; signed out, a live session still is
/// (F-98a). For an owed end a lapsed sign-in is neither (`CpLiveEndVerdict.signInLapsed`).
public func cpLiveStateIsLive(_ state: CpState) -> Bool {
    guard let content = cpLiveContent(state) else { return false }
    return content.phase != .done
}

/// Why an end is or is not owed.
public enum CpLiveEndVerdict: String, Equatable, Sendable {
    case owed
    /// In line or charging: nothing ends.
    case stateLive
    /// The card shows a later state than the one read.
    case cardNewer
    /// This phone started the card after the state read.
    case startedAfter
    /// The card's brain content can't be ordered against the read (no state or reading time on
    /// one side, an older brain): it is kept, and said once in the log.
    case timeUnknown
    /// The sign-in lapsed with no good reading since (F-98b): what is live is unknown, neither live
    /// nor ended, so nothing ends; the sign-in, or the next good reading, decides.
    case signInLapsed
}

/// The card's time against the state's: Hearth Brain's state time when both have one, else the
/// readings' (the phone's own ChargePoint). Signed out ends through its own path whenever nothing
/// shows the card is newer.
public func cpLiveEndVerdict(state: CpState, stateUpdatedAt: Date?, stateCheckedAt: Date?,
                             shown: CpLiveContent, startedHereAt: Date?,
                             signInLapsed: Bool = false, now: Date? = nil) -> CpLiveEndVerdict {
    // Lapsed while charging (F-98b): the read shows a lapsed session (signed out, or signed in again
    // with no good read since). A good read after it decides (the card's own mark does not); a
    // sign-out with nothing charging ends as before. Past the 60 min cap the end is OWED, on every
    // path (foreground, wake, tokenless), whatever else is unknown.
    if cpLiveContent(state, checkedAt: stateCheckedAt, signInLapsed: signInLapsed)?.signInLapsed == true {
        if let now, cpLiveContent(state, checkedAt: stateCheckedAt, signInLapsed: signInLapsed, now: now) == nil {
            return .owed
        }
        return .signInLapsed
    }
    guard !cpLiveStateIsLive(state) else { return .stateLive }
    let stateAt: Date?
    if let read = stateUpdatedAt, let seen = shown.updatedAt {
        guard seen <= read else { return .cardNewer }
        stateAt = read
    } else if let read = stateCheckedAt, let seen = shown.checkedAt {
        guard seen <= read else { return .cardNewer }
        stateAt = read
    } else {
        // Nothing to compare: the phone's own content and a sign-out keep today's end.
        guard state.signedOut || shown.updatedAt == nil else { return .timeUnknown }
        stateAt = stateUpdatedAt ?? stateCheckedAt
    }
    if let stateAt, let startedHereAt, startedHereAt > stateAt { return .startedAfter }
    return .owed
}

/// `action` with F-69 applied: an end that isn't owed (`cpLiveEndVerdict`) is nothing.
public func cpLiveOwedEnd(_ action: CpLiveAction, state: CpState, stateUpdatedAt: Date?, stateCheckedAt: Date?,
                          shown: CpLiveContent?, startedHereAt: Date?, signInLapsed: Bool = false,
                          now: Date? = nil) -> CpLiveAction {
    guard case .end = action, let shown else { return action }
    return cpLiveEndVerdict(state: state, stateUpdatedAt: stateUpdatedAt, stateCheckedAt: stateCheckedAt,
                            shown: shown, startedHereAt: startedHereAt, signInLapsed: signInLapsed,
                            now: now) == .owed ? action : .none
}

/// #204's tokenless card at the foreground: its replacement, or nil when the read would end it
/// but that end isn't owed (it is then left as it is). A done card it shows still ends.
public func cpLiveTokenlessReplacement(_ action: CpLiveAction, state: CpState, stateUpdatedAt: Date?,
                                       stateCheckedAt: Date?, shown: CpLiveContent, signInLapsed: Bool = false,
                                       now: Date? = nil) -> CpLiveAdoption.Replacement? {
    if case .end = action,
       cpLiveOwedEnd(action, state: state, stateUpdatedAt: stateUpdatedAt, stateCheckedAt: stateCheckedAt,
                     shown: shown, startedHereAt: nil, signInLapsed: signInLapsed, now: now) == .none {
        return nil
    }
    return CpLiveAdoption.replacement(for: action, shown: shown)
}

// MARK: - Who may do what

public enum CpLiveSyncOrigin: String, Sendable {
    /// The app's own refresh paths (the foreground, a command's follow-up, the refresh keys).
    case app
    /// A wake (`CpLiveWakePath`).
    case wake
}

public struct CpLiveSyncRules: Equatable, Sendable {
    /// F-72: a card of another account than the read's ends, only where the person just switched.
    public let endsOtherAccount: Bool
    /// #204's tokenless replacement (and its up-to-3 s grace): never from a wake.
    public let mayReplaceTokenless: Bool
}

public func cpLiveSyncRules(origin: CpLiveSyncOrigin, inForeground: Bool) -> CpLiveSyncRules {
    CpLiveSyncRules(endsOtherAccount: origin == .app && inForeground, mayReplaceTokenless: origin == .app)
}

public enum CpLiveCardHandling: Equatable, Sendable {
    /// The read's account: decided as usual.
    case decide
    /// Another account's, in the foreground: it ends at once.
    case endOtherAccount
    /// Another account's, anywhere else: left exactly as it is.
    case leave
}

public func cpLiveCardHandling(sameAccount: Bool, rules: CpLiveSyncRules) -> CpLiveCardHandling {
    if sameAccount { return .decide }
    return rules.endsOtherAccount ? .endOtherAccount : .leave
}

// MARK: - A wake's ends, over every showing card

/// One showing card, as the wake sees it.
public struct CpLiveCard: Equatable, Sendable {
    public let id: String
    public let accountName: String?
    public let content: CpLiveContent
    /// When this phone started it (`Activity.request`); nil for one the brain started by push.
    public let startedHereAt: Date?

    public init(id: String, accountName: String?, content: CpLiveContent, startedHereAt: Date?) {
        self.id = id; self.accountName = accountName; self.content = content; self.startedHereAt = startedHereAt
    }
}

public struct CpLiveWakeEnd: Equatable, Sendable {
    public let id: String
    /// The content left as the last drawn (`.end`'s final).
    public let final: CpLiveContent?

    public init(id: String, final: CpLiveContent?) { self.id = id; self.final = final }
}

public struct CpLiveWakeEndPlan: Equatable, Sendable {
    public var ends: [CpLiveWakeEnd] = []
    /// Cards kept because their time can't be ordered against the read (`CpLiveEndVerdict.timeUnknown`).
    public var timeUnknown: [String] = []
}

/// Every showing card of the read's account whose end is owed (F-69), in order; another account's
/// card is never ended by a wake (F-72).
public func cpLiveWakeEnds(_ cards: [CpLiveCard], state: CpState, accountName: String?, origin: String,
                           checkedAt: Date?, updatedAt: Date?, offerExcluded: Bool = false,
                           portNote: CpPortNote? = nil, sessionKw: Double? = nil,
                           signInLapsed: Bool = false, autoSnoozeFailed: Bool = false,
                           now: Date? = nil) -> CpLiveWakeEndPlan {
    var plan = CpLiveWakeEndPlan()
    for card in cards where card.accountName == accountName {
        let decided = cpLiveDecide(state, origin: origin, current: card.content, canStart: false, offerAlert: false,
                                   checkedAt: checkedAt, updatedAt: updatedAt, offerExcluded: offerExcluded,
                                   portNote: portNote, sessionKw: sessionKw, signInLapsed: signInLapsed,
                                   autoSnoozeFailed: autoSnoozeFailed, now: now)
        guard case .end(let final) = decided else { continue }
        switch cpLiveEndVerdict(state: state, stateUpdatedAt: updatedAt, stateCheckedAt: checkedAt,
                                shown: card.content, startedHereAt: card.startedHereAt, signInLapsed: signInLapsed,
                                now: now) {
        case .owed: plan.ends.append(CpLiveWakeEnd(id: card.id, final: final))
        case .timeUnknown: plan.timeUnknown.append(card.id)
        case .stateLive, .cardNewer, .startedAfter, .signInLapsed: break
        }
    }
    return plan
}
