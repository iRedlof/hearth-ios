import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Another request for the same door is still in flight, and this one didn't wait: it was never sent.
public struct HaDoorBusy: Error, Equatable, Sendable {
    public init() {}
}

/// Door transport is ordered per entity through an App Group sidecar, never the state-store lock:
/// a second command for the same door waits until the first one's request has finished (an Open
/// still in flight completes before a Stop enters transport).
///
/// The sidecar's file lock is held only for a moment, to claim and to clear the door's in-flight
/// mark, never across the network call (#222 review I5): iOS ends a suspended process that holds a
/// file lock in a shared container (0xdead10cc). A mark left by a process that died is stale after
/// `staleAfter`, longer than a request's own 10 s timeout.
public struct HaDoorServiceGate: HaServiceGate {
    private let directory: URL
    private let entityID: String
    private let waits: Bool
    private let onContention: @Sendable () -> Void
    public static let staleAfter: TimeInterval = 15

    /// `waits` false: a door whose request is still in flight gets nothing from this one (`HaDoorBusy`).
    public init(directory: URL, entityID: String, waits: Bool = true, onContention: @escaping @Sendable () -> Void = {}) {
        self.directory = directory; self.entityID = entityID; self.waits = waits; self.onContention = onContention
    }

    public func dispatch<T: Sendable>(isAuthorized: @Sendable () -> Bool,
        body: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data(entityID.utf8)).map { String(format: "%02x", $0) }.joined()
        let sidecar = directory.appendingPathComponent("ha-door-\(key).dispatch.lock")
        let mark = directory.appendingPathComponent("ha-door-\(key).inflight")
        let token = UUID().uuidString
        var notified = false
        while try !claim(sidecar: sidecar, mark: mark, token: token) {
            guard waits else { throw HaDoorBusy() }
            if !notified { notified = true; onContention() }
            try await Task.sleep(for: .milliseconds(20))
            try Task.checkCancellation()
        }
        defer { try? release(sidecar: sidecar, mark: mark, token: token) }   // a mark left behind goes stale
        try Task.checkCancellation()
        guard isAuthorized() else { throw HaError("Configuration changed · Refresh to check") }
        return try await body()
    }

    /// Under a brief lock: writes this request's in-flight mark when none is live. False: another
    /// request for the same door is still in flight.
    private func claim(sidecar: URL, mark: URL, token: String) throws -> Bool {
        try briefly(sidecar) {
            if let data = try? Data(contentsOf: mark), let text = String(data: data, encoding: .utf8),
               let at = Double(text.split(separator: " ").last ?? ""),
               Date().timeIntervalSince1970 - at < Self.staleAfter { return false }
            try Data("\(token) \(Date().timeIntervalSince1970)".utf8).write(to: mark, options: .atomic)
            return true
        }
    }

    /// Under a brief lock: clears the mark if it is still this request's.
    private func release(sidecar: URL, mark: URL, token: String) throws {
        try briefly(sidecar) {
            if let data = try? Data(contentsOf: mark), String(data: data, encoding: .utf8)?.hasPrefix(token) == true {
                try FileManager.default.removeItem(at: mark)
            }
        }
    }

    /// Runs `body` holding the sidecar's lock, then lets it go; nothing in `body` waits on the network.
    private func briefly<T>(_ sidecar: URL, _ body: () throws -> T) throws -> T {
        let descriptor = open(sidecar.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: sidecar.path)
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }
}
