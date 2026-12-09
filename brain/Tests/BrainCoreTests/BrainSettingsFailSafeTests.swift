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
                    throw BrainFileError.notFlushed(path: url.deletingLastPathComponent().path, errno: EIO)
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
        #expect(!h.logs.lines.contains { $0.contains("not applied now") }, "watch-only on is applied now")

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

    /// The file on disk turned unreadable, or a newer brain's, after boot: a restart may read it
    /// as watch-only off (once readable, or by the newer brain), so it is set aside too.
    @Test(arguments: ["unreadable", "newer"])
    func watchOnlyOnThatCannotBeSavedSetsAsideAnUntrustedFile(disk: String) async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(write: ["settings.json"]))
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        await h.runtime.tick()
        try FileManager.default.removeItem(at: h.file("settings.json"))
        if disk == "unreadable" {
            try FileManager.default.createDirectory(at: h.file("settings.json"), withIntermediateDirectories: false)
        } else {
            try Data(#"{"version":2,"watchOnly":false}"#.utf8).write(to: h.file("settings.json"))
        }

        try await h.runtime.setWatchOnly(true)
        #expect(!FileManager.default.fileExists(atPath: h.file("settings.json").path))
        #expect(FileManager.default.fileExists(atPath: h.file("settings.json.unsaved").path))
    }

    /// Any failed save that keeps watch-only on checks the disk, not only `setWatchOnly(true)`:
    /// memory can be on (the defaults, after an unreadable file) while the disk says off.
    @Test func anyFailedSaveWithWatchOnlyOnChecksTheDisk() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(write: ["settings.json"]))
        defer { h.cleanup() }
        await h.runtime.tick()
        try Self.write(Self.off, to: h.file("settings.json")) // memory: the defaults (on)
        var change = BrainSettings()
        change.acceptMode = .lastTwoMinutes

        await #expect(throws: BrainFileError.self) { try await h.runtime.saveSettings(change) }
        #expect(await h.runtime.settings.watchOnly)
        #expect(FileManager.default.fileExists(atPath: h.file("settings.json.unsaved").path))
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings.watchOnly)
    }

    // MARK: - A downgrade keeps the newer file (MINOR 6)

    @Test func theFirstSaveAfterADowngradeKeepsTheNewerFile() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let newer = Data(#"{"version":2,"watchOnly":false}"#.utf8)
        try newer.write(to: h.file("settings.json"))
        await h.runtime.tick()

        try await h.runtime.saveSettings(Self.off)
        try await h.runtime.saveSettings(BrainSettings())
        #expect(try Data(contentsOf: h.file("settings.json.newer")) == newer, "the newer file is kept")
        #expect(h.logs.lines.filter { $0.contains("is kept as settings.json.newer") }.count == 1, "logged once")
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings == BrainSettings())
    }

    // MARK: - A flush that fails after the rename or removal (MINOR 4)

    /// The rename or unlink already happened; only the directory flush failed. That is a
    /// warning, not "could not".
    @Test func aFailedFlushAfterAMoveOrRemovalIsOnlyAWarning() async throws {
        let flush = FlushFault()
        let h = try await RuntimeHarness.make(directorySync: flush.sync)
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(FileManager.default.fileExists(atPath: h.file("session.json").path))

        flush.failing = true
        try await h.runtime.forgetCredentials()
        #expect(!FileManager.default.fileExists(atPath: h.file("session.json").path))
        #expect(!h.logs.lines.contains { $0.contains("Could not remove the saved session") })
        #expect(h.logs.lines.contains { $0.contains("session.json") && $0.contains("could not be flushed") })

        try Data("{not json".utf8).write(to: h.file("signin.json"))
        let after = try await h.restarted(directorySync: flush.sync)
        await after.runtime.tick()
        #expect(FileManager.default.fileExists(atPath: h.file("signin.json.corrupt").path))
        #expect(!after.logs.lines.contains { $0.contains("Could not keep the damaged sign-in state aside") })
        #expect(after.logs.lines.contains { $0.contains("signin.json") && $0.contains("could not be flushed") })
    }

    // MARK: - Writes in call order (Codex, PR #84)

    /// A watch-only off that suspends while it sets a newer brain's file aside must not resume
    /// and write its off over a watch-only on asked for during that suspension: the newest
    /// request wins, on disk and in memory.
    @Test func watchOnlyOnDuringASuspendedOffWins() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        try Data(#"{"version":2,"watchOnly":false}"#.utf8).write(to: h.file("settings.json"))
        await h.runtime.tick() // a newer file: the first save sets it aside
        let runtime = h.runtime
        let hold = HookGate()
        await runtime.setSettingsAsideHook { await hold.pass() }

        let off = Task { try await runtime.setWatchOnly(false) }
        #expect(await eventually { hold.reached })
        let onDone = DoneFlag()
        let on = Task {
            defer { onDone.set() }
            return try await runtime.setWatchOnly(true)
        }
        // On is either queued behind the suspended off, or (without ordering) already done.
        #expect(await eventually { await runtime.keptFilesWaiting == 1 || onDone.isSet })
        #expect(await runtime.settings.watchOnly, "watch-only on is in force at once, even while queued")
        hold.release()
        #expect(try await off.value == .superseded, "the overtaken off writes nothing")
        #expect(try await on.value == .saved)

        #expect(await runtime.settings.watchOnly, "memory: the newer on")
        let disk = try JSONDecoder().decode(BrainSettings.self, from: Data(contentsOf: h.file("settings.json")))
        #expect(disk.watchOnly, "disk: the newer on")
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings.watchOnly)
    }

    /// Boots on `Self.off` and holds the file order inside the boot load (its hook), so later
    /// watch-only requests queue. Returns the boot task and the held hook.
    private static func bootHoldingTheOrder(_ h: RuntimeHarness) async throws -> (Task<Date, Never>, HookGate) {
        try write(off, to: h.file("settings.json"))
        let hold = HookGate()
        await h.runtime.setKeptFilesLoadedHook { await hold.pass() }
        let runtime = h.runtime
        let boot = Task { await runtime.tick() }
        #expect(await eventually { hold.reached })
        #expect(await runtime.settings.watchOnly == false, "memory starts off")
        return (boot, hold)
    }

    /// Watch-only on is in force in memory while it still waits for its turn to write.
    @Test func watchOnlyOnIsInForceWhileItWaits() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let (boot, hold) = try await Self.bootHoldingTheOrder(h)
        let runtime = h.runtime

        let on = Task { try await runtime.setWatchOnly(true) }
        #expect(await eventually { await runtime.keptFilesWaiting == 1 })
        #expect(await runtime.settings.watchOnly, "on before its turn to write")
        hold.release()
        _ = await boot.value
        #expect(try await on.value == .saved)
        let disk = try JSONDecoder().decode(BrainSettings.self, from: Data(contentsOf: h.file("settings.json")))
        #expect(disk.watchOnly)
    }

    /// The newest request wins the other way too: an off asked for after an on.
    @Test func aNewerOffAfterAnOnWins() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let (boot, hold) = try await Self.bootHoldingTheOrder(h)
        let runtime = h.runtime

        let on = Task { try await runtime.setWatchOnly(true) }
        #expect(await eventually { await runtime.keptFilesWaiting == 1 })
        let off = Task { try await runtime.setWatchOnly(false) }
        #expect(await eventually { await runtime.keptFilesWaiting == 2 })
        hold.release()
        _ = await boot.value
        #expect(try await on.value == .saved)
        #expect(try await off.value == .saved, "the newer off is not superseded")

        #expect(await runtime.settings.watchOnly == false)
        let disk = try JSONDecoder().decode(BrainSettings.self, from: Data(contentsOf: h.file("settings.json")))
        #expect(disk.watchOnly == false)
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings.watchOnly == false)
    }

    // MARK: - A move aside over an earlier aside, with a failing flush (round 3)

    /// An earlier aside is replaced without its own flush; the one flush after the rename covers
    /// both. So `notFlushed` can only mean the rename happened: the source is gone.
    @Test func moveAsideOverAnEarlierAsideRenamesBeforeItFlushes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("aside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let aside = dir.appendingPathComponent("settings.json.unsaved")
        try Data("old aside".utf8).write(to: aside)
        try Data("source".utf8).write(to: file)
        let syncs = SyncCount()

        #expect(throws: BrainFileError.notFlushed(path: dir.path, errno: EIO)) {
            try OwnerOnlyFile.moveAside(file, to: aside, directorySync: { _ in EIO })
        }
        #expect(!FileManager.default.fileExists(atPath: file.path), "the rename happened")
        #expect(try Data(contentsOf: aside) == Data("source".utf8))

        try Data("again".utf8).write(to: file)
        try OwnerOnlyFile.moveAside(file, to: aside, directorySync: syncs.sync)
        #expect(syncs.count == 1, "one flush covers the removal and the rename")
    }

    @Test func watchOnlyOnSetAsideOverAnEarlierUnsavedFileHoldsAfterARestart() async throws {
        let flush = FlushFault()
        let h = try await RuntimeHarness.make(directorySync: flush.sync,
                                              keptFiles: Self.faults(write: ["settings.json"]))
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        try Data("an earlier one".utf8).write(to: h.file("settings.json.unsaved"))
        await h.runtime.tick()

        flush.failing = true
        try await h.runtime.setWatchOnly(true)
        #expect(!FileManager.default.fileExists(atPath: h.file("settings.json").path))
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings.watchOnly, "a restart never reads watch-only off")
    }

    @Test func anEndedRunSetAsideOverAnEarlierEndedFileStaysEnded() async throws {
        let flush = FlushFault()
        let h = try await RuntimeHarness.make(directorySync: flush.sync, keptFiles: Self.faults(remove: ["run.json"]))
        defer { h.cleanup() }
        try Data("an earlier one".utf8).write(to: h.file("run.json.ended"))
        await h.runtime.tick()
        try await h.runtime.saveRun(RunRecord(run: BrainSettingsTests.run, startedAt: t0, source: "auto", device: nil))

        flush.failing = true
        await #expect(throws: BrainFileError.self) { try await h.runtime.endRun() }
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.runRecord == nil, "the ended run is not resumed")
    }

    /// The run's write landed and only the flush after it failed: the run is on disk, so it is
    /// started (adopted), with a warning, not reported as "not started".
    @Test func aRunWhoseFlushFailedIsStarted() async throws {
        let h = try await RuntimeHarness.make(keptFiles: Self.faults(writeLandsThenFails: ["run.json"]))
        defer { h.cleanup() }
        await h.runtime.tick()
        let record = RunRecord(run: BrainSettingsTests.run, startedAt: t0, source: "auto", device: nil)

        try await h.runtime.saveRun(record)
        #expect(await h.runtime.runRecord == record)
        #expect(!h.logs.lines.contains { $0.contains("not started") })
        #expect(h.logs.lines.contains { $0.contains("run.json") && $0.contains("could not be flushed") })
        // No reading yet: the first one judges a restored run (Task 5 ends one ChargePoint does not show).
        h.stub.setDefault(.userStatus, .offline(.notConnectedToInternet))
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.runRecord == record)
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

    /// The first moment boot can suspend after adopting the files (where an acting command could
    /// run) already has the watch-only on that was asked for, and already has it on disk.
    @Test func watchOnlyOnBeforeBootHoldsFromTheFirstSuspension() async throws {
        let h = try await RuntimeHarness.make(synced: false)
        defer { h.cleanup() }
        try Self.write(Self.off, to: h.file("settings.json"))
        let runtime = h.runtime
        let file = h.file("settings.json")
        let seen = SeenWatchOnly()
        await runtime.setKeptFilesLoadedHook {
            let onDisk = (try? JSONDecoder().decode(BrainSettings.self, from: Data(contentsOf: file)))?.watchOnly
            seen.add(memory: await runtime.settings.watchOnly, disk: onDisk)
        }
        try await runtime.setWatchOnly(true)

        h.sync.isSynced = true
        await runtime.tick()
        #expect(seen.values == [SeenWatchOnly.Value(memory: true, disk: true)])
    }
}

