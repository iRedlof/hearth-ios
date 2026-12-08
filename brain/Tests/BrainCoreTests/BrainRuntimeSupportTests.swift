import Foundation
import Testing
@testable import BrainCore

/// The runtime's small parts: the log seam, the NTP rule, the 03:00 time and owner-only files.
@Suite struct BrainRuntimeSupportTests {
    @Test func logLinesAreRedacted() async throws {
        let secrets = SecretRegistry()
        await secrets.add(credentials: [StubAccount.password])
        let capture = LogCapture()
        let log = BrainLog(secrets: secrets, clock: ManualClock(t0), sink: capture.sink)

        await log.warning("retry with \(StubAccount.password) for \(StubAccount.email), Cookie: coulomb_sess=abc123def456")

        let line = try #require(capture.lines.only)
        #expect(line.hasPrefix("2026-12-08T17:00:00Z [WARN] retry with "))
        #expect(!line.contains(StubAccount.password))
        #expect(!line.contains(StubAccount.email))
        #expect(!line.contains("abc123def456"))
    }

    @Test func clockSyncRule() {
        let before = ClockSyncPolicy.saneFloor - 1
        let after = ClockSyncPolicy.saneFloor + 1
        // systemd-timesyncd's marker wins.
        #expect(SystemClockSync.decide(markerExists: true, kernelMaxError: -1, now: before) == .timesyncMarker)
        // The kernel's answer, as `timedatectl show -p NTPSynchronized` reads it.
        #expect(SystemClockSync.decide(markerExists: false, kernelMaxError: 250_000, now: before) == .kernel)
        #expect(SystemClockSync.decide(markerExists: false, kernelMaxError: 16_000_000, now: after) == nil)
        // Only when the kernel cannot be asked: the sane-clock floor.
        #expect(SystemClockSync.decide(markerExists: false, kernelMaxError: -1, now: after) == .saneFloor)
        #expect(SystemClockSync.decide(markerExists: false, kernelMaxError: -1, now: before) == nil)
    }

    @Test func pinnedSecretsAreNeverEvicted() async {
        let registry = SecretRegistry()
        await registry.add(credentials: ["credential-secret"])
        await registry.pin(["pinned-session-a", "pinned-session-b"])
        for n in 0..<200 { await registry.add(session: "rolled-\(n)") }

        var all = await registry.all()
        #expect(all.contains("credential-secret"))
        #expect(all.contains("pinned-session-a") && all.contains("pinned-session-b"))
        #expect(all.contains("rolled-199") && !all.contains("rolled-0"))

        // A new pin moves the old values into the recent window, so they are not dropped at once.
        await registry.pin(["pinned-session-c"])
        all = await registry.all()
        #expect(all.contains("pinned-session-a") && all.contains("pinned-session-c"))
    }

    @Test func pruneTimeIsThreeOClockLocal() {
        let days = LocalDays(timeZone: losAngeles)
        #expect(days.next(hour: 3, after: when("2026-12-08T09:00:00-08:00")) == when("2026-12-09T03:00:00-08:00"))
        #expect(days.next(hour: 3, after: when("2026-12-09T02:59:59-08:00")) == when("2026-12-09T03:00:00-08:00"))
        #expect(days.next(hour: 3, after: when("2026-12-09T03:00:00-08:00")) == when("2026-12-10T03:00:00-08:00"))
        // Spring forward (02:00 → 03:00) and fall back (02:00 → 01:00) keep 03:00 local.
        #expect(days.next(hour: 3, after: when("2026-03-08T01:30:00-08:00")) == when("2026-03-08T03:00:00-07:00"))
        #expect(days.next(hour: 3, after: when("2026-11-01T00:30:00-07:00")) == when("2026-11-01T03:00:00-08:00"))
    }

    @Test func ownerOnlyFileIsReplacedWhole() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-file-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")

        try OwnerOnlyFile.write(Data("first".utf8), to: url)
        try OwnerOnlyFile.write(Data("second".utf8), to: url)

        #expect(try OwnerOnlyFile.read(url) == Data("second".utf8))
        #expect(try permissions(of: url.path) == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["state.json"])
        // A looser file (an older version, or by hand) is tightened on read.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        _ = try OwnerOnlyFile.read(url)
        #expect(try permissions(of: url.path) == 0o600)
    }

    /// Some filesystems refuse fsync on a directory (EINVAL, ENOTSUP): the file is written and
    /// that is reported, not thrown. Any other error stays fatal.
    @Test(arguments: [EINVAL, ENOTSUP])
    func directorySyncRefusalIsNotFatal(code: Int32) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-dsync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")

        let report = try OwnerOnlyFile.write(Data("kept".utf8), to: url, directorySync: { _ in code })

        #expect(report.directorySyncSkipped == code)
        #expect(try OwnerOnlyFile.read(url) == Data("kept".utf8))
    }

    @Test func directorySyncFailureIsFatal() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-dsync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")

        #expect(throws: BrainFileError.self) {
            try OwnerOnlyFile.write(Data("x".utf8), to: url, directorySync: { _ in EIO })
        }
        #expect(try OwnerOnlyFile.write(Data("y".utf8), to: url).directorySyncSkipped == nil)
    }

    @Test func deviceIdentityIsMadeOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brain-device-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("device.json")

        let first = try DeviceIdentity.loadOrCreate(path: url, now: t0)
        let again = try DeviceIdentity.loadOrCreate(path: url, now: t0 + 86_400)

        #expect(first == again)
        #expect(UUID(uuidString: first.udid) != nil)
        #expect(try permissions(of: url.path) == 0o600)
        try Data("{".utf8).write(to: url)
        #expect(throws: BrainFileError.self) { try DeviceIdentity.loadOrCreate(path: url) }
    }
}
