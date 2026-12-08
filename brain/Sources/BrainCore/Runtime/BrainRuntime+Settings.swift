import Foundation

// The owner's settings (settings.json) and the brain's run (run.json): loaded at boot, saved
// before they are adopted. Both fail safe: a damaged settings file means watch-only on, a damaged
// run file means no run (Auto off). Like signin.json, a damaged file is never silently replaced:
// it is kept aside as `<name>.corrupt`, logged and recorded once.
extension BrainRuntime {
    /// Loads both files at boot.
    func loadSettingsAndRun(at now: Date) async {
        switch RuntimeFiles.loadKept(BrainSettings.self, from: paths.settings, what: "a settings file") {
        case .missing:
            settings = BrainSettings()
        case .loaded(let loaded):
            settings = loaded
        case .damaged(let reason):
            settings = BrainSettings()
            await keepAside(paths.settings, as: paths.settingsAside, at: now,
                            log: "The settings file was damaged (\(reason)); kept as settings.json.corrupt. "
                                + "The brain is watch-only with the default settings until they are saved again",
                            event: "Settings were damaged; the brain is watch-only with the defaults")
        }
        switch RuntimeFiles.loadKept(RunRecord.self, from: paths.run, what: "a run file") {
        case .missing:
            runRecord = nil
        case .loaded(let loaded):
            runRecord = loaded
        case .damaged(let reason):
            runRecord = nil
            await keepAside(paths.run, as: paths.runAside, at: now,
                            log: "The run file was damaged (\(reason)); kept as run.json.corrupt. "
                                + "There is no run, so Auto is off",
                            event: "Run was damaged; there is no run and Auto is off")
        }
    }

    /// Saves `new`, then adopts it. A save that fails is thrown and not adopted, with one
    /// exception that keeps the brain safe: turning watch-only on takes effect at once anyway.
    /// (Never the other way round: watch-only off that a restart would forget is not acted on.)
    /// The file is written and the value adopted with no suspension between them, so two saves
    /// can never leave memory and disk disagreeing.
    func saveSettings(_ new: BrainSettings) async throws {
        let report: OwnerOnlyFile.WriteReport
        do {
            report = try RuntimeFiles.save(kept: new, to: paths.settings, directorySync: config.directorySync)
        } catch {
            let forcedOn = new.watchOnly && !settings.watchOnly
            if forcedOn { settings.watchOnly = true }
            await log.error("Could not save the settings: \(error)")
            await record(.error("Settings could not be saved"), at: clock.now())
            if forcedOn {
                await log.warning("Watch-only is on now, but not saved: after a restart the brain reads "
                    + "the last saved settings")
            }
            throw error
        }
        settings = new
        await note(report)
    }

    /// Saves the run, then adopts it (with no suspension between). A run that would read back as
    /// damaged is refused.
    func saveRun(_ new: RunRecord) async throws {
        if let reason = new.problem { throw RunRecordInvalid(reason: reason) }
        let report: OwnerOnlyFile.WriteReport
        do {
            report = try RuntimeFiles.save(kept: new, to: paths.run, directorySync: config.directorySync)
        } catch {
            await log.error("Could not save the run: \(error)")
            await record(.error("Run could not be saved"), at: clock.now())
            throw error
        }
        runRecord = new
        await note(report)
    }

    /// Ends the run: no run.json, no run. The run is over in memory even when the file cannot
    /// be removed (thrown), so nothing keeps acting for it.
    func endRun() async throws {
        runRecord = nil
        do {
            try OwnerOnlyFile.remove(paths.run)
        } catch {
            await log.error("Could not remove the ended run's file: \(error)")
            await record(.error("Ended run could not be removed"), at: clock.now())
            throw error
        }
    }

    private func keepAside(_ url: URL, as aside: URL, at now: Date, log line: String, event: String) async {
        do {
            try OwnerOnlyFile.moveAside(url, to: aside)
        } catch {
            await log.error("Could not keep the damaged \(url.lastPathComponent) aside: \(error)")
        }
        await log.error(line)
        await record(.error(event), at: now)
    }
}
