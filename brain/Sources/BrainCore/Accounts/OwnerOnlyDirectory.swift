import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Directories under /data that hold an account's files or the 0.2 archive: owner-only (0700),
/// and flushed into their parent so a new directory survives a power cut. The files inside are
/// written by `OwnerOnlyFile`.
enum OwnerOnlyDirectory {
    static let mode: mode_t = 0o700

    /// Creates the directory (its parent must exist), or tightens an existing one to 0700. Something
    /// else at the path (a file, a link) is an error, never followed or replaced.
    static func create(_ url: URL) throws {
        let path = url.path
        if mkdir(path, mode) != 0 {
            let failure = errno
            var info = stat()
            guard failure == EEXIST, lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                throw BrainFileError.cannotWrite(path: path, errno: failure)
            }
        }
        // mkdir's mode is narrowed by the umask; chmod sets exactly 0700 either way.
        guard chmod(path, mode) == 0 else { throw BrainFileError.cannotWrite(path: path, errno: errno) }
        try flushParent(of: url)
    }

    /// The names in the directory (an error when it cannot be listed).
    static func list(_ url: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: url.path)
        } catch {
            throw BrainFileError.cannotRead(path: url.path, reason: "cannot list the directory")
        }
    }

    /// Whether `url` is a directory (a link to one is not).
    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// Flushes the parent's entry for `url` (a new directory, or a linked file). A filesystem that
    /// cannot (EINVAL, ENOTSUP) is not an error, as for `OwnerOnlyFile`.
    static func flushParent(of url: URL) throws {
        let parent = url.deletingLastPathComponent().path
        let fd = open(parent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw BrainFileError.notFlushed(path: parent, errno: errno) }
        let failure = fsync(fd) == 0 ? 0 : errno
        close(fd)
        guard failure == 0 || OwnerOnlyFile.unsupportedDirectorySync.contains(failure) else {
            throw BrainFileError.notFlushed(path: parent, errno: failure)
        }
    }
}
