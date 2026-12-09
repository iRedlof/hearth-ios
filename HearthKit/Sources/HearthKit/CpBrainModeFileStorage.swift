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
    /// The verdict is a few hundred bytes; anything far larger is not ours.
    public static let maximumBytes = 16 * 1024

    private let directory: URL
    /// The record's base name: `<name>.json`, its lock `<name>.lock`, staged copies `.<name>-*.json`.
    private let name: String
    private let maximumBytes: Int

    /// `name` (without extension) lets other App Group records, such as the brain's phone view,
    /// share this storage; the default is the brain-mode verdict.
    public init(directory: URL, name: String = "cp-brain-mode", maximumBytes: Int = CpBrainModeFileStorage.maximumBytes) {
        self.directory = directory; self.name = name; self.maximumBytes = maximumBytes
    }

    private var file: URL { directory.appendingPathComponent(name + ".json") }

    public func read() throws -> Data? {
        do {
            let data = try Data(contentsOf: file)
            return data.count <= maximumBytes ? data : nil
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
        let staged = directory.appendingPathComponent(".\(name)-\(UUID().uuidString).json")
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
        let path = directory.appendingPathComponent(name + ".lock").path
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
