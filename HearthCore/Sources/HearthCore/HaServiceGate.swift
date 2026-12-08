import Foundation

/// Serialises one Home Assistant service dispatch with other processes before it reaches the
/// transport (the iPhone's per-door App Group sidecar lock, `HaDoorServiceGate` in HearthKit).
/// A protocol so the Foundation-only `HaClient` builds on Linux without the app's file locks.
public protocol HaServiceGate: Sendable {
    func dispatch<T: Sendable>(isAuthorized: @Sendable () -> Bool,
        body: @Sendable () async throws -> T) async throws -> T
}
