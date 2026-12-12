import Foundation

/// Settings and the run are not loaded until the brain boots (after the clock is synchronized):
/// a change before then would overwrite the saved files from the in-memory defaults.
public struct BrainStarting: Error, Equatable, Sendable, CustomStringConvertible {
    public var description: String { "The brain is starting; try again shortly" }
}

// The owner's settings (settings.json) and the brain's run (run.json): loaded at boot, saved
// before they are adopted. Both fail safe: settings that cannot be trusted mean watch-only on,
// a run that cannot be trusted means no run (Auto off).
// - A damaged file is kept aside as `<name>.corrupt` (like signin.json, never silently replaced).
// - A newer brain's file, or one that cannot be read, is left in place; this boot uses the safe
//   defaults. A newer one is kept as `<name>.newer` before this brain first saves over it.
// Each is logged and recorded once per boot.
//
// Every change to either file (and the boot load) runs through `keptFilesExclusively`, one at a
// time in call order, and reads the state it changes inside that order: a change that suspends
// (setting a newer brain's file aside, a log line) is never overtaken by a later one, so the
// newest watch-only request always wins, in memory and on disk.
extension AccountRuntime {
    // MARK: - Boot

    /// Loads both files at boot. A watch-only on asked for before boot holds from the moment the
    /// files are adopted, and is written before anything can suspend.
    func loadSettingsAndRun(at now: Date) async {
        await keptFilesExclusively { await loadSettingsAndRunInOrder(at: now) }
    }

    private func loadSettingsAndRunInOrder(at now: Date) async {
        let settingsLoad = RuntimeFiles.loadKept(BrainSettings.self, from: paths.settings, what: "a settings file")
        let runLoad = RuntimeFiles.loadKept(RunRecord.self, from: paths.run, what: "a run file")
        let watchOnlyAsked = pendingWatchOnlyOn
        let loaded = settingsLoad.value ?? BrainSettings()
        // Adopted with no suspension, so nothing can see them half-loaded.
        settings = loaded
        if watchOnlyAsked { settings.watchOnly = true }
        runRecord = runLoad.value
        // The Live Activity's next time is later than any kept before the restart.
        liveRevision.restore(runLoad.value?.liveStampedAt)
        settingsNewerOnDisk = { if case .newer = settingsLoad { return true }; return false }()
        runNewerOnDisk = { if case .newer = runLoad { return true }; return false }()
        pendingWatchOnlyOn = false
        keptFilesLoaded = true
        if watchOnlyAsked, !loaded.watchOnly {
            // `persistSettings` writes before its first suspension.
            let saved = await persistSettings(settings)
            await log.info("Applied watch-only on, asked for while the brain was starting"
                + (saved.isSaved ? "" : " (not saved; see above)"))
        }

        await keptFilesLoadedHook?()
        await removeExpiredOwnerAnswer(at: now)
        await report(settingsLoad, file: paths.settings, aside: paths.settingsAside, at: now,
                     fallback: "the brain is watch-only with the default settings")
        await report(runLoad, file: paths.run, aside: paths.runAside, at: now,
                     fallback: "there is no run, so Auto is off")
    }

    private func report<Value>(_ load: KeptFileLoad<Value>, file: URL, aside: URL, at now: Date,
                               fallback: String) async {
        let name = file.lastPathComponent
        switch load {
        case .missing, .loaded:
            return
        case .newer(let version):
            await log.error("\(name) is from a newer brain (version \(version)); it is left in place, "
                + "and \(fallback) until it is saved again (the first save moves it to \(name).newer)")
            await record(.error("\(name) is from a newer brain; \(fallback)"), at: now)
        case .unreadable:
            await log.error("\(name) could not be read; it is left in place, and \(fallback) this boot")
            await record(.error("\(name) could not be read; \(fallback)"), at: now)
        case .damaged(let reason):
            do {
                try await landed(name) { try config.keptFiles.moveAside(file, aside, config.directorySync) }
            } catch {
                await log.error("Could not keep the damaged \(name) aside: \(error)")
            }
            await log.error("\(name) was damaged (\(reason)); kept as \(aside.lastPathComponent), and \(fallback) "
                + "until it is saved again")
            await record(.error("\(name) was damaged; \(fallback)"), at: now)
        }
    }

