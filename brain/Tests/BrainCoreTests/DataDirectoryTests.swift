import Foundation
import Testing
@testable import BrainCore

/// Boot-time care of /data: temporary files a crash left behind (they can hold the password)
/// are removed, and a damaged file is named with its fix (final review MINOR 5 and 6).
@Suite struct DataDirectoryTests {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-data-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func names(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    @Test func sweepRemovesEveryLeftOverTemporaryFile() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let leftOvers = ["credentials.json.tmp-\(UUID().uuidString)", "session.json.tmp-\(UUID().uuidString)",
                         "secret.tmp-\(UUID().uuidString)"]
        let kept = ["credentials.json", "signin.json", "device.json", "brain.sqlite", "notes.tmp-later"]
        for name in leftOvers + kept {
            try Data(#"{"password":"fake-password-left"}"#.utf8).write(to: dir.appendingPathComponent(name))
        }

        let removed = try BrainDataDirectory.sweepTemporaries(in: dir)

        #expect(removed == 3)
        #expect(try names(in: dir) == kept.sorted())
    }

    @Test func sweepOfACleanDirectoryRemovesNothing() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("{}".utf8).write(to: dir.appendingPathComponent("signin.json"))

        #expect(try BrainDataDirectory.sweepTemporaries(in: dir) == 0)
        #expect(try names(in: dir) == ["signin.json"])
    }

    /// A directory named like a temporary file is not a file the brain wrote: it is left alone.
    @Test func sweepLeavesDirectoriesAlone() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let odd = dir.appendingPathComponent("session.json.tmp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: false)

        #expect(try BrainDataDirectory.sweepTemporaries(in: dir) == 0)
        #expect(FileManager.default.fileExists(atPath: odd.path))
    }

    @Test func aWriteInterruptedBeforeItsRenameIsSweptAtTheNextBoot() throws {
        let dir = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("credentials.json")
        try OwnerOnlyFile.write(Data("{}".utf8), to: target)
        // What a crash between the write and the rename leaves.
        let orphan = dir.appendingPathComponent("credentials.json.tmp-\(UUID().uuidString)")
        try Data(#"{"password":"fake-password-orphan"}"#.utf8).write(to: orphan)

        #expect(try BrainDataDirectory.sweepTemporaries(in: dir) == 1)
        #expect(try names(in: dir) == ["credentials.json"])
    }

    @Test(arguments: ["device.json", "brain.sqlite"])
    func aDamagedFileIsNamedWithItsFix(name: String) {
        let line = BrainDataDirectory.cannotOpenLine(file: name, error: BrainFileError.cannotRead(
            path: "/data/\(name)", reason: "damaged device identity"))
        #expect(line.contains(name))
        #expect(line.contains("Stop the add-on"))
        #expect(line.contains("delete /data/\(name)"))
        #expect(line.contains("start it again"))
        #expect(line.contains("signin.json is kept"))
        #expect(!line.contains("\n"))
    }

    @Test func theDatabaseFixNamesItsSideFiles() {
        let line = BrainDataDirectory.cannotOpenLine(file: "brain.sqlite", error: BrainFileError.cannotRead(
            path: "/data/brain.sqlite", reason: "file is not a database"))
        #expect(line.contains("brain.sqlite-wal"))
        #expect(line.contains("brain.sqlite-shm"))
    }
}
