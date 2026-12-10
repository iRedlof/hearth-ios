import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// One ChargePoint action request, through HearthCore's `CpClient` (the same endpoints and bodies
/// the iPhone sends). Built only by `BrainRuntime.perform(_:)`, which checks watch-only right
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

    /// Join at the saved location, with `cpJoinBody(location)` exactly as the iPhone sends it.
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
    /// (`pathSegment`). `fault`: a CHARGING_FAULT prompt.
    static func answer(still: Bool, encodedToken: String, fault: Bool) -> CpActionCall {
        CpActionCall(action: still ? .still : .done, host: .portal, name: still ? "still here" : "done") {
            try await $0.answerStill(yes: still, token: encodedToken, fault: fault)
        }
    }

    /// Stop the session, as the iPhone's owned stop sends it (`sessionId` and the device data; no
    /// charger or port). Its acknowledgement is polled apart (`BrainRuntime.awaitStopAck`).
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
            guard let token = identity.token.flatMap(pathSegment) else { return nil }
            return answer(still: action == .still, encodedToken: token, fault: identity.phase == "CHARGING_FAULT")
        case .stop: return identity.sessionID.map { stop(sessionId: $0, udid: udid) }
        case .resume, .legacy: return nil
        }
    }

    /// The longest offer token put in a request path. ChargePoint's tokens are far shorter; the
    /// bound only keeps a malformed reply from building an unreasonable URL.
    static let maxTokenLength = 4096

    /// `token` as one URL path segment, sent as ChargePoint gave it, as Android sends it
    /// (`PORTAL + "community/get_notification_detail/" + token`, OkHttp keeping its escapes).
    /// ChargePoint's `user_status` gives the token already percent-encoded (`%2B`, `%3D`), so an
    /// escape (`%` and two hex digits) stays as it is, and so does every other character a path
    /// segment may hold (RFC 3986 `pchar`). Anything else (`/`, `?`, `#`, a space, a lone `%`,
    /// a non-ASCII letter as UTF-8) is percent-encoded once, so the token stays one segment. Nil
    /// when the token is empty or longer than `maxTokenLength`: nothing is then sent.
    ///
    /// Incident 2026-12-09 (0.2.11): 0.2.10 encoded the whole token again, `%2B` to `%252B`. The
    /// reply was a 200 for an offer ChargePoint could not find, with no snoozes left in it: the
    /// card said "Check snoozes" and the hold's snooze was refused. (The Python daemon fixed the
    /// same double encoding on 2026-04-25.) Before that, 0.2.8 refused any such token outright.
    static func pathSegment(_ token: String) -> String? {
        let scalars = Array(token.unicodeScalars)
        guard (1...maxTokenLength).contains(scalars.count) else { return nil }
        var segment = ""
        for (index, scalar) in scalars.enumerated() {
            if segmentCharacters.contains(scalar) || (scalar == "%" && isEscape(scalars, at: index)) {
                segment.unicodeScalars.append(scalar)
            } else {
                segment += String(scalar).addingPercentEncoding(withAllowedCharacters: segmentCharacters) ?? ""
            }
        }
        return segment
    }

    /// What a path segment holds as it is (RFC 3986 `pchar` without `%`): unreserved, sub-delims,
    /// `:` and `@`.
    private static let segmentCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!$&'()*+,;=:@")

    /// Whether the `%` at `index` begins an escape: two hex digits follow.
    private static func isEscape(_ scalars: [Unicode.Scalar], at index: Int) -> Bool {
        guard index + 2 < scalars.count else { return false }
        return scalars[(index + 1)...(index + 2)].allSatisfy { $0.properties.isASCIIHexDigit }
    }
}

/// How the owner's request ended (`StoreVocabulary.outcomes`), with its note.
public enum RequestOutcome: Sendable, Equatable {
    case finished(String)
    case failed(String)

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
    static let badMinutes = "Snooze takes 10, 15, 30 or 60 minutes"
    static let notAction = "This command is not available yet"
    static let noLiveEntry = "No live waitlist entry"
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

    /// When the preflight read does not permit the action.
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
