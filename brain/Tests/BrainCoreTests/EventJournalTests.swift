import Foundation
import Testing
@testable import BrainCore

/// The account's event journal on its own: one JSON line per event, a file per local day, 14 days
/// kept, owner-only, scrubbed, and read back from a time on.
@Suite struct EventJournalTests {
    struct Fixture {
        let root: URL
        let directory: URL
        let secrets = SecretRegistry()
        let journal: EventJournal

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            directory = root.appendingPathComponent(JournalPolicy.directoryName)
            journal = EventJournal(directory: directory, timeZone: losAngeles, secrets: secrets)
        }

        func files() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        }

        func text(_ day: String) throws -> String {
            try String(contentsOf: directory.appendingPathComponent("events-\(day).jsonl"), encoding: .utf8)
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    static func error(_ note: String, at t: Date) -> JournalEntry {
        JournalEntry(t: t, kind: .error).with { $0.note = note }
    }

    @Test func oneOwnerOnlyLinePerEventInLogOrder() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for n in 1...5 { f.journal.log(Self.error("line \(n)", at: t0 + Double(n))) }
        await f.journal.flush()

        // t0 is 2026-12-08 09:00 in Los Angeles.
        #expect(try f.files() == ["events-2026-12-08.jsonl"])
        let lines = try f.text("2026-12-08").split(separator: "\n")
        #expect(lines.count == 5)
        let first = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        #expect(first?["kind"] as? String == "error")
        #expect(first?["note"] as? String == "line 1")
        #expect(first?["t"] as? String == "2026-12-08T17:00:01.000Z", "UTC, milliseconds")
        #expect(first?["seq"] as? Int == 1)
        #expect(first?["host"] == nil, "a field that does not apply is left out")
        let read = await f.journal.entries(since: t0, limit: 100).entries
        #expect(read.map(\.note) == (1...5).map { "line \($0)" })
        #expect(read.map(\.seq) == Array(1...5))

        let attributes = try FileManager.default.attributesOfItem(atPath: f.directory.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
        let file = f.directory.appendingPathComponent("events-2026-12-08.jsonl").path
        #expect((try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int) == 0o600)
    }

    @Test func aFileForEachLocalDayAndAReadSpansThem() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        // 23:59:30 and 00:00:30 local (PST is UTC-8), around midnight of 2026-12-08.
        let lateDay = t0 + 15 * 3600 - 30
        f.journal.log(Self.error("before midnight", at: lateDay))
        f.journal.log(Self.error("after midnight", at: lateDay + 60))
        await f.journal.flush()

        #expect(try f.files() == ["events-2026-12-08.jsonl", "events-2026-12-09.jsonl"])
        let read = await f.journal.entries(since: lateDay, limit: 10)
        #expect(read.entries.map(\.note) == ["before midnight", "after midnight"])
        #expect(read.next == nil)
        #expect(await f.journal.entries(onDayOf: lateDay + 60).map(\.note) == ["after midnight"])
    }

    @Test func aLineStampedBeforeTheOpenDayIsKeptInTheOpenFile() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let midnight = t0 + 15 * 3600
        f.journal.log(Self.error("after midnight", at: midnight + 1))
        // A call that began a moment before midnight is logged when it ends, after it.
        f.journal.log(Self.error("began before midnight", at: midnight - 1))
        await f.journal.flush()

        #expect(try f.files() == ["events-2026-12-09.jsonl"])
        let read = await f.journal.entries(since: midnight - 60, limit: 10).entries
        #expect(read.map(\.note) == ["after midnight", "began before midnight"])
    }

    @Test func fourteenDaysAreKept() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for day in 0..<20 { f.journal.log(Self.error("day \(day)", at: t0 + Double(day) * 86_400)) }
        await f.journal.flush()

        let files = try f.files()
        #expect(files.count == JournalPolicy.retentionDays)
        #expect(files.first == "events-2026-12-14.jsonl", "today (12-27) and the 13 days before it")
        #expect(files.last == "events-2026-12-27.jsonl")
    }

    @Test func theDailyPruneRemovesOldDaysWithNoNewLine() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        f.journal.log(Self.error("old", at: t0))
        await f.journal.flush()
        await f.journal.prune(at: t0 + 13 * 86_400)
        #expect(try f.files().count == 1, "13 days later the day is still kept")
        await f.journal.prune(at: t0 + 14 * 86_400)
        #expect(try f.files().isEmpty)
    }

    @Test func pagesFromATimeWithALimit() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        for n in 0..<10 { f.journal.log(Self.error("n\(n)", at: t0 + Double(n) * 60)) }

        let page = await f.journal.entries(since: t0 + 120, limit: 3)
        #expect(page.entries.map(\.note) == ["n2", "n3", "n4"])
        #expect(page.next == t0 + 300, "the time of the first line not returned")
        let rest = await f.journal.entries(since: try #require(page.next), limit: 100)
        #expect(rest.entries.map(\.note) == ["n5", "n6", "n7", "n8", "n9"])
        #expect(rest.next == nil)
    }

    @Test func aDamagedLineIsSkipped() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        f.journal.log(Self.error("kept", at: t0))
        await f.journal.flush()
        let url = f.directory.appendingPathComponent("events-2026-12-08.jsonl")
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"t":"2026-12-08T17:00:02.000Z","kind":"err"#.utf8))
        try handle.close()

        #expect(await f.journal.entries(since: t0, limit: 10).entries.map(\.note) == ["kept"])
    }

    @Test func registeredSecretsAndEmailsAreScrubbed() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        await f.secrets.add(credentials: [StubAccount.password])
        await f.secrets.add(session: StubChargePoint.session(1))
        f.journal.log(Self.error("password \(StubAccount.password) for \(StubAccount.email)", at: t0))
        f.journal.log(Self.error("session \(StubChargePoint.session(1))", at: t0 + 1))
        await f.journal.flush()

        let text = try f.text("2026-12-08")
        #expect(!text.contains(StubAccount.password))
        #expect(!text.contains(StubAccount.email))
        #expect(!text.contains("SECRET"))
        #expect(text.contains(Redactor.mask))
    }

    @Test func aRemovedAccountsDirectoryIsNeverMadeAgain() async throws {
        let f = try Fixture()
        f.cleanup()
        f.journal.log(Self.error("after the removal", at: t0))
        await f.journal.flush()
        #expect(!FileManager.default.fileExists(atPath: f.root.path))
    }

    @Test func linesLoggedFromManyTasksAreAllWrittenInSeqOrder() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<200 { group.addTask { f.journal.log(Self.error("n\(n)", at: t0)) } }
        }
        let read = await f.journal.entries(since: t0, limit: 1000).entries
        #expect(read.count == 200)
        #expect(read.map(\.seq) == Array(1...200), "written in the order they were logged")
    }
}
