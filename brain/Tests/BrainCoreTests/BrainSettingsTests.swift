import Foundation
#if canImport(Glibc)
import Glibc
#endif
import HearthCore
import HummingbirdTesting
import Testing
@testable import BrainCore

/// The brain's settings (`/data/settings.json`) and its run (`/data/run.json`): fail-safe
/// defaults, a round-trip through a restart, and damaged files that never fail open.
@Suite struct BrainSettingsTests {
    static let location = CpLocation(
        name: "MG1", address: "1 Main St", deviceIds: [13_104_611, 16_235_001],
        bounds: CpBounds(swLat: 37.0, swLon: -122.1, neLat: 37.1, neLon: -122.0),
        city: "Sunnyvale", state: "CA", label: "Work")

    static let run = CpRun(armed: true, snoozeUsed: true, startedAt: 1_792_372_000_000, failedReason: "a|b")

    // MARK: - Defaults

    @Test func defaultsAreWatchOnlyWithNoLocationAndTheIOSAcceptMode() {
        let settings = BrainSettings()
        #expect(settings.watchOnly)
        #expect(settings.location == nil)
        #expect(settings.acceptMode == .rightAway)
        #expect(settings.acceptMode == CpAcceptMode.iosDefault)
        #expect(settings.alerts.cpPrefs == CpAlertPrefs())
    }

    @Test func alertPrefsMapBothWays() {
        let prefs = CpAlertPrefs(offer: false, accepted: true, snoozed: false, second: true, move: false)
        #expect(BrainAlertPrefs(prefs).cpPrefs == prefs)
        #expect(BrainAlertPrefs() == BrainAlertPrefs(CpAlertPrefs()))
    }

    /// Keys a file does not have (an older brain wrote it) read as the safe defaults.
    @Test func missingKeysReadAsTheDefaults() throws {
        let settings = try JSONDecoder().decode(BrainSettings.self, from: Data(#"{"version":1}"#.utf8))
        #expect(settings == BrainSettings())
        let alerts = try JSONDecoder().decode(BrainAlertPrefs.self, from: Data(#"{"offer":false}"#.utf8))
        #expect(alerts.cpPrefs == CpAlertPrefs(offer: false))
    }

    /// An accept mode this build does not know reads as the iOS default (HearthCore's rule).
    @Test func unknownAcceptModeReadsAsTheDefault() throws {
        let json = #"{"version":1,"watchOnly":true,"acceptMode":"someday"}"#
        #expect(try JSONDecoder().decode(BrainSettings.self, from: Data(json.utf8)).acceptMode == .rightAway)
    }

    // MARK: - Round-trips

    @Test func settingsSurviveARestart() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        var changed = BrainSettings()
        changed.watchOnly = false
        changed.location = Self.location
        changed.acceptMode = .lastTwoMinutes
        changed.alerts = BrainAlertPrefs(CpAlertPrefs(offer: false, move: false))

        try await h.runtime.saveSettings(changed)
        #expect(await h.runtime.settings == changed)
        #expect(try permissions(of: h.file("settings.json").path) == 0o600)

        let after = try await h.restarted()
        #expect(await after.runtime.settings == BrainSettings(), "nothing is loaded before boot")
        await after.runtime.tick()
        #expect(await after.runtime.settings == changed)
        #expect(!after.logs.lines.contains { $0.contains("settings.json") && $0.contains("damaged") })
    }

    @Test func noSettingsFileIsAFirstBootWithTheDefaults() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.settings == BrainSettings())
        #expect(!FileManager.default.fileExists(atPath: h.file("settings.json").path), "defaults are not written")
        #expect(try h.events(kind: "error").isEmpty)
    }

    @Test func runSurvivesARestartAndEndsCleanly() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let record = RunRecord(run: Self.run, startedAt: t0, source: "dashboard", device: "dashboard")
        #expect(record.run == Self.run)

        try await h.runtime.saveRun(record)
        #expect(try permissions(of: h.file("run.json").path) == 0o600)
        // No reading yet: the first one judges a restored run (Task 5 ends one ChargePoint does not show).
        h.stub.setDefault(.userStatus, .offline(.notConnectedToInternet))
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.runRecord == record)
        #expect(await after.runtime.runRecord?.run == Self.run)