    /// Test seam (see `keptFilesLoadedHook`).
    func setKeptFilesLoadedHook(_ hook: (@Sendable () async -> Void)?) {
        keptFilesLoadedHook = hook
    }

    /// Before this brain first saves over a newer brain's file (a downgrade), keeps it as
    /// `.newer`. The flag is cleared before any suspension, so only one save moves it.
    private func keepNewerSettings() async throws {
        guard settingsNewerOnDisk else { return }
        settingsNewerOnDisk = false
        do {
            try await keepNewer(paths.settings, as: paths.settingsNewer)
        } catch {
            settingsNewerOnDisk = true
            throw error
        }
        await settingsAsideHook?()
    }

    /// Test seam (see `settingsAsideHook`).
    func setSettingsAsideHook(_ hook: (@Sendable () async -> Void)?) {
        settingsAsideHook = hook
    }

    private func keepNewerRun() async throws {
        guard runNewerOnDisk else { return }
        runNewerOnDisk = false
        do {
            try await keepNewer(paths.run, as: paths.runNewer)
        } catch {
            runNewerOnDisk = true
            throw error
        }
    }

    private func keepNewer(_ file: URL, as kept: URL) async throws {
        let name = file.lastPathComponent
        do {
            try await landed(name) { try config.keptFiles.moveAside(file, kept, config.directorySync) }
        } catch {
            await log.error("Could not keep the newer brain's \(name) as \(kept.lastPathComponent) (\(error)); "
                + "not saving over it")
            throw error
        }
        await log.warning("The newer brain's \(name) is kept as \(kept.lastPathComponent); "
            + "this brain saves its own in its place")
    }

    // MARK: - Settings

    /// Replaces the whole settings with `new` (a value the caller built before its turn, so it
    /// can carry a stale watch-only): for setting up a known state, not for the owner's
    /// requests, which go through `updateSettings` and `setWatchOnly`. Saves, then adopts it.
    /// Refused before boot (`BrainStarting`), so the saved file is
    /// never overwritten from the in-memory defaults. A save that fails is thrown and not adopted,
    /// with one exception that keeps the brain safe: watch-only on takes effect at once anyway
    /// (`forceWatchOnlyOn`). Never the other way round.
    func saveSettings(_ new: BrainSettings) async throws {
        try await keptFilesExclusively { try await saveSettingsInOrder(new) }
    }

    private func saveSettingsInOrder(_ new: BrainSettings) async throws {
        guard keptFilesLoaded else { throw BrainStarting() }
        if case .failed(let error, _) = await persistSettings(new) { throw error }
    }

    /// The owner's settings change (`PUT /v1/settings`): `change` is applied to the settings in
    /// force at the moment of the write, never to a copy taken before a suspension, and
    /// watch-only is always kept as it is (it changes only through `setWatchOnly`). Nothing is
    /// written when nothing changes. While a run is active its location never changes or goes
    /// away (`SettingsChangeError.runActive`, ruling R24); re-saving the same one is allowed.
    /// Refused before boot (`BrainStarting`); a failed save is thrown and not adopted, as in
    /// `saveSettings`; an error `change` throws is thrown with nothing saved. Returns the settings
    /// before and after.
    func updateSettings(_ change: (BrainSettings) throws -> BrainSettings) async throws
        -> (old: BrainSettings, new: BrainSettings) {
        try await keptFilesExclusively { try await updateSettingsInOrder(change) }
    }

    private func updateSettingsInOrder(_ change: (BrainSettings) throws -> BrainSettings) async throws
        -> (old: BrainSettings, new: BrainSettings) {
        guard keptFilesLoaded else { throw BrainStarting() }
        // A newer brain's file is set aside first (that may suspend; it logs its own failure),
        // so the run check and `persistSettings`' write below happen with no suspension between.
        try await keepNewerSettings()
        let old = settings
        var new = try change(old)
        new.watchOnly = old.watchOnly
        guard new != old else { return (old, old) }
        if runRecord != nil, new.location != old.location { throw SettingsChangeError.runActive }
        if case .failed(let error, _) = await persistSettings(new) { throw error }
        return (old, new)
    }

