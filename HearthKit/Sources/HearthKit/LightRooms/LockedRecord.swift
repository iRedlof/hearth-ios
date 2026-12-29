import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import os

/// One small value in a file the app and its widgets share. Every change loads, changes and saves under
/// one file lock, so two taps in two processes can't both act on the same old value.
///
/// Nothing may wait inside `update`: iOS ends a suspended process that holds a file lock in a shared
/// container (0xdead10cc).
public struct LockedRecord<Value: Codable & Sendable>: Sendable {
    private let file: URL
    private var lockFile: URL { file.appendingPathExtension("lock") }

    public init(directory: URL, name: String) { file = directory.appendingPathComponent(name + ".json") }

    /// The value now; nil when there is none, or when what was saved is damaged. A file is replaced whole,
    /// so reading needs no lock. Throws when the file is there but can't be read: that says nothing about
    /// its value, so nothing may be saved over it.
    public func load() throws -> Value? {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        do { return try JSONDecoder().decode(Value.self, from: data) }
        catch {
            // Never repaired or guessed: it counts as no record, and the next save replaces it.
            recordLogger.error("Damaged \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// `load` for a drawing, which has to show something: a file that can't be read counts as none.
    func loadToDraw() -> Value? {
        do { return try load() } catch {
            recordLogger.error("Couldn't read \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Replaces the value with what `change` leaves in it; nil removes the record. When this throws,
    /// nothing was saved. What that means for a tap is its caller's to decide (a light's tap still sends: `LightsRecords.refusal`).
    @discardableResult
    public func update<Result>(_ change: (inout Value?) throws -> Result) throws -> Result {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try locked {
            var value = try load()
            let result = try change(&value)
            if let value {
                try JSONEncoder().encode(value).write(to: file, options: Self.writing)
            } else {
                do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
            }
            return result
        }
    }

    private static var writing: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }

    private func locked<Result>(_ body: () throws -> Result) throws -> Result {
        let descriptor = open(lockFile.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: lockFile.path)
        #endif
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }
}

/// Also for what is drawn from a record.
let recordLogger = Logger(subsystem: "com.rohit.hearth", category: "LockedRecord")
