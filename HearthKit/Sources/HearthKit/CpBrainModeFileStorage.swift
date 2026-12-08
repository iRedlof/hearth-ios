import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `CpBrainModeStorage` in a directory (the App Group's in the app and extensions, a temporary one
/// in tests). Writers take an `flock` on a sidecar lock file; each write is staged beside the record
/// and renamed over it, so readers need no lock and never see a partial record.
public struct CpBrainModeFileStorage: CpBrainModeStorage {
    static let fileName = "cp-brain-mode.json"
    private static let lockName = "cp-brain-mode.lock"
    /// The record is a few hundred bytes; anything far larger is not ours.
    private static let maximumBytes = 16 * 1024

    private let directory: URL

    public init(directory: URL) { self.directory = directory }

    private var file: URL { directory.appendingPathComponent(Self.fileName) }

    public func read() throws -> Data? {
        do {
            let data = try Data(contentsOf: file)
            return data.count <= Self.maximumBytes ? data : nil
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    public func update(_ body: (Data?) throws -> Data?) throws {
        try locked {
            guard let next = try body(try read()) else { return }
            try replace(next)
        }
    }

    public func remove() throws {
        try locked {
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    private func replace(_ data: Data) throws {
        let staged = directory.appendingPathComponent(".cp-brain-mode-\(UUID().uuidString).json")
        // The staged copy is gone after a successful rename; on failure it must not linger.
        defer { try? FileManager.default.removeItem(at: staged) }
        try data.write(to: staged, options: .withoutOverwriting)
        try protect(staged)
        guard rename(staged.path, file.path) == 0 else { throw posixError() }
    }

    private func protect(_ url: URL) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        // Widgets and background refresh read it while the phone is locked.
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(Self.lockName).path
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw posixError()
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    private func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