    /// Turns watch-only on or off (the owner's logged commands).
    /// - On: always takes effect at once, before boot too (it then holds from the moment the
    ///   files are loaded). Throws only when a restart might read watch-only off.
    /// - Off: like `saveSettings`.
    ///
    /// Returns how it was kept (`WatchOnlyApplied`).
    ///
    /// The newest request always wins: on is in force in memory at once (before its turn to
    /// write), and an off that a newer request overtook while it waited writes nothing
    /// (`.superseded`). So an on is never undone by an older off, in memory or on disk.
    @discardableResult
    func setWatchOnly(_ on: Bool) async throws -> WatchOnlyApplied {
        watchOnlyRequests += 1
        let request = watchOnlyRequests
        if on, keptFilesLoaded { settings.watchOnly = true }
        return try await keptFilesExclusively { try await setWatchOnlyInOrder(on, request: request) }
    }

    private func setWatchOnlyInOrder(_ on: Bool, request: Int) async throws -> WatchOnlyApplied {
        guard keptFilesLoaded else {
            guard on else { throw BrainStarting() }
            pendingWatchOnlyOn = true
            return .whenStarted
        }
        // A newer brain's file is set aside first (that may suspend), as `updateSettings` does.
        // An on still goes on when that fails: `persistSettings` retries it, and its failed save
        // keeps watch-only on in force (`forceWatchOnlyOn`).
        do {
            try await keepNewerSettings()
        } catch {
            guard on else { throw error }
        }
        // No suspension from here to `persistSettings`' write: the request check, the copy and
        // the write happen in one go inside this turn, so no other change can land in between.
        if !on, request != watchOnlyRequests { return .superseded }
        var new = settings
        new.watchOnly = on
        guard case .failed(let error, let restart) = await persistSettings(new) else { return .saved }
        guard on else { throw error }
        switch restart {
        case .mayReadOff: throw error
        case .keepsSettings: return .saved
        case .defaults: return .notSavedRestartHasDefaults
        }
    }

    /// What a restart reads after a save that failed with watch-only on in memory.
    enum RestartRead: Sendable {
        /// The saved file may still say watch-only off.
        case mayReadOff
        /// The file on disk is watch-only already; its other settings stay.
        case keepsSettings
        /// No usable file: watch-only with the default settings.
        case defaults
    }

    private enum SettingsSave {
        case saved
        case failed(any Error, restart: RestartRead)

        var isSaved: Bool { if case .saved = self { return true }; return false }
    }

    /// The file is written and the value adopted with no suspension between them, so two saves
    /// can never leave memory and disk disagreeing. The write itself comes before the first
    /// suspension too (the boot relies on it), unless a newer brain's file is set aside first.
    private func persistSettings(_ new: BrainSettings) async -> SettingsSave {
        let report: OwnerOnlyFile.WriteReport
        do {
            try await keepNewerSettings()
            report = try config.keptFiles.write(try JSONEncoder().encode(new), paths.settings, config.directorySync)
        } catch {
            // Any save that keeps watch-only on checks the disk, whatever memory says.
            let forced = new.watchOnly
            if forced { settings.watchOnly = true }
            // The write may have landed before a failed directory flush: "may", not "not".
            await log.error("The settings may not have been saved (\(error)); "
                + (forced ? "watch-only is on now, and the rest of the change may only apply after a restart"
                          : "the change is not applied now, and may only apply after a restart"))
            await record(.error("Settings may not have been saved"), at: clock.now())
            return .failed(error, restart: forced ? await forceWatchOnlyOn() : .mayReadOff)
        }
        settings = new
        await note(report)
        return .saved
    }

