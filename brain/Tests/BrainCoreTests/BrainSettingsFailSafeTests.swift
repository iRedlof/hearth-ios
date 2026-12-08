import Foundation
#if canImport(Glibc)
import Glibc
#endif
import HearthCore
import Testing
@testable import BrainCore

/// What a failing disk, a downgrade or an early API call can do to settings.json and run.json:
/// never fail open (watch-only off, or a run back from the dead, after a restart).
@Suite struct BrainSettingsFailSafeTests {
    /// The settings a file on disk holds before the test: watch-only off, a location.
    static let off = BrainSettings(watchOnly: false, location: BrainSettingsTests.location,
                                   acceptMode: .lastTwoMinutes)

    static func write(_ settings: BrainSettings, to url: URL) throws {
        try JSONEncoder().encode(settings).write(to: url)
    }

    /// `KeptFileOps` whose write / remove / move aside fail (ENOSPC, EIO) for the named files.
    static func faults(write: Set<String> = [], writeLandsThenFails: Set<String> = [],
                       remove: Set<String> = [], moveAside: Set<String> = []) -> KeptFileOps {
        let system = KeptFileOps.system
        return KeptFileOps(
            write: { data, url, sync in
                if write.contains(url.lastPathComponent) {
                    throw BrainFileError.cannotWrite(path: url.path, errno: ENOSPC)
                }
                let report = try system.write(data, url, sync)
                if writeLandsThenFails.contains(url.lastPathComponent) {
                    // The rename landed; the directory flush then failed.
                    throw BrainFileError.cannotWrite(path: url.deletingLastPathComponent().path, errno: EIO)
                }
                return report
            },
            remove: { url, sync in
                if remove.contains(url.lastPathComponent) {
                    throw BrainFileError.cannotRemove(path: url.path, reason: "EIO")
                }
                return try system.remove(url, sync)
            },
            moveAside: { url, aside, sync in
                if moveAside.contains(url.lastPathComponent) {
                    throw BrainFileError.cannotWrite(path: aside.path, errno: EIO)
                }
                return try system.moveAside(url, aside, sync)
            })
    }

    // MARK: - Watch-only on that cannot be saved (IMPORTANT 1)

