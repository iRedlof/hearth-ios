import Foundation

/// The ChargePoint action rules the iPhone (`CpStateStore`, `CpOwnedRuntime`) and the Linux brain
/// share: when an action is permitted against a read, and what the reply to one mutation request
/// means. Pure functions, so both callers apply the same rule (Phase 2 ruling P5).

/// The note for a mutation whose outcome is unknown: it may have reached ChargePoint.
public let CP_ACTION_UNCERTAIN = "ChargePoint didn't confirm — check the ChargePoint app"
/// The note for a mutation that failed before it was sent: nothing reached ChargePoint.
public let CP_ACTION_NOT_SENT = "The request wasn't sent"

/// Whether `observation` permits `action` at `now`. The phase rules for every owned action.
public func cpPermits(_ action: CpOwnedAction, observation: CpObservation, now: Date) -> Bool {
    let identity = observation.identity
    if action == .stop { return identity.sessionID != nil && observation.provider.charging?.canStop == true }
    guard identity.queueKnown else { return false }
    switch action {
    case .join: return identity.phase == "NOT_QUEUED" && identity.sessionID == nil
    case .resume: return identity.queued && identity.sessionID == nil && identity.phase != "CHARGING"
    case .legacy: return false
    case .leave: return identity.queued && identity.sessionID == nil
    case .unsnooze: return identity.phase == "PASS" && identity.sessionID == nil
    case .stop: return false // Handled independently of queue readiness above.
    case .still, .done:
        return ["CHARGING_FAULT", "DIB_PLUG_OUT"].contains(identity.phase) && identity.token != nil &&
            identity.deadlineMs.map { Double($0) > now.timeIntervalSince1970 * 1000 } == true
    case .accept, .snooze:
        // Require only what the acceptV2 / snoozeV2 requests actually use: the session cookie
        // and the right offer phase. Those requests carry no device id, port, offer token or
        // deadline (CpOwnedHTTP.cpOwnedRequest), and Android's cpDispatch demands none either.
        // Demanding them here is what silently dropped a real ACCEPT_PENDING whose reply did not
        // echo portNo/duration in the state block. The display still hides an elapsed offer.
        if action == .accept { return identity.phase == "ACCEPT_PENDING" }
        return ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN"].contains(identity.phase) &&
            cpSnoozeMayBeLeft(observation.provider.snoozesLeft)
    }
}

/// Whether a snooze count leaves a snooze to try (QA-104, F-105 Q5; the 0.2.11 rule). A count
/// ChargePoint left out (nil) is unknown, not 0: the snooze is tried and ChargePoint has the last
/// word (a refusal is an ordinary refused reply). Only an explicit 0 says none is left. The ONE
/// rule for the admission (`cpPermits`), the widget's keys (`cpManualKeys`), the Live Activity's
/// (`CpLiveContent.keys`) and the card's, so a drawn Snooze is always one the admission lets go.
public func cpSnoozeMayBeLeft(_ snoozesLeft: Int?) -> Bool { (snoozesLeft ?? 1) > 0 }

/// Whether `observation` names a waitlist entry an action may target. Idle counts only when it
/// names no queue (join targets the saved location's own stations). Any other entry must name a
/// real charger, a station or an offered device: ChargePoint's account-wide auto-snooze countdown
/// (PASS with no stations and no device) stays non-actionable. Callers check it with `cpPermits`
/// for every action except stop.
///
/// OWNERSHIP MODEL (match Android): an account holds exactly one live waitlist entry at a time, so
/// the current `user_status` IS the single thing to act on, whoever created it. Android gates
/// Accept/Leave/Snooze/Rejoin only on signed-in + a saved location, never on the saved station set
/// (ChargePointRepository.cpDispatch), so an entry joined elsewhere stays actionable.
public func cpHasActionableQueue(_ observation: CpObservation) -> Bool {
    let identity = observation.identity
    if identity.phase == "NOT_QUEUED" { return identity.stationIDs.isEmpty }
    return !identity.stationIDs.isEmpty || identity.deviceID != nil
}

