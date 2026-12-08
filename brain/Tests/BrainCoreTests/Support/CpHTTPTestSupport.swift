import Foundation
import Testing
@testable import BrainCore

/// Runs `body` with a ChargePoint HTTP client of its own, shut down afterwards whatever `body`
/// does (a client still running when its last reference goes traps in debug builds). `body`'s
/// error is the one thrown; a shutdown that then fails too is recorded as an issue. A shutdown
/// error is thrown only when `body` succeeded.
@discardableResult
func withCpHTTP<T: Sendable>(_ body: (CpHTTPClient) async throws -> T) async throws -> T {
    let http = CpHTTPClient()
    let value: T
    do {
        value = try await body(http)
    } catch {
        do {
            try await http.shutdown()
        } catch let shutdownError {
            Issue.record("the test's HTTP client did not shut down: \(shutdownError)")
        }
        throw error
    }
    try await http.shutdown()
    return value
}