    /// A full disk: the write fails, the old file (watch-only off) stays. It is set aside, so a
    /// restart reads no file: the defaults, watch-only.
    @Test func watchOnlyOnThatCannotBeSavedSetsTheOldFileAside() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(write: ["settings.json"]))
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        await h.runtime.tick()
        #expect(await h.runtime.settings == Self.off)

        try await h.runtime.setWatchOnly(true) // safe after a restart: not thrown
        #expect(await h.runtime.settings.watchOnly)
        #expect(!FileManager.default.fileExists(atPath: h.file("settings.json").path))
        #expect(FileManager.default.fileExists(atPath: h.file("settings.json.unsaved").path))
        #expect(h.logs.lines.contains { $0.contains("set aside as settings.json.unsaved") })

        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings.watchOnly, "a restart never reads watch-only off")
    }

    @Test func watchOnlyOnThatCannotBeSavedNorSetAsideIsThrown() async throws {
        let h = try await RuntimeHarness.make(
            keptFiles: Self.faults(write: ["settings.json"], moveAside: ["settings.json"]))
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        await h.runtime.tick()

        await #expect(throws: BrainFileError.self) { try await h.runtime.setWatchOnly(true) }
        #expect(await h.runtime.settings.watchOnly, "on in memory at once")
        #expect(h.logs.lines.contains { $0.contains("a restart may read watch-only off") })
        #expect(try h.events(kind: "error").contains { $0.contains("a restart may read it off") })
    }

    /// The rename landed but the directory flush failed: the file already says watch-only, so
    /// nothing is set aside, and the owner is not told it was "not saved".
    @Test func watchOnlyOnWhoseFlushFailedKeepsTheWrittenFile() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(writeLandsThenFails: ["settings.json"]))
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        await h.runtime.tick()

        try await h.runtime.setWatchOnly(true)
        #expect(!FileManager.default.fileExists(atPath: h.file("settings.json.unsaved").path))
        #expect(h.logs.lines.contains { $0.contains("already reads as watch-only") })
        #expect(!h.logs.lines.contains { $0.contains("not saved") })
        let after = try await h.restarted()
        await after.runtime.tick()
        var expected = Self.off
        expected.watchOnly = true
        #expect(await after.runtime.settings == expected, "the location is kept")
    }

    /// The same failed flush on a change that is not adopted now: the words say it "may only
    /// apply after a restart", which is what happens.
    @Test func aChangeWhoseFlushFailedMayApplyAfterARestart() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(writeLandsThenFails: ["settings.json"]))
        defer { h.cleanup() }
        await h.runtime.tick()

        await #expect(throws: BrainFileError.self) { try await h.runtime.saveSettings(Self.off) }
        #expect(await h.runtime.settings == BrainSettings(), "not adopted now")
        let line = try #require(h.logs.lines.first { $0.contains("may not have been saved") })
        #expect(line.contains("may only apply after a restart"))
        #expect(try h.events(kind: "error").contains { $0.contains("Settings may not have been saved") })
    }

    // MARK: - An ended run stays ended (IMPORTANT 2)

    @Test func anEndedRunThatCannotBeRemovedNeverComesBack() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(remove: ["run.json"]))
        defer { h.cleanup() }
        await h.runtime.tick()
        try await h.runtime.saveRun(RunRecord(run: BrainSettingsTests.run, startedAt: t0, source: "auto", device: nil))

        await #expect(throws: BrainFileError.self) { try await h.runtime.endRun() }
        #expect(await h.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
        #expect(FileManager.default.fileExists(atPath: h.file("run.json.ended").path))

        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.runRecord == nil, "the ended run is not resumed")
    }

    @Test func anEndedRunThatCannotBeRemovedNorSetAsideSaysSo() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(remove: ["run.json"], moveAside: ["run.json"]))
        defer { h.cleanup() }
        await h.runtime.tick()
        try await h.runtime.saveRun(RunRecord(run: BrainSettingsTests.run, startedAt: t0, source: "auto", device: nil))

        await #expect(throws: BrainFileError.self) { try await h.runtime.endRun() }
        #expect(await h.runtime.runRecord == nil, "over in memory at once")
        #expect(h.logs.lines.contains { $0.contains("a restart may resume the run") })
    }

    /// A removal is flushed like a write: the directory is synced after the unlink.
    @Test func removeAndMoveAsideFlushTheDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("remove-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("run.json")
        let syncs = SyncCount()

        try Data("{}".utf8).write(to: file)
        try OwnerOnlyFile.remove(file, directorySync: syncs.sync)
        #expect(syncs.count == 1)
        try OwnerOnlyFile.remove(file, directorySync: syncs.sync)
        #expect(syncs.count == 1, "nothing removed, nothing to flush")

        try Data("{}".utf8).write(to: file)
        try OwnerOnlyFile.moveAside(file, to: dir.appendingPathComponent("run.json.ended"), directorySync: syncs.sync)
        #expect(syncs.count == 2)

        try Data("{}".utf8).write(to: file)
        #expect(throws: BrainFileError.self) { try OwnerOnlyFile.remove(file, directorySync: { _ in EIO }) }
        try Data("{}".utf8).write(to: file)
        #expect(try OwnerOnlyFile.remove(file, directorySync: { _ in EINVAL }).directorySyncSkipped == EINVAL)
    }

    // MARK: - Newer and unreadable files are left in place (MINOR 1 and 2)

    @Test func aNewerSettingsFileIsLeftInPlaceAndReadAsWatchOnly() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let newer = Data(#"{"version":2,"watchOnly":false,"somethingNew":1}"#.utf8)
        try newer.write(to: h.file("settings.json"))

        await h.runFor(30 * 60)
        #expect(await h.runtime.settings == BrainSettings())
        #expect(try Data(contentsOf: h.file("settings.json")) == newer, "left exactly as it was")
        #expect(!FileManager.default.fileExists(atPath: h.file("settings.json.corrupt").path))
        #expect(h.logs.lines.filter { $0.contains("settings.json is from a newer brain") }.count == 1)
        #expect(try h.events(kind: "error").filter { $0.contains("newer brain") }.count == 1)
    }

    @Test func aNewerRunFileIsLeftInPlaceAndReadAsNoRun() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let newer = Data(#"{"version":2,"runWire":"1|0|0|5|0|||"}"#.utf8)
        try newer.write(to: h.file("run.json"))

        await h.runFor(30 * 60)
        #expect(await h.runtime.runRecord == nil)
        #expect(try Data(contentsOf: h.file("run.json")) == newer)
        #expect(h.logs.lines.filter { $0.contains("run.json is from a newer brain") }.count == 1)
    }

    /// A file that cannot be read (here: a directory in its place) is not called damaged and
    /// not moved: its contents are unknown. This boot uses the safe defaults.
    @Test func unreadableFilesAreLeftInPlaceWithTheSafeDefaults() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        for name in ["settings.json", "run.json"] {
            try FileManager.default.createDirectory(at: h.file(name), withIntermediateDirectories: false)
        }

        await h.runFor(30 * 60)
        #expect(await h.runtime.settings.watchOnly)
        #expect(await h.runtime.runRecord == nil)
        for name in ["settings.json", "run.json"] {
            #expect(FileManager.default.fileExists(atPath: h.file(name).path), "\(name) left in place")
            #expect(!FileManager.default.fileExists(atPath: h.file("\(name).corrupt").path))
            #expect(h.logs.lines.filter { $0.contains("\(name) could not be read") }.count == 1)
        }
    }

    // MARK: - Before boot

    /// The files are not loaded before boot: a change then would overwrite them from the
    /// in-memory defaults, so it is refused.
    @Test func changesBeforeBootAreRefused() async throws {
        let h = try await RuntimeHarness.make(synced: false)
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        await h.runtime.tick()

        await #expect(throws: BrainStarting()) { try await h.runtime.saveSettings(BrainSettings()) }
        await #expect(throws: BrainStarting()) { try await h.runtime.setWatchOnly(false) }
        let record = RunRecord(run: BrainSettingsTests.run, startedAt: t0, source: "auto", device: nil)
        await #expect(throws: BrainStarting()) { try await h.runtime.saveRun(record) }
        await #expect(throws: BrainStarting()) { try await h.runtime.endRun() }
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))

        h.sync.isSynced = true
        await h.runtime.tick()
        #expect(await h.runtime.settings == Self.off, "the saved settings are intact")
    }

    /// Watch-only on before boot is never refused: it is applied straight after the files load,
    /// over the saved watch-only off, and saved (the rest of the saved settings are kept).
    @Test func watchOnlyOnBeforeBootSurvivesTheBootLoad() async throws {
        let h = try await RuntimeHarness.make(synced: false)
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        await h.runtime.tick()

        try await h.runtime.setWatchOnly(true)
        #expect(await h.runtime.snapshot().settings.watchOnly)
        h.sync.isSynced = true
        await h.runtime.tick()
        var expected = Self.off
        expected.watchOnly = true
        #expect(await h.runtime.settings == expected)

        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings == expected, "saved, not only in memory")
    }
}

/// Counts directory flushes (always succeeding).
final class SyncCount: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.withLock { calls } }
    var sync: OwnerOnlyFile.DirectorySync { { [self] _ in lock.withLock { calls += 1 }; return 0 } }
}