/// A directory flush that fails (EIO) while `failing` is set.
final class FlushFault: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    var failing: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
    var sync: OwnerOnlyFile.DirectorySync { { [self] fd in failing ? EIO : (fsync(fd) == 0 ? 0 : errno) } }
}

/// What the boot seam saw.
final class SeenWatchOnly: @unchecked Sendable {
    struct Value: Equatable { let memory: Bool; let disk: Bool? }
    private let lock = NSLock()
    private var kept: [Value] = []
    var values: [Value] { lock.withLock { kept } }
    func add(memory: Bool, disk: Bool?) { lock.withLock { kept.append(Value(memory: memory, disk: disk)) } }
}

/// Counts directory flushes (always succeeding).
final class SyncCount: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.withLock { calls } }
    var sync: OwnerOnlyFile.DirectorySync { { [self] _ in lock.withLock { calls += 1 }; return 0 } }
}

/// A hook that holds its caller until `release()`, and says when it was reached.
final class HookGate: @unchecked Sendable {
    private let lock = NSLock()
    private var wasReached = false
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?

    var reached: Bool { lock.withLock { wasReached } }

    func pass() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let go = lock.withLock { () -> Bool in
                wasReached = true
                if released { return true }
                waiter = continuation
                return false
            }
            if go { continuation.resume() }
        }
    }

    func release() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            released = true
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume()
    }
}

final class DoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var isSet: Bool { lock.withLock { done } }
    func set() { lock.withLock { done = true } }
}