/// What the reply to one ChargePoint mutation request means.
public enum CpActionReply: Sendable, Equatable {
    /// ChargePoint confirmed the action.
    case confirmed
    /// ChargePoint refused it, or it was never sent: nothing changed there.
    case refused(String)
    /// The action may or may not have happened. Never retried blindly; the next read decides.
    case uncertain(String)
}

/// Whether a mutation that got no reply may have reached ChargePoint. The default is the safe
/// answer: an unknown outcome is never taken for "nothing happened".
public enum CpActionDelivery: Sendable, Equatable {
    /// The request may have left (the transport was started): no reply means uncertain.
    case mayHaveReached
    /// The request provably never left: it could not be built, or the gate refused it before the
    /// transport was started. Nothing reached ChargePoint, so no reply is a refusal.
    case neverLeft
}

/// The text for an HTTP status ChargePoint answered outside 2xx: the owned transport's error
/// message, and the refusal note for a 401 or 403. One wording for the iPhone and the brain.
public func cpReplyStatusMessage(_ status: Int) -> String {
    status == 403 ? CP_REFUSED : "ChargePoint replied \(status)"
}

/// Classifies the reply to a single mutation request.
/// - `status` / `body`: the HTTP reply, or nil when none arrived (a transport failure). A reply
///   means the request left, so `delivery` matters only when `status` is nil.
/// - `delivery`: pass `.neverLeft` only when the request provably never left (it could not be
///   built, or the gate refused it before the transport started). The default, `.mayHaveReached`,
///   is the safe answer.
///
/// A 401 or 403 is a refusal; any other non-2xx, or no reply after sending, is uncertain.
/// Accept, snooze and unsnooze need a JSON-boolean `result` and, when present, a JSON-boolean
/// `response.success`, with no error field on either level; a false one is a refusal and anything
/// malformed is uncertain. Join and leave follow `cpJoinLeaveReply` (F-87). Every other action is
/// confirmed by a 2xx (stop's acknowledgement is
/// followed up by its caller).
public func cpClassifyActionReply(_ action: CpOwnedAction, status: Int?, body: Data?,
                                  delivery: CpActionDelivery = .mayHaveReached) -> CpActionReply {
    guard let status else {
        return delivery == .neverLeft ? .refused(CP_ACTION_NOT_SENT) : .uncertain(CP_ACTION_UNCERTAIN)
    }
    guard (200..<300).contains(status) else {
        if cpActionRefusalStatuses.contains(status) { return .refused(cpReplyStatusMessage(status)) }
        return .uncertain(CP_ACTION_UNCERTAIN)
    }
    if [.join, .leave].contains(action) { return cpJoinLeaveReply(body) }
    guard [.accept, .snooze, .unsnooze].contains(action) else { return .confirmed }
    guard let body, let refused = cpAcknowledgementRefused(body) else { return .uncertain(CP_ACTION_UNCERTAIN) }
    return refused ? .refused(CP_REFUSED) : .confirmed
}

private let cpActionRefusalStatuses: Set<Int> = [401, 403]

/// An accept / snooze / unsnooze acknowledgement: whether it refuses, or nil when it is malformed.
private func cpAcknowledgementRefused(_ body: Data) -> Bool? {
    guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
          object["error"] == nil, object["error_message"] == nil,
          let result = object["result"] as? NSNumber, result.isJSONBoolean else {
        return nil
    }
    var refused = !result.boolValue
    if let rawResponse = object["response"] {
        guard let details = rawResponse as? [String: Any],
              details["error"] == nil, details["error_message"] == nil else {
            return nil
        }
        if let rawSuccess = details["success"] {
            guard let success = rawSuccess as? NSNumber,
                  success.isJSONBoolean else {
                return nil
            }
            refused = refused || !success.boolValue
        }
    }
    return refused
}
