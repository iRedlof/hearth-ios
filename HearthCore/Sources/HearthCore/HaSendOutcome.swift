import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a failed service call means for whatever it was to change.
public enum HaSendFailure: Codable, Equatable, Sendable {
    /// It never reached Home Assistant, or was refused: it can be sent again.
    case notSent
    /// Home Assistant may have acted. Only a reading can tell; never send it again before one.
    case unknown
}

/// Reads the error `HaClient.callService` threw. Anything not known to come from before the sending is
/// `.unknown`.
public func haSendFailure(_ error: any Error) -> HaSendFailure {
    switch error {
    case let error as HaError:
        // No code: `HaClient` stopped before the request (no token, a bad address, changed settings).
        error.code == 0 || (400..<500).contains(error.code) ? .notSent : .unknown
    case let error as URLError:
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: .notSent
        default: .unknown
        }
    default: .unknown
    }
}
