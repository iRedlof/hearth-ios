import Foundation

// MARK: - Home Assistant Connection Status

/// Connection status for Home Assistant integration.
public enum HaConnectionStatus: Sendable, Equatable {
    case notSetUp
    case needsSignIn
    case connected
}

/// Determines the HA connection status from configuration.
/// - Parameter config: The Home Assistant configuration
/// - Returns: The connection status (notSetUp if baseUrl is blank, needsSignIn if not signed in, else connected)
public func haConnectionStatus(_ config: HaConfig) -> HaConnectionStatus {
    if config.baseUrl.trimmingCharacters(in: .whitespaces).isEmpty {
        return .notSetUp
    }
    if !config.isSignedIn {
        return .needsSignIn
    }
    return .connected
}

public extension HaConnectionStatus {
    /// The status tone for UI presentation.
    var tone: StatusTone {
        switch self {
        case .connected: return .ok
        case .needsSignIn: return .warn
        case .notSetUp: return .neutral
        }
    }

    /// The human-readable label for this status.
    var label: String {
        switch self {
        case .connected: return "Connected"
        case .needsSignIn: return "Needs sign-in"
        case .notSetUp: return "Not set up"
        }
    }
}

// MARK: - ChargePoint Connection Status

/// Connection status for ChargePoint integration.
public enum CpConnectionStatus: Sendable, Equatable {
    case notSetUp
    case needsSignIn
    case connected
}

/// Determines the ChargePoint connection status.
/// - Parameters:
///   - signedIn: Whether the user is currently signed in
///   - hasAccount: Whether the user has a ChargePoint account configured
/// - Returns: The connection status (connected if signed in, needsSignIn if has account, else notSetUp)
public func cpConnectionStatus(signedIn: Bool, hasAccount: Bool) -> CpConnectionStatus {
    if signedIn {
        return .connected
    }
    if hasAccount {
        return .needsSignIn
    }
    return .notSetUp
}

/// Single source of truth for ChargePoint sign-in status. The ChargePoint page, the Home
/// Connections row and the Home tile all derive their status from this one function applied to the
/// same stored session, so they cannot disagree. An expired session (ChargePoint signed the user
/// out) is `needsSignIn`, never `connected`.
/// - Parameter session: The persisted ChargePoint session.
/// - Returns: `connected` when signed in; `needsSignIn` when an account exists but is signed out
///   (including expired); `notSetUp` when no account has ever been configured.
public func cpConnectionStatus(for session: CpSession) -> CpConnectionStatus {
    // Joining needs a new sign-in (the account host refused): the map still answers, but the
    // one thing an idle card is for cannot be done, so this is not "Connected".
    cpConnectionStatus(signedIn: session.isSignedIn && !session.joinExpired,
                       hasAccount: session.userId != 0 || !session.email.isEmpty)
}

/// The ChargePoint page's "Sign-in" row, from the same stored session as the status above so the
/// row can never say "Signed in" under a hero that says "Needs sign-in".
/// - Parameters:
///   - session: The persisted ChargePoint session.
///   - minutesLeft: Minutes until the session's own expiry, when the session carries one.
public func cpSignInRowSubtitle(session: CpSession, minutesLeft: Int?) -> String {
    guard !session.token.isEmpty else { return "Not signed in" }
    if session.expired { return "Signed out by ChargePoint · sign in again" }
    if session.joinExpired { return "Sign in again to join the waitlist" }
    guard let minutesLeft else { return "Signed in" }
    if minutesLeft < 60 { return "Good for \(minutesLeft) min · then sign in again" }
    let hoursLeft = minutesLeft / 60
    return "Good for \(hoursLeft) \(hoursLeft == 1 ? "hour" : "hours") · then sign in again"
}

public extension CpConnectionStatus {
    /// The status tone for UI presentation.
    var tone: StatusTone {
        switch self {
        case .connected: return .ok
        case .needsSignIn: return .warn
        case .notSetUp: return .neutral
        }
    }

    /// The human-readable label for this status.
    var label: String {
        switch self {
        case .connected: return "Connected"
        case .needsSignIn: return "Needs sign-in"
        case .notSetUp: return "Not set up"
        }
    }
}