        try await after.runtime.endRun()
        #expect(await after.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
        let again = try await after.restarted()
        await again.runtime.tick()
        #expect(await again.runtime.runRecord == nil)
    }

    @Test func aRunWithAnUnknownSourceIsRefused() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let record = RunRecord(run: Self.run, startedAt: t0, source: "toaster", device: nil)
        await #expect(throws: RunRecordInvalid(reason: "unknown source")) { try await h.runtime.saveRun(record) }
        #expect(await h.runtime.runRecord == nil)
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
    }

    // MARK: - Damaged files fail safe

    /// Each of these is a damaged settings file. Several say `"watchOnly":false`: a file that is
    /// not wholly valid is never half-trusted.
    static let damagedSettings = [
        "{not json",
        "[]",
        "",
        #"{"watchOnly":false}"#,
        #"{"version":0,"watchOnly":false}"#,
        #"{"version":1,"watchOnly":"no"}"#,
        #"{"version":1,"watchOnly":false,"location":{"name":"MG1"}}"#,
        #"{"version":1,"watchOnly":false,"acceptMode":7}"#,
        #"{"version":1,"watchOnly":false,"alerts":{"offer":"yes"}}"#,
    ]

    @Test(arguments: damagedSettings)
    func damagedSettingsMeanWatchOnlyLoggedOnce(contents: String) async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        try Data(contents.utf8).write(to: h.file("settings.json"))

        await h.runFor(30 * 60)
        #expect(await h.runtime.settings == BrainSettings())
        #expect(await h.runtime.settings.watchOnly, "a damaged file never fails open")
        #expect(await h.runtime.snapshot().settings.watchOnly)
        #expect(h.logs.lines.filter { $0.contains("settings.json was damaged") }.count == 1, "logged once")
        #expect(try h.events(kind: "error").filter { $0.contains("settings.json was damaged") }.count == 1)
        #expect(FileManager.default.fileExists(atPath: h.file("settings.json.corrupt").path))
        #expect(!h.logs.lines.joined().contains("1 Main St"), "the log names no contents")

        // The next boot finds no file, so it reads the defaults again without a second report.
        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.settings.watchOnly)
        #expect(!after.logs.lines.contains { $0.contains("settings.json was damaged") })
    }

    static let damagedRuns = [
        "{not json",
        #"{"version":1}"#,
        #"{"version":0,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"dashboard"}"#,
        #"{"version":1,"runWire":"","startedAt":0,"source":"dashboard"}"#,
        #"{"version":1,"runWire":"1|0|0","startedAt":0,"source":"dashboard"}"#,
        #"{"version":1,"runWire":"yes|0|0|5|0|||","startedAt":0,"source":"dashboard"}"#,
        #"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"toaster"}"#,
        #"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"auto","device":""}"#,
    ]

    @Test(arguments: damagedRuns)
    func damagedRunMeansNoRunLoggedOnce(contents: String) async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        try Data(contents.utf8).write(to: h.file("run.json"))

        await h.runFor(30 * 60)
        #expect(await h.runtime.runRecord == nil, "a damaged run is no run: Auto is off")
        #expect(await h.runtime.snapshot().run.active == false)
        #expect(h.logs.lines.filter { $0.contains("run.json was damaged") }.count == 1, "logged once")
        #expect(try h.events(kind: "error").filter { $0.contains("run.json was damaged") }.count == 1)
        #expect(FileManager.default.fileExists(atPath: h.file("run.json.corrupt").path))

        let after = try await h.restarted()
        await after.runtime.tick()
        #expect(await after.runtime.runRecord == nil)
        #expect(!after.logs.lines.contains { $0.contains("run.json was damaged") })
    }

    /// The damage reason names what is wrong, never what the file holds.
    @Test func damageReasonsNameNoContents() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("kept.json")
        let cases: [(String, String)] = [
            (#"{"version":0,"watchOnly":false}"#, "unknown version 0"),
            (#"{"version":1,"watchOnly":"secret-ish"}"#, "not a settings file"),
        ]
        for (json, reason) in cases {
            try Data(json.utf8).write(to: file)
            #expect(RuntimeFiles.loadKept(BrainSettings.self, from: file, what: "a settings file")
                == .damaged(reason: reason))
        }
        try Data(#"{"version":99,"watchOnly":false}"#.utf8).write(to: file)
        #expect(RuntimeFiles.loadKept(BrainSettings.self, from: file, what: "a settings file") == .newer(version: 99))
        try Data(#"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"toaster"}"#.utf8).write(to: file)
        #expect(RuntimeFiles.loadKept(RunRecord.self, from: file, what: "a run file")
            == .damaged(reason: "unknown source"))
        try FileManager.default.removeItem(at: file)
        #expect(RuntimeFiles.loadKept(RunRecord.self, from: file, what: "a run file") == .missing)
    }

    @Test func validRunFileLoads() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        let json = #"{"version":1,"runWire":"1|0|0|5|0|||","startedAt":0,"source":"auto"}"#
        try Data(json.utf8).write(to: h.file("run.json"))
        // No reading yet: the first one judges a restored run (Task 5 ends one ChargePoint does not show).
        h.stub.setDefault(.userStatus, .offline(.notConnectedToInternet))
        await h.runtime.tick()
        let record = try #require(await h.runtime.runRecord)
        #expect(record.run == CpRun(armed: true, startedAt: 5))
        #expect(record.source == "auto" && record.device == nil)
    }

    // MARK: - A failed save

    /// A save that cannot be written: turning watch-only on still takes effect (safe), turning
    /// it off does not (it would act on a setting that a restart forgets).
    @Test func aFailedSaveNeverTurnsWatchOnlyOff() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        var off = BrainSettings()
        off.watchOnly = false
        try await h.runtime.saveSettings(off)
        // A directory where the file goes: the rename over it fails.
        try FileManager.default.removeItem(at: h.file("settings.json"))
        try FileManager.default.createDirectory(at: h.file("settings.json"), withIntermediateDirectories: false)

        var on = off
        on.watchOnly = true
        await #expect(throws: BrainFileError.self) { try await h.runtime.saveSettings(on) }
        #expect(await h.runtime.settings.watchOnly, "watch-only on applies even when it cannot be saved")
        // The unreadable thing in its place was set aside (a restart could not trust it); block again.
        #expect(FileManager.default.fileExists(atPath: h.file("settings.json.unsaved").path))
        try FileManager.default.createDirectory(at: h.file("settings.json"), withIntermediateDirectories: false)

        var offAgain = on
        offAgain.watchOnly = false
        offAgain.acceptMode = .lastTwoMinutes
        await #expect(throws: BrainFileError.self) { try await h.runtime.saveSettings(offAgain) }
        #expect(await h.runtime.settings == on, "an unsaved change is not adopted")
        let failure = try #require(h.logs.lines.first { $0.contains("may not have been saved") })
        #expect(failure.contains("may only apply after a restart"))
    }

    // MARK: - The snapshot

    /// The keys the settings and the run add (ruling R17: extra keys, every one explicit).
    @Test func snapshotHasTheSettingsAndRunKeysWithExplicitNulls() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        await h.runtime.runtime.tick()

        let json = try await snapshotJSON(h)
        #expect(json["watchOnly"] as? Bool == true)
        #expect(json["location"] is NSNull)
        #expect(json["acceptMode"] as? String == "rightAway")
        let run = try #require(json["run"] as? [String: Any])
        #expect(Set(run.keys) == DashboardSnapshot.runKeys)
        #expect(run["active"] as? Bool == false)
        #expect(run["auto"] as? Bool == false)
        for key in ["startedAt", "source", "state", "deadline"] {
            #expect(run[key] is NSNull, "run.\(key) is an explicit null with no run")
        }
        #expect(json["runDevice"] is NSNull)
    }

    @Test func snapshotShowsTheSavedSettingsAndTheRun() async throws {
        let h = try await APIHarness.make()
        defer { h.cleanup() }
        h.runtime.stub.setDefault(.userStatus, .http(200, body: StubBodies.acceptPending))
        await h.runtime.runtime.tick()
        var settings = BrainSettings()
        settings.watchOnly = false
        settings.location = Self.location
        settings.acceptMode = .lastTwoMinutes
        try await h.runtime.runtime.saveSettings(settings)
        try await h.runtime.runtime.saveRun(
            RunRecord(run: Self.run, startedAt: t0, source: "dashboard", device: "dashboard"))

        let json = try await snapshotJSON(h)
        #expect(json["watchOnly"] as? Bool == false)
        #expect(json["acceptMode"] as? String == "lastTwoMinutes")
        let location = try #require(json["location"] as? [String: Any])
        #expect(Set(location.keys) == DashboardSnapshot.locationKeys)
        #expect(location["name"] as? String == "Work")
        #expect(location["address"] as? String == "1 Main St, Sunnyvale, CA")
        #expect(location["chargers"] as? Int == 2)
        let run = try #require(json["run"] as? [String: Any])
        #expect(run["active"] as? Bool == true)
        #expect(run["auto"] as? Bool == true)
        #expect(run["startedAt"] as? String == "2026-12-08T09:00:00-08:00")
        #expect(run["source"] as? String == "dashboard")
        #expect(run["state"] as? String == "ACCEPT_PENDING")
        // The offer's start (1792372024) plus its 1200 s, in the HA zone.
        let deadline = BrainJSON.format(Date(timeIntervalSince1970: 1_792_373_224),
                                        calendar: BrainJSON.calendar(in: losAngeles))
        #expect(run["deadline"] as? String == deadline)
        #expect(json["runDevice"] as? String == "dashboard")
        // The dashboard's own decode still reads it.
        let body = try JSONSerialization.data(withJSONObject: json)
        #expect(try dashboardDecoder().decode(DashboardSnapshot.self, from: body).watchOnly == false)
    }

    private func snapshotJSON(_ h: APIHarness) async throws -> [String: Any] {
        let text = try await h.test { client in
            try await client.execute(uri: "/v1/snapshot", method: .get, headers: authorized()) { response in
                #expect(response.status == .ok)
                return response.text
            }
        }
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    // MARK: - Backups

    /// settings.json and run.json are kept in HA backups: config.yaml's `backup_exclude` must
    /// not match them (nor signin.json / device.json, kept since phase 1).
    @Test func settingsAndRunAreKeptInBackups() throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ha/hearth_brain/config.yaml")
        let patterns = try backupExcludes(String(contentsOf: config, encoding: .utf8))
        #expect(patterns.contains("credentials.json"), "the list was read")
        for kept in ["settings.json", "run.json", "signin.json", "device.json"] {
            #expect(!patterns.contains { fnmatch($0, kept, 0) == 0 }, "\(kept) must stay in backups")
        }
        #expect(patterns.contains { fnmatch($0, "session.json", 0) == 0 }, "the matcher works")
    }

    /// The phones' push tokens and the owner's APNs key never sit in a backup (Phase 3b), nor do
    /// their write temporaries.
    @Test func pushSecretsAreKeptOutOfBackups() throws {
        let config = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ha/hearth_brain/config.yaml")
        let patterns = try backupExcludes(String(contentsOf: config, encoding: .utf8))
        for secret in ["push-tokens.json", "apns-key.json"] {
            for name in [secret, "\(secret)\(OwnerOnlyFile.temporaryMarker)\(UUID().uuidString)"] {
                #expect(patterns.contains { fnmatch($0, name, 0) == 0 }, "\(name) must be kept out of backups")
            }
        }
    }

    /// The quoted items under `backup_exclude:`.
    private func backupExcludes(_ yaml: String) throws -> [String] {
        let lines = yaml.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = try #require(lines.firstIndex(of: "backup_exclude:"))
        return lines[(start + 1)...].prefix { $0.hasPrefix("  - ") }.map {
            $0.dropFirst(4).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }
    }
}
