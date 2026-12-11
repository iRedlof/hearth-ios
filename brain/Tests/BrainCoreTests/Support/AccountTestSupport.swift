import Foundation
@testable import BrainCore

// Shared helpers for the Lane A suites (account store, sealed credentials, migration).

enum AccountTestSupport {
    /// 2026-12-10T12:00:00Z.
    static let start = Date(timeIntervalSince1970: 1_796_904_000)

    /// A new, empty directory under the system temp directory.
    static func temporaryDirectory(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A fresh data directory after the 0.3 migration (an empty `accounts.json`).
    static func migratedDirectory(_ label: String, role: BrainRole = .production) throws -> URL {
        let dir = try temporaryDirectory(label)
        _ = try Migration03.run(dataDirectory: dir, role: role)
        return dir
    }

    /// The repository root (this file is brain/Tests/BrainCoreTests/Support/).
    static let repositoryRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The 0.2.15 `/data` fixture (fake values only).
    static let fixture0215: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/data-0.2.15", isDirectory: true)

    /// A copy of the 0.2.15 fixture in a new temp directory, every file 0600 as on the add-on.
    static func copyOf0215(_ label: String) throws -> URL {
        let dir = try temporaryDirectory(label)
        let files = FileManager.default
        for name in try files.contentsOfDirectory(atPath: fixture0215.path) {
            let target = dir.appendingPathComponent(name)
            try files.copyItem(at: fixture0215.appendingPathComponent(name), to: target)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        }
        return dir
    }

    /// Every regular file under `root`, by its path relative to `root`.
    static func files(under root: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(atPath: rootPath) else { return found }
        while let relative = walker.nextObject() as? String {
            let path = rootPath + "/" + relative
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                continue
            }
            found[relative] = try Data(contentsOf: URL(fileURLWithPath: path))
        }
        return found
    }

    /// Every directory under `root`, relative to it.
    static func directories(under root: URL) -> Set<String> {
        var found: Set<String> = []
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(atPath: rootPath) else { return found }
        while let relative = walker.nextObject() as? String {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: rootPath + "/" + relative, isDirectory: &isDirectory),
               isDirectory.boolValue {
                found.insert(relative)
            }
        }
        return found
    }

    static func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? Int ?? -1) & 0o777
    }

    /// Whether any file under `root` holds `needle`'s UTF-8 bytes.
    static func anyFile(under root: URL, contains needle: String) throws -> Bool {
        let bytes = Data(needle.utf8)
        return try files(under: root).values.contains { $0.range(of: bytes) != nil }
    }
}
