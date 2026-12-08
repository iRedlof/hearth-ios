import Foundation

/// What an HTTP 401 on one ChargePoint request means for the kept session.
///
/// Every host takes the same `coulomb_sess` cookie, but they do not drop it together: the account
/// host (profile, place in line, Join, Leave) stops answering about two hours after a web sign-in
/// while the map and portal hosts keep working. Android therefore treats only the map read as the
/// liveness signal (`ChargePointRepository.refresh`): a 401 there signs the card out; a 401 on a
/// detail read is ignored; a 401 on Join means "sign in again to join", not a full sign-out.
public enum CpUnauthorizedEffect: String, Codable, Sendable, Equatable {
    /// The session is gone: show sign-in.
    case signedOut
    /// Only joining needs a new sign-in; reads and offer answers still work.
    case joinOnly
    /// A detail request was refused; the session is kept.
    case kept
}

/// Ported from Android: `refresh` lets only `stations` / `userStatus` (map host) reach its 401
/// handler and wraps every other read in `runCatching`; `run` flags Join's 401 as can't-join and
/// expires on any other command's; the acknowledgement poll ignores every failure. The idle
/// read's profile probe is the one detail read that speaks: its 401 is can't-join.
public func cpUnauthorizedEffect(_ purpose: CpRequestPurpose) -> CpUnauthorizedEffect {
    switch purpose {
    case .status, .stations: return .signedOut
    case .inline, .allowance, .charging, .renew, .profile, .acknowledgement: return .kept
    case .joinCheck: return .joinOnly
    case .mutation(let action): return action == .join ? .joinOnly : .signedOut
    }
}

public extension CpRequestPurpose {
    /// A short, stable, secret-free name for Diagnostics. Never carries a token, id or bounds.
    var diagnosticName: String {
        switch self {
        case .status: return "status"
        case .inline: return "place in line"
        case .allowance: return "snooze allowance"
        case .charging: return "charging details"
        case .stations: return "stations"
        case .profile: return "profile"
        case .joinCheck: return "join check"
        case .renew: return "renew"
        case .mutation(let action): return action.rawValue
        case .acknowledgement: return "acknowledgement"
        }
    }
}

/// The last request ChargePoint answered with 401, described without any secret, so the next
/// unexpected sign-out names the request and host that caused it. Shown only in Diagnostics.
public struct CpUnauthorizedRecord: Codable, Sendable, Equatable {
    public let request: String
    public let host: String?
    public let at: Date
    public let effect: CpUnauthorizedEffect
    public init(request: String, host: String?, at: Date, effect: CpUnauthorizedEffect) {
        self.request = request; self.host = host; self.at = at; self.effect = effect
    }

    /// What it did to the session, in plain words.
    public var effectText: String {
        switch effect {
        case .signedOut: return "signed out"
        case .joinOnly: return "sign in again to join"
        case .kept: return "session kept"
        }
    }
}
