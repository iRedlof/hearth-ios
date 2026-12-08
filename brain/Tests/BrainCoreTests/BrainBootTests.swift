import Foundation
import Testing
@testable import BrainCore

/// What the executable reads at start-up: the add-on options, the shared secret and the log level.
@Suite struct BrainBootTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-boot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func loadOptions(_ json: String?, env: [String: String] = [:]) throws -> (BrainOptions, [String]) {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("options.json")
        if let json { try Data(json.utf8).write(to: file) }
        let loaded = BrainOptions.load(from: file, environment: env)
        return (loaded.options, loaded.warnings)
    }

    @Test func optionsAreReadFromTheAddOnFile() throws {
        let (options, warnings) = try loadOptions(#"{"time_zone":"America/Los_Angeles","retention_days":30,"log_level":"warning"}"#)
        #expect(options == BrainOptions(timeZone: losAngeles, retentionDays: 30, logLevel: .warning))
        #expect(warnings.isEmpty)
    }

    @Test func badOptionsFallBackToSafeDefaults() throws {
        let (options, warnings) = try loadOptions(#"{"time_zone":"Mars/Olympus","retention_days":0,"log_level":"loud"}"#,
                                              env: ["TZ": "Europe/Berlin"])
        #expect(options.timeZone.identifier == "Europe/Berlin", "the Supervisor's TZ is the fallback")
        #expect(options.retentionDays == ReadPolicy.defaultRetentionDays)
        #expect(options.logLevel == .info)
        #expect(warnings.count == 3)

        let (wrongTypes, typeWarnings) = try loadOptions(#"{"time_zone":7,"retention_days":"90","log_level":null}"#)
        #expect(wrongTypes == .defaults(environment: [:]))
        #expect(typeWarnings.count == 3)
        #expect(try loadOptions(#"{"retention_days":99999}"#).0.retentionDays == ReadPolicy.defaultRetentionDays)
        #expect(try loadOptions(#"{"retention_days":3650}"#).0.retentionDays == 3650)
    }

    @Test func missingOrDamagedOptionsUseDefaults() throws {
        for json in [nil, "not json", "[1,2]"] {
            let (options, warnings) = try loadOptions(json)
            #expect(options == .defaults(environment: [:]))
            #expect(options.timeZone.identifier == "GMT" || options.timeZone.identifier == "UTC")
            #expect(warnings.count == 1)
        }
        #expect(try loadOptions("{}").1.isEmpty, "absent options are simply the defaults")
    }

    @Test func secretIsCreatedOnceOwnerOnlyAndReused() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secret")

        let first = try BrainSecret.loadOrCreate(at: file)
        #expect(first.origin == .created)
        #expect(first.value.count == 64)
        #expect(first.value.allSatisfy { "0123456789abcdef".contains($0) })
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)

        let again = try BrainSecret.loadOrCreate(at: file)
        #expect(again == BrainSecret(value: first.value, origin: .reused))
        #expect(try BrainSecret.loadOrCreate(at: dir.appendingPathComponent("other")).value != first.value)
    }

    @Test func damagedSecretIsReplaced() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secret")
        try Data("short".utf8).write(to: file)

        let replaced = try BrainSecret.loadOrCreate(at: file)
        #expect(replaced.origin == .replacedDamaged)
        #expect(replaced.value.count == 64)
        #expect(try BrainSecret.loadOrCreate(at: file).value == replaced.value)
    }

    @Test func logLevelDropsQuieterLines() async {
        let capture = LogCapture()
        let log = BrainLog(secrets: SecretRegistry(), clock: ManualClock(t0), sink: capture.sink, minimumLevel: .warning)
        await log.debug("debug line")
        await log.info("info line")
        await log.warning("warning line")
        await log.error("error line")
        #expect(capture.lines.count == 2)
        #expect(capture.lines.first?.contains("[WARN] warning line") == true)
    }
}
