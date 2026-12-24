import Foundation

// QA-416: "Try again" on the Live Activity works for as long as the no-answer step is shown, not only for its 5 minutes.
// A late tap only ever does what was asked then: for the same offer, hold, snooze or question (its start time names it), or
// for the same charging session. The brain is read first, so an old Snooze never acts on a newer offer.

/// What a late Try again may do, from the brain's answer read for it.
public enum CpLateTry: Equatable, Sendable {
    /// Still what was asked for: send, with this origin (Stop's names its session itself).
    case same(origin: String)
    /// Another one, none, or already done: send nothing, close the step.
    case gone
    /// The brain could not be read: send nothing, the step stays.
    case unread
}

/// `origin`: the target captured at the first tap. `sentStop`: the session the first Stop was sent for. `done`: the first try
/// is known to have gone through. `reading`: the brain's answer asked for after this tap; nil when it could not be read.
public func cpLateTryCheck(_ step: CpConfirmStep, origin: String, sentStop: HaBrainStopTarget?, done: Bool,
                           reading: CpBrainViewRecord?) -> CpLateTry {
    if done { return .gone }
    guard let reading else { return .unread }
    guard let key = CpBrainKeyOrigin.decode(origin), key.scope == reading.scope, !cpLateTryHasNoTarget(step, origin: origin) else { return .gone }
    if step == .perform("stop") {
        guard let sentStop, let live = reading.stopTarget, live.sessionId == sentStop.sessionId, reading.canStop == true,
              let named = CpBrainKeyOrigin(scope: key.scope, target: key.target, canStop: true, stopTarget: live).encoded else { return .gone }
        return .same(origin: named)
    }
    return key.target != nil && key.target == reading.target ? .same(origin: origin) : .gone
}

/// The origin a Try again within the step's 5 minutes is sent with. Stop's names the session the first Stop was sent for (`first`:
/// that request's record), never the one on the card by now: Hearth Brain compares it before it stops anything. Nil: that session
/// isn't known any more, so nothing may be sent. `failure`: how the first try failed; when no Stop left the phone, this is the first.
public func cpStopAgainOrigin(_ step: CpConfirmStep, origin: String, failure: String?, first: CpBrainCommandFeedback?) -> String? {
    guard step == .perform("stop"), let key = CpBrainKeyOrigin.decode(origin), !key.stopIsLive else { return origin }
    guard let session = first?.sentStop else { return failure == CpBrainCommandText.stopUnavailable ? origin : nil }
    return CpBrainKeyOrigin(scope: key.scope, target: key.target, canStop: true, stopTarget: session).encoded
}

/// Whether a late `step` could reach a later target than the one it was for: such a step ends after its 5 minutes. Leave always
/// could: it goes to the brain without its target, so the brain can't refuse it on a newer offer. So could one on an offer
/// ChargePoint gave no start time for. Stop is known by its session.
func cpLateTryHasNoTarget(_ step: CpConfirmStep, origin: String) -> Bool {
    if step == .perform("leave") { return true }
    guard step != .perform("stop"), let key = CpBrainKeyOrigin.decode(origin) else { return false }
    guard case .value? = key.target?.startMs else { return true }
    return false
}

/// Whether a tap at `now` comes after the step's own time, while the Live Activity still shows it.
public func cpLateTryIsLate(_ record: CpPendingConfirm, now: Date) -> Bool {
    record.surface == .liveActivity && record.sending != nil && now >= record.expiresAt
}

/// Whether such a late tap is still taken: the same choice again, on a step that shows no answer and whose target can be told.
func cpLateTryIsTaken(_ record: CpPendingConfirm, answer: CpConfirmAnswer, feedback: CpBrainCommandFeedback?, now: Date) -> Bool {
    guard cpLateTryIsLate(record, now: now), record.request != nil, let sending = record.sending, answer.wire == sending.answer,
          case .choose(let step) = answer else { return false }
    return !cpLateTryHasNoTarget(step, origin: record.origin) && cpConfirmSendPhase(sending, feedback: feedback, now: now) == .noAnswer
}
