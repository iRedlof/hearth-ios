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
