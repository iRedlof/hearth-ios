import Foundation
import Testing
@testable import BrainCore

/// Runs `body` with a ChargePoint HTTP client of its own, shut down afterwards whatever `body`
/// does (a client still running when its last reference goes traps in debug builds).
@discardableResult
func withCpHTTP<T: Sendable>(_ body: (CpHTTPClient) async throws -> T) async throws -> T {
    let http = CpHTTPClient()
    let result: Result<T, Error>
    do { result = .success(try await body(http)) } catch { result = .failure(error) }
    try await http.shutdown()
    return try result.get()
}
