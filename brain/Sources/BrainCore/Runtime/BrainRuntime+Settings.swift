import Foundation

// The owner's settings (settings.json) and the brain's run (run.json): loaded at boot, saved
// before they are adopted. Both fail safe: settings that cannot be trusted mean watch-only on,
// a run that cannot be trusted means no run (Auto off).
// - A damaged file is kept aside as `<name>.corrupt` (like signin.json, never silently replaced).
// - A newer brain's file, or one that cannot be read, is left in place; this boot uses the safe
//   defaults.
// Each is logged and recorded once per boot.
extension BrainRuntime {
    // MARK: - Boot

    /// Loads both files at boot, then applies a watch-only on that was asked for before it.
    func loadSettingsAndRun(at now: Date) async {
        let settingsLoad = RuntimeFiles.loadKept(BrainSettings.self, from: paths.settings, what: "a settings file")
        let runLoad = RuntimeFiles.loadKept(RunRecord.self, from: paths.run, what: "a run file")
        // Adopted with no suspension, so nothing can change them half-loaded.
        settings = settingsLoad.value ?? BrainSettings()
        runRecord = runLoad.value
        keptFilesLoaded = true
        let watchOnlyAsked = pendingWatchOnlyOn
        pendingWatchOnlyOn = false

        await report(settingsLoad, file: paths.settings, aside: paths.settingsAside, at: now,
                     fallback: "the brain is watch-only with the default settings")
        await report(runLoad, file: paths.run, aside: paths.runAside, at: now,
                     fallback: "there is no run, so Auto is off")
        if watchOnlyAsked, !settings.watchOnly {
            await log.info("Applying watch-only on, asked for while the brain was starting")
            _ = await turnWatchOnlyOn()
        }
    }

    private func report<Value>(_ load: KeptFileLoad<Value>, file: URL, aside: URL, at now: Date,
                               fallback: String) async {
        let name = file.lastPathComponent
        switch load {
        case .missing, .loaded:
            return
        case .newer(let version):
            await log.error("\(name) is from a newer brain (version \(version)); it is left in place, "
                + "and \(fallback) until it is saved again")
            await record(.error("\(name) is from a newer brain; \(fallback)"), at: now)
        case .unreadable:
            await log.error("\(name) could not be read; it is left in place, and \(fallback) this boot")
            await record(.error("\(name) could not be read; \(fallback)"), at: now)
        case .damaged(let reason):
            do {
                await note(try config.keptFiles.moveAside(file, aside, config.directorySync))
            } catch {
                await log.error("Could not keep the damaged \(name) aside: \(error)")
            }
            await log.error("\(name) was damaged (\(reason)); kept as \(aside.lastPathComponent), and \(fallback) "
                + "until it is saved again")
            await record(.error("\(name) was damaged; \(fallback)"), at: now)
        }
    }

    // MARK: - Settings

    /// Saves `new`, then adopts it. Refused before boot (`BrainStarting`), so the saved file is
    /// never overwritten from the in-memory defaults. A save that fails is thrown and not adopted,
    /// with one exception that keeps the brain safe: turning watch-only on takes effect at once
    /// anyway (`forceWatchOnlyOn`). Never the other way round.
    func saveSettings(_ new: BrainSettings) async throws {
        guard keptFilesLoaded else { throw BrainStarting() }
        if case .failed(let error, _) = await persistSettings(new) { throw error }
    }

    /// Turns watch-only on or off (the owner's logged commands).
    /// - On: always takes effect at once, before boot too (it is then applied right after the
    ///   files are loaded). Throws only when a restart might read watch-only off.
    /// - Off: like `saveSettings`.
    func setWatchOnly(_ on: Bool) async throws {
        guard on else {
            guard keptFilesLoaded else { throw BrainStarting() }
            var new = settings
            new.watchOnly = false
            if case .failed(let error, _) = await persistSettings(new) { throw error }
            return
        }
        guard keptFilesLoaded else {
            pendingWatchOnlyOn = true
            return
        }
        if case .failed(let error, restartIsWatchOnly: false) = await turnWatchOnlyOn() { throw error }
    }

    private func turnWatchOnlyOn() async -> SettingsSave {
        var new = settings
        new.watchOnly = true
        return await persistSettings(new, ensureWatchOnly: true)
    }

