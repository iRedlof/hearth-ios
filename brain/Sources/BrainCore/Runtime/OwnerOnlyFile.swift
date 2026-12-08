import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Why a file under /data could not be read or written. Carries the path and `errno` only,
/// never the contents.
public enum BrainFileError: Error, Equatable, Sendable {
    case cannotWrite(path: String, errno: Int32)
    case cannotRead(path: String, reason: String)
    case cannotRemove(path: String, reason: String)
    /// The write, rename or removal is in place, but the directory flush after it failed
    /// (`path` is the directory): the change may not survive a power cut.
    case notFlushed(path: String, errno: Int32)
}

/// Files that hold secrets or the brain's state (credentials.json, session.json, signin.json,
/// device.json): owner-only (0600) from the first byte, replaced atomically.
///
/// A write goes to a fresh temporary file opened `O_CREAT | O_EXCL` with mode 0600 (so the
/// contents are never readable by anyone else, even for a moment, whatever the umask), is
/// flushed with `fsync`, then renamed over the target, and the directory is flushed too. A crash
/// leaves either the old file or the new one, never half of one.
enum OwnerOnlyFile {
    static let mode: mode_t = 0o600
    /// A write's temporary file is `<target>.tmp-<UUID>` (swept at boot: `BrainDataDirectory`).
    static let temporaryMarker = ".tmp-"

    /// Flushes an open directory: returns 0, or the `errno` it failed with. A seam for tests.
    typealias DirectorySync = @Sendable (Int32) -> Int32
    static let systemDirectorySync: DirectorySync = { fd in fsync(fd) == 0 ? 0 : errno }

    /// What a write could not do without failing.
    struct WriteReport: Equatable, Sendable {
        /// The `errno` of a refused directory fsync (EINVAL, ENOTSUP), or nil when it synced.
        let directorySyncSkipped: Int32?
    }

    @discardableResult
    static func write(_ data: Data, to url: URL, directorySync: DirectorySync = systemDirectorySync) throws -> WriteReport {
        let target = url.path
        let temporary = target + temporaryMarker + UUID().uuidString
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard fd >= 0 else { throw BrainFileError.cannotWrite(path: target, errno: errno) }
        var failure: Error?
        do {
            try writeAll(data, to: fd, path: target)
            if fsync(fd) != 0 { throw BrainFileError.cannotWrite(path: target, errno: errno) }
        } catch {
            failure = error
        }
        if close(fd) != 0 && failure == nil { failure = BrainFileError.cannotWrite(path: target, errno: errno) }
        if let failure {
            unlink(temporary)
            throw failure
        }
        guard rename(temporary, target) == 0 else {
            let failure = errno
            unlink(temporary)
            throw BrainFileError.cannotWrite(path: target, errno: failure)
        }
        return WriteReport(directorySyncSkipped: try syncDirectory(of: url, sync: directorySync))
    }

    /// Directory fsync errors that only mean "this filesystem does not do that" (some network
    /// and FUSE filesystems): the file is written; the caller logs it once.
    static let unsupportedDirectorySync: Set<Int32> = [EINVAL, ENOTSUP]

    /// Flushes the directory entry, so the rename itself survives a power cut. Returns the
    /// `errno` when the filesystem does not support it (`unsupportedDirectorySync`); any other
    /// failure is thrown as `notFlushed` (the change is in place, but not known to be durable).
    private static func syncDirectory(of url: URL, sync: DirectorySync) throws -> Int32? {
        let directory = url.deletingLastPathComponent().path
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw BrainFileError.notFlushed(path: directory, errno: errno) }
        let failure = sync(fd)
        close(fd)
        if failure == 0 { return nil }
        if unsupportedDirectorySync.contains(failure) { return failure }
        throw BrainFileError.notFlushed(path: directory, errno: failure)
    }

    /// The file's contents, or nil when it does not exist. A file left looser than 0600 (by an
    /// older version, or by hand) is tightened first.
    static func read(_ url: URL) throws -> Data? {
        let files = FileManager.default
        guard files.fileExists(atPath: url.path) else { return nil }
        do {
            try files.setAttributes([.posixPermissions: Int(mode)], ofItemAtPath: url.path)
            return try Data(contentsOf: url)
        } catch {
            throw BrainFileError.cannotRead(path: url.path, reason: "\(type(of: error))")
        }
    }

    /// Removes the file, then flushes the directory so the removal survives a power cut (as a
    /// write's rename does). A missing file is not an error.
    @discardableResult
    static func remove(_ url: URL, directorySync: DirectorySync = systemDirectorySync) throws -> WriteReport {
        guard try removeUnflushed(url) else { return WriteReport(directorySyncSkipped: nil) }
        return WriteReport(directorySyncSkipped: try syncDirectory(of: url, sync: directorySync))
    }

    /// Moves a file aside (replacing an earlier copy), keeping it owner-only, then flushes the
    /// directory. A rename needs no free space. The earlier copy is removed without a flush of
    /// its own: the one flush after the rename covers both (same directory), so `notFlushed`
    /// from here always means the rename has happened.
    @discardableResult
    static func moveAside(_ url: URL, to aside: URL, directorySync: DirectorySync = systemDirectorySync) throws
        -> WriteReport {
        try removeUnflushed(aside)
        guard rename(url.path, aside.path) == 0 else {
            throw BrainFileError.cannotWrite(path: aside.path, errno: errno)
        }
        return WriteReport(directorySyncSkipped: try syncDirectory(of: url, sync: directorySync))
    }

    /// Removes the file (or directory) if it is there; returns whether it was. Not flushed.
    @discardableResult
    private static func removeUnflushed(_ url: URL) throws -> Bool {
        let files = FileManager.default
        guard files.fileExists(atPath: url.path) else { return false }
        do {
            try files.removeItem(at: url)
        } catch {
            throw BrainFileError.cannotRemove(path: url.path, reason: "\(type(of: error))")
        }
        return true
    }

    private static func writeAll(_ data: Data, to fd: Int32, path: String) throws {
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let written = systemWrite(fd, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw BrainFileError.cannotWrite(path: path, errno: errno)
                }
                offset += written
            }
        }
    }
}

#if canImport(Glibc)
private let systemWrite = Glibc.write
#else
private let systemWrite = Darwin.write
#endif
