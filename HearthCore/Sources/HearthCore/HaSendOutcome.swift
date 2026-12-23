import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a failed service call means for whatever it was to change.
public enum HaSendFailure: Codable, Equatable, Sendable {
    /// It never reached Home Assistant, or Home Assistant refused it before doing anything.
    case notSent
    /// Home Assistant answered 401. Most likely nothing was done, but part of it can be (QA-193): say it
    /// failed, and never send it again before a reading.
    case refusedReadFirst
    /// Home Assistant may have acted. Only a reading can tell; never send it again before one.
    case unknown
}

/// Whether a command's request left. Its `watch` goes in as `HaClient.callService`'s `isAuthorized`, which is
/// asked right before the request leaves, after any renewal of the sign-in.
public final class HaSendLeft: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    public init() {}

    public var value: Bool { lock.withLock { left } }

    public func watch(_ isAuthorized: @escaping @Sendable () -> Bool = { true }) -> @Sendable () -> Bool {
        { [self] in
            guard isAuthorized() else { return false }
            lock.withLock { left = true }
            return true
        }
    }
}

/// Reads the error `HaClient.callService` threw. Anything not known to come from before the sending is
/// `.unknown`. `left`: whether the request left (`HaSendLeft`); one that didn't was not sent, whatever the
/// error: a renewal of the sign-in can time out too.
public func haSendFailure(_ error: any Error, left: Bool = true) -> HaSendFailure {
    guard left else { return .notSent }
    switch error {
    case let error as HaError where error.code == 401: return .refusedReadFirst
    case let error as HaError:
        // No code: `HaClient` stopped before the request (no token, a bad address, changed settings).
        return error.code == 0 || (400..<500).contains(error.code) ? .notSent : .unknown
    case let error as URLError:
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return .notSent
        default: return .unknown
        }
    default: return .unknown
    }
}