    private enum SettingsSave {
        case saved
        /// `restartIsWatchOnly`: a restart reads watch-only on whatever the file holds.
        case failed(any Error, restartIsWatchOnly: Bool)
    }

    /// The file is written and the value adopted with no suspension between them, so two saves
    /// can never leave memory and disk disagreeing. `ensureWatchOnly`: the owner asked for
    /// watch-only on, so a failed save checks the file on disk even when memory is already on.
    private func persistSettings(_ new: BrainSettings, ensureWatchOnly: Bool = false) async -> SettingsSave {
        let report: OwnerOnlyFile.WriteReport
        do {
            report = try config.keptFiles.write(try JSONEncoder().encode(new), paths.settings, config.directorySync)
        } catch {
            let forced = new.watchOnly && (ensureWatchOnly || !settings.watchOnly)
            if forced { settings.watchOnly = true }
            // The write may have landed before a failed directory flush: "may", not "not".
            await log.error("The settings may not have been saved (\(error)); the change is not applied now, "
                + "and may only apply after a restart")
            await record(.error("Settings may not have been saved"), at: clock.now())
            let restartIsWatchOnly = forced ? await forceWatchOnlyOn() : false
            return .failed(error, restartIsWatchOnly: restartIsWatchOnly)
        }
        settings = new
        await note(report)
        return .saved
    }

    /// Watch-only is on in memory, but the save failed: makes a restart read watch-only on too.
    /// When the file on disk still says watch-only off, it is moved aside to
    /// settings.json.unsaved (a rename needs no free space): no file reads as the defaults.
    /// Returns whether a restart is watch-only.
    private func forceWatchOnlyOn() async -> Bool {
        switch RuntimeFiles.loadKept(BrainSettings.self, from: paths.settings, what: "a settings file") {
        case .loaded(let disk) where disk.watchOnly:
            await log.warning("Watch-only is on now; settings.json already reads as watch-only after a restart")
            return true
        case .loaded:
            break
        case .missing, .newer, .unreadable, .damaged:
            // Each reads as the defaults at the next boot: watch-only on.
            await log.warning("Watch-only is on now; settings.json reads as the default settings after a restart, "
                + "so watch-only too")
            return true
        }
        do {
            await note(try config.keptFiles.moveAside(paths.settings, paths.settingsUnsaved, config.directorySync))
            await log.warning("Watch-only is on now; the old settings.json said watch-only off and is set aside as "
                + "settings.json.unsaved, so a restart is watch-only with the default settings")
            return true
        } catch {
            await log.error("Watch-only is on now, but the old settings.json (watch-only off) could not be set aside "
                + "(\(error)): a restart may read watch-only off")
            await record(.error("Watch-only is on, but a restart may read it off"), at: clock.now())
            return false
        }
    }

    // MARK: - The run

    /// Saves the run, then adopts it (with no suspension between). Refused before boot, and
    /// refused when it would read back as damaged.
    func saveRun(_ new: RunRecord) async throws {
        guard keptFilesLoaded else { throw BrainStarting() }
        if let reason = new.problem { throw RunRecordInvalid(reason: reason) }
        let report: OwnerOnlyFile.WriteReport
        do {
            report = try config.keptFiles.write(try JSONEncoder().encode(new), paths.run, config.directorySync)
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
    /// restart cannot resume the run; the removal's error is thrown either way.
    func endRun() async throws {
        guard keptFilesLoaded else { throw BrainStarting() }
        runRecord = nil
        do {
            await note(try config.keptFiles.remove(paths.run, config.directorySync))
        } catch {
            await log.error("Could not remove the ended run's run.json (\(error))")
            await record(.error("Ended run's file could not be removed"), at: clock.now())
            await setEndedRunAside()
            throw error
        }
    }

    private func setEndedRunAside() async {
        // A failed directory flush after the removal leaves no file to move.
        guard FileManager.default.fileExists(atPath: paths.run.path) else { return }
        do {
            await note(try config.keptFiles.moveAside(paths.run, paths.runEnded, config.directorySync))
            await log.warning("The ended run's file is set aside as run.json.ended; a restart has no run")
        } catch {
            await log.error("The ended run's file could not be set aside either (\(error)): "
                + "a restart may resume the run")
        }
    }
}
