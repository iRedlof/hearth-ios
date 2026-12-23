import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// One ChargePoint action request, through HearthCore's `CpClient` (the same endpoints and bodies
/// the iPhone sends). Built only by `AccountRuntime.perform(_:)`, which checks watch-only right
/// before sending one.
struct CpActionCall: Sendable {
    let action: CpOwnedAction
    let host: CpHost
    /// The secret-free name stored in events and shown in request steps.
    let name: String
    let send: @Sendable (CpClient) async throws -> Void
    /// A request sent as it is instead of through `CpClient` (stop: its acknowledgement is polled
    /// apart, outside the gate). Built from the session token.
    var raw: (@Sendable (String) throws -> URLRequest)? = nil

    /// Join at the saved location, with `cpJoinBody(location)` exactly as the iPhone sends it
    /// (`location` is the saved one less its excluded chargers, `BrainSettings.joinLocation`).
    static func join(_ location: CpLocation) -> CpActionCall {
        CpActionCall(action: .join, host: .account, name: "join") { try await $0.join(cpJoinBody(location)) }
    }

    static let leave = CpActionCall(action: .leave, host: .account, name: "leave") { try await $0.leave() }
    static let accept = CpActionCall(action: .accept, host: .portal, name: "accept") { try await $0.accept() }
    static let unsnooze = CpActionCall(action: .unsnooze, host: .portal, name: "rejoin") { try await $0.unsnooze() }

    static func snooze(seconds: Int) -> CpActionCall {
        CpActionCall(action: .snooze, host: .portal, name: "snooze") { try await $0.snooze(seconds: seconds) }
    }

    /// Still here (`yes`) or Done, for the offer's token already made a path segment
    /// (HearthCore's `cpTokenPathSegment`). `fault`: a CHARGING_FAULT prompt.
    static func answer(still: Bool, encodedToken: String, fault: Bool) -> CpActionCall {
        CpActionCall(action: still ? .still : .done, host: .portal, name: still ? "still here" : "done") {
            try await $0.answerStill(yes: still, token: encodedToken, fault: fault)
        }
    }

    /// Stop the session, as the iPhone's owned stop sends it (`sessionId` and the device data; no
    /// charger or port). Its acknowledgement is polled apart (`AccountRuntime.awaitStopAck`).
    static func stop(sessionId: Int64, udid: String) -> CpActionCall {
        CpActionCall(action: .stop, host: .account, name: "stop", send: { _ in },
                     raw: { token in try StopAck.stopRequest(sessionId: sessionId, udid: udid, token: token) })
    }

    /// The host `action` goes to.
    static func host(of action: CpOwnedAction) -> CpHost {
        switch action {
        case .join, .leave, .stop, .resume, .legacy: .account
        case .accept, .snooze, .unsnooze, .still, .done: .portal
        }
    }

    /// The call for `action` against the preflight's `identity`; nil when it cannot be built
    /// (still/done with no usable token, or an action the brain does not send).
    static func make(_ action: CpOwnedAction, identity: CpObservedIdentity, location: CpLocation?,
                     snoozeSeconds: Int, udid: String) -> CpActionCall? {
        switch action {
        case .join: return location.map(join)
        case .leave: return leave
        case .accept: return accept
        case .snooze: return snooze(seconds: snoozeSeconds)
        case .unsnooze: return unsnooze
        case .still, .done:
            guard let token = identity.token.flatMap(cpTokenPathSegment) else { return nil }
            return answer(still: action == .still, encodedToken: token, fault: identity.phase == "CHARGING_FAULT")
        case .stop: return identity.sessionID.map { stop(sessionId: $0, udid: udid) }
        case .resume, .legacy: return nil
        }
    }
}

/// How the owner's request ended (`StoreVocabulary.outcomes`), with its note.
public enum RequestOutcome: Sendable, Equatable {
    case finished(String)
    case failed(String)

    var succeeded: Bool {
        if case .finished = self { return true }
        return false
    }

    public var wire: String {
        switch self {
        case .finished: "finished"
        case .failed: "failed"
        }
    }

    public var note: String {
        switch self {
        case .finished(let note), .failed(let note): note
        }
    }
}

/// The plain notes of the action executor (dashboard copy).
enum ActionNotes {
    static let watchOnly = "Watch-only is on; nothing was sent to ChargePoint"
    static let notSignedIn = "Not signed in to ChargePoint"
    static let noLocation = "No location is saved; pick one first"
    static let allExcluded = "Every charger at the location is excluded; nothing was sent"
    static let badMinutes = "Snooze takes 10, 15, 30 or 60 minutes"
    static let notAction = "This command is not available yet"
    static let noLiveEntry = "No live waitlist entry"
    /// A Leave whose check couldn't show an empty line (QA-268). `notOpen(.leave)` is only for one that did.
    /// What to do comes first: a narrow widget cuts the end.
    static let lineUnknown = "Check ChargePoint. You may still be in line."
    static let unusableReply = "Not sent — ChargePoint's reply wasn't usable"
    static let checkFailed = "Couldn't check ChargePoint first; nothing was sent"
    static let signInFailed = "ChargePoint signed the brain out and it couldn't sign in again; nothing was sent"
    static let uncertain = CP_ACTION_UNCERTAIN
    /// The target the owner was shown is not what ChargePoint shows now.
    static let offerChanged = "The offer changed — check again"
    static let sessionChanged = "The charging session changed — check again"
    /// Auto's step gave way to an owner command received while it was being checked.
    static let ownerFirst = "An owner command came first; nothing was sent"
    /// New credentials are saved but not yet signed in with: the session is the old account's.
    static let newCredentials = "Signing in with the new ChargePoint details — try again in a moment"

    /// The account host refused a brand-new session: no sign-in is made for the action.
    /// `time` is the local short time the brain tries again ("9:10 AM").
    static func refusingNewSessions(tryAgainAt time: String) -> String {
        "ChargePoint is refusing new sessions; the brain will try again at \(time)"
    }

    /// When the preflight read does not permit the action.
    /// ChargePoint confirmed `action`, but the re-read right after it does not show it (0.3.12).
    static func didntTake(_ action: CpOwnedAction) -> String {
        let word = switch action {
        case .join: "Join"
        case .leave: "Leave"
        case .accept: "Accept"
        case .snooze: "Snooze"
        default: "That"
        }
        return "\(word) didn't take · Try again"
    }

    static func notOpen(_ action: CpOwnedAction) -> String {
        switch action {
        case .join: "Already in line, or ChargePoint can't take a join now"
        case .leave: "Not in line"
        case .unsnooze: "Not snoozed, so there is nothing to rejoin"
        case .snooze: "The offer was no longer open, or no snoozes are left"
        case .accept, .still, .done, .stop, .resume, .legacy: "The offer was no longer open"
        }
    }

    /// When ChargePoint confirmed the action.
    static func done(_ action: CpOwnedAction, minutes: Int?) -> String {
        switch action {
        case .join: "Joined the waitlist"
        case .leave: "Left the waitlist"
        case .accept: "Accepted the offer"
        case .snooze: "Snoozed \(minutes ?? CP_AUTO_SNOOZE_SECONDS / 60) min"
        case .unsnooze: "Rejoined the waitlist"
        case .still: "Told ChargePoint you're still here"
        case .done: "Told ChargePoint you're done"
        case .stop: "Stopped charging"
        case .resume, .legacy: "Done"
        }
    }
}
