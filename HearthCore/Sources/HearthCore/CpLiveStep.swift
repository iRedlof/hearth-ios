import Foundation

/// A Live Activity key's open confirm step, as the activity's content carries it: which key
/// (`CpConfirmKind`'s raw value: "accept", "snooze", "leave") and the first tap's token, which the
/// step's buttons send back. The words and the captured target are the app's App Group record's
/// (`CpPendingConfirm`); this only says what to draw, and until when (`CpLiveContent.stepUntil`).
public struct CpLiveStep: Codable, Sendable, Hashable {
    public let kind: String
    public let token: String

    public init(kind: String, token: String) { self.kind = kind; self.token = token }
}

public extension CpLiveContent {
    /// The content without a step: the keys. What a stale activity draws (`context.isStale`: the
    /// step's time has run out), and what a step's close sends.
    var withoutStep: CpLiveContent {
        var plain = self
        plain.pendingStep = nil
        plain.stepUntil = nil
        return plain
    }

    /// This content with `step` open until `until`; nil closes the step.
    func showing(_ step: CpLiveStep?, until: Date?) -> CpLiveContent {
        var next = withoutStep
        if let step, let until { next.pendingStep = step; next.stepUntil = until }
        return next
    }
}

/// The local step writes one brain state takes, each `0.01 s` after the one before: a band from
/// the state's local stamp `B` to `B + 0.49`, below every brain push of a later state.
public let CP_LIVE_STEP_MAX_REVISION = 49

/// How a local write goes out (`cpLiveLocalWrite`).
public enum CpLiveStepWrite: Equatable, Sendable {
    /// Not a step write: #151's `cpLiveLocalStamp` stamps it as any other update.
    case plain(CpLiveContent)
    /// A step opened, closed or redrawn over the same brain state: sent with this timestamp.
    case step(CpLiveContent, stamp: Date)
    /// Opening a step would leave the band (`CP_LIVE_STEP_MAX_REVISION`): nothing is sent, the key
    /// stays as it is drawn, and the next brain push (a new state) opens a new band.
    case refused

    /// The content to send; nil when refused.
    public var content: CpLiveContent? {
        switch self {
        case .plain(let content), .step(let content, _): content
        case .refused: nil
        }
    }

    /// A step write's timestamp; nil for a plain write or a refusal.
    public var stamp: Date? {
        if case .step(_, let stamp) = self { return stamp }
        return nil
    }
}

/// How a local write of `content` goes out over `shown`, the content the activity holds.
///
/// Hearth Brain's state time orders every update (#146, #151): a push of a state and a local update
/// of the same state carry its time, and ActivityKit drops one older than the last. A step opened,
/// closed or redrawn over the same brain state is that state drawn differently, so it is stamped in
/// a band just after #151's local stamp for the state, `B = max(updatedAt + 0.5, localStart + 1)`
/// (its stale-mark stamp): `B + 0.01 × revision`, never past `B + 0.49`. The brain's next push is
/// later than all of it: a new state is at least a whole second after `updatedAt`, and its first
/// push to an activity this phone started is at least `ceil(localStart) + 2` (`LiveRevision.bump`).
///
/// A step is opened only while there is room left to close it (`revision + 1` still in the band);
/// past that the write is refused and the key stays. Any other same-state write past the band goes
/// out as a plain write (the brain's own stamp), since it draws what the activity already shows.
///
/// `localStart`: when this phone started the activity itself (`CpLiveStartTimes`); nil when the
/// brain's push started it. Content of a newer brain state is never a step write.
public func cpLiveLocalWrite(_ content: CpLiveContent, over shown: CpLiveContent?,
                             localStart: Date? = nil) -> CpLiveStepWrite {
    guard let time = content.updatedAt else { return .plain(content) }
    var next = content
    let sameState = shown?.updatedAt == time
    let opens = content.pendingStep != nil && content.pendingStep != shown?.pendingStep
    let revision: Int
    if sameState, let previous = shown?.stepRevision {
        revision = previous + 1
    } else if content.pendingStep != nil || (sameState && shown?.pendingStep != nil) {
        revision = 0
    } else {
        next.stepRevision = nil
        return .plain(next)
    }
    // An opened step needs one more write in the band to close it.
    if opens, revision + 1 > CP_LIVE_STEP_MAX_REVISION { return .refused }
    guard revision <= CP_LIVE_STEP_MAX_REVISION else { return .plain(content) }
    guard case .at(let band) = cpLiveLocalStamp(content, shown: shown, localStart: localStart, now: time,
                                                staleMark: true, canTimestamp: true, pushUpdated: true)
    else { return .plain(content) }
    next.stepRevision = revision
    return .step(next, stamp: band.addingTimeInterval(0.01 * Double(revision)))
}

/// The content a step redraw sends: the newest of what the activity shows and what the store now
/// holds (never older content than is showing), with `step` open on it, or closed (`nil`). A
/// step whose target is no longer the one shown (`origin`), or whose key the content no longer
/// draws (`offers`), is not drawn: the key changed under it. `offers`: whether the content draws
/// the key `command`; nil reads the content's own `keys` (Accept, Snooze, Leave, Open app). The
/// card passes its one key rule (HearthKit `cpLiveCardStepContent`, QA-109), which also draws
/// Rejoin, Stop and I'm done.
public func cpLiveStepContent(shown: CpLiveContent, stored: CpLiveContent?, step: CpLiveStep?, origin: String?,
                              until: Date?, offers: ((CpLiveContent, String) -> Bool)? = nil) -> CpLiveContent {
    let base: CpLiveContent
    if let stored, !cpLiveReadIsOlder(stored.checkedAt, updatedAt: stored.updatedAt, than: shown) {
        base = stored
    } else {
        base = shown
    }
    let draws = offers ?? { content, command in content.keys.contains { $0.command == command } }
    guard let step, let origin, origin == base.origin, !base.origin.isEmpty, draws(base, step.kind)
    else { return base.showing(nil, until: nil) }
    return base.showing(step, until: until)
}
