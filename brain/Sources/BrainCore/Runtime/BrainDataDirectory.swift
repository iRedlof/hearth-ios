import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Care of /data at start-up, before anything else reads or writes it.
public enum BrainDataDirectory {
    /// Removes every temporary file `OwnerOnlyFile.write` left behind (`<name>.tmp-<UUID>`): a
    /// crash between its write and its rename leaves one, and a credentials one holds the
    /// password. Only regular files are removed (a link is never followed). Returns how many.
    public static func sweepTemporaries(in directory: URL) throws -> Int {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            throw BrainFileError.cannotRead(path: directory.path, reason: "cannot list the directory")
        }
        var removed = 0
        for name in names where isTemporaryName(name) {
            let path = directory.appendingPathComponent(name).path
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            guard unlink(path) == 0 else {
                throw BrainFileError.cannotRemove(path: path, reason: String(cString: strerror(errno)))
            }
            removed += 1
        }
        return removed
    }

    /// `<name>.tmp-<UUID>`, the name `OwnerOnlyFile.write` gives its temporary file.
    static func isTemporaryName(_ name: String) -> Bool {
        guard let marker = name.range(of: OwnerOnlyFile.temporaryMarker, options: .backwards),
              marker.lowerBound != name.startIndex else { return false }
        return UUID(uuidString: String(name[marker.upperBound...])) != nil
    }

    /// The one log line for a file under /data the brain cannot open at start-up: it names the
    /// file and the fix. The brain still refuses to start (it never replaces device.json or the
    /// history on its own); deleting the file is the owner's choice. signin.json is never named:
    /// it keeps the sign-in history, so the hourly sign-in limit holds after the fix.
    public static func cannotOpenLine(file: String, error: Error) -> String {
        let extra = file == "brain.sqlite" ? " (with brain.sqlite-wal and brain.sqlite-shm, if they are there)" : ""
        return "The brain could not open /data/\(file) (\(error)). If it is damaged: Stop the add-on, "
            + "delete /data/\(file)\(extra) (see Recovery in the add-on's Documentation tab), then start it again. "
            + "signin.json is kept, so the sign-in limit still holds."
    }
}