    /// Watch-only is on in memory, but the save failed: makes a restart read watch-only on too.
    /// A settings.json that says watch-only off, or one that could say so later (unreadable now,
    /// or a newer brain's), is moved aside to settings.json.unsaved (a rename needs no free
    /// space): no file reads as the defaults. Returns what a restart reads.
    private func forceWatchOnlyOn() async -> RestartRead {
        switch RuntimeFiles.loadKept(BrainSettings.self, from: paths.settings, what: "a settings file") {
        case .loaded(let disk) where disk.watchOnly:
            await log.warning("Watch-only is on now; settings.json already reads as watch-only after a restart")
            return .keepsSettings
        case .missing, .damaged:
            // Both read as the defaults at the next boot: watch-only on.
            await log.warning("Watch-only is on now; settings.json reads as the default settings after a restart, "
                + "so watch-only too")
            return .defaults
        case .loaded, .newer, .unreadable:
            break
        }
        do {
            try await landed("settings.json") {
                try config.keptFiles.moveAside(paths.settings, paths.settingsUnsaved, config.directorySync)
            }
            await log.warning("Watch-only is on now; the old settings.json (which may say watch-only off) is set "
                + "aside as settings.json.unsaved, so a restart is watch-only with the default settings")
            return .defaults
        } catch {
            await log.error("Watch-only is on now, but the old settings.json could not be set aside "
                + "(\(error)): a restart may read watch-only off")
            await record(.error("Watch-only is on, but a restart may read it off"), at: clock.now())
            return .mayReadOff
        }
    }

    // MARK: - The run

    /// Saves the run, then adopts it (with no suspension between). Refused before boot, and
    /// refused when it would read back as damaged. A write whose only failure is the directory
    /// flush after it is on disk, so the run is adopted (with a warning).
    func saveRun(_ new: RunRecord) async throws {
        try await keptFilesExclusively { try await saveRunInOrder(new) }
    }

    /// Changes the run from the record in force at its turn in the write order: `change` gets the
    /// current record (nil: no run) and returns the one to save, or nil to save nothing. So a
    /// change built before a suspension can never bring back a run that ended meanwhile.
    /// Returns the record saved, or nil when nothing was saved. Throws as `saveRun`.
    @discardableResult
    func updateRun(_ change: (RunRecord?) -> RunRecord?) async throws -> RunRecord? {
        try await keptFilesExclusively {
            guard let new = change(runRecord) else { return nil }
            try await saveRunInOrder(new)
            return new
        }
    }

    private func saveRunInOrder(_ new: RunRecord) async throws {
        guard keptFilesLoaded else { throw BrainStarting() }
        if let reason = new.problem { throw RunRecordInvalid(reason: reason) }
        let report: OwnerOnlyFile.WriteReport
        do {
            try await keepNewerRun()
            report = try config.keptFiles.write(try JSONEncoder().encode(new), paths.run, config.directorySync)
        } catch BrainFileError.notFlushed(_, let code) {
            // The write landed; only the flush after it failed. The run is on disk: it is started.
            runRecord = new
            await log.warning("run.json is saved, but the data directory could not be flushed (errno \(code)); "
                + "the run may not survive a power cut")
            return
        } catch {
            await log.error("The run may not have been saved (\(error)); it is not started now")
            await record(.error("Run may not have been saved"), at: clock.now())
            throw error
        }
        runRecord = new
        await note(report)
    }

    /// Ends the run: no run.json, no run. The run is over in memory at once, so nothing keeps
    /// acting for it. When run.json cannot be removed it is renamed to run.json.ended, so a
    /// restart cannot resume the run; the removal's error is thrown either way. A removal whose
    /// only failure is the directory flush after it is a warning (`landed`).
    func endRun() async throws {
        try await keptFilesExclusively { try await endRunInOrder() }
    }

    private func endRunInOrder() async throws {
        guard keptFilesLoaded else { throw BrainStarting() }
        runRecord = nil
        do {
            try await landed("run.json") { try config.keptFiles.remove(paths.run, config.directorySync) }
        } catch {
            await log.error("Could not remove the ended run's run.json (\(error))")
            await record(.error("Ended run's file could not be removed"), at: clock.now())
            await setEndedRunAside()
            throw error
        }
    }

    private func setEndedRunAside() async {
        guard FileManager.default.fileExists(atPath: paths.run.path) else { return }
        do {
            try await landed("run.json") { try config.keptFiles.moveAside(paths.run, paths.runEnded, config.directorySync) }
            await log.warning("The ended run's file is set aside as run.json.ended; a restart has no run")
        } catch {
            await log.error("The ended run's file could not be set aside either (\(error)): "
                + "a restart may resume the run")
        }
    }
}
