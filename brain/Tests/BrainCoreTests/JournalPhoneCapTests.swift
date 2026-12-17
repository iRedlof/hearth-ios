import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The journal's own cap on the phone's lines (0.3.26 review): a phone can never crowd the brain's
/// own lines out of a day's file. Phone lines get at most `maxPhoneBytesPerDay` of written bytes a
/// day; past it they are dropped, and the brain's lines are still written; a restart (the file
/// reopened) remembers what the phone already wrote.
@Suite struct JournalPhoneCapTests {
    static let limits = JournalLimits(maxBytesPerDay: 40_000, maxPhoneBytesPerDay: 10_000)

    static func journal(_ directory: URL) -> EventJournal {
        EventJournal(directory: directory, timeZone: losAngeles, secrets: SecretRegistry(), limits: limits)
    }

    static func phoneLine(_ n: Int) -> JournalEntry {
        JournalEntry.phone(CpPhoneDiagnostic(t: t0, kind: .reload, name: "push", state: "inLine #\(n % 9)",
                                             seq: n), receivedAt: t0 + 1, phone: "PHONE0000001")
    }

    static func brainLine(_ n: Int) -> JournalEntry {
        JournalEntry(t: t0 + 2, kind: .error).with { $0.note = "brain line \(n)" }
    }

    static func lines(_ directory: URL) throws -> [String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".jsonl") }
        return try names.flatMap {
            try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8).split(separator: "\n").map(String.init)
        }
    }

    @Test func aPhoneFloodLeavesTheBrainsLinesIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phonecap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent(JournalPolicy.directoryName)
        let journal = Self.journal(directory)
        for n in 0..<1000 { journal.log(Self.phoneLine(n)) }
        for n in 0..<50 { journal.log(Self.brainLine(n)) }
        await journal.flush()
        let all = try Self.lines(directory)
        let phone = all.filter { $0.contains(#""kind":"phone""#) }
        #expect(phone.reduce(0) { $0 + $1.utf8.count + 1 } <= Self.limits.maxPhoneBytesPerDay)
        #expect(phone.count > 0 && phone.count < 1000, "the phone's lines stop at their cap")
        #expect(all.filter { $0.contains("brain line") }.count == 50, "every brain line is written")

        // Reopened (a restart): the phone's bytes so far still count.
        await journal.close()
        let again = Self.journal(directory)
        for n in 1000..<1100 { again.log(Self.phoneLine(n)) }
        again.log(Self.brainLine(99))
        await again.flush()
        let after = try Self.lines(directory)
        #expect(after.filter { $0.contains(#""kind":"phone""#) }.count == phone.count, "no more phone lines that day")
        #expect(after.contains { $0.contains("brain line 99") })
    }

    @Test func theOutcomeFieldIsScrubbedToo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phonecap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent(JournalPolicy.directoryName)
        let journal = Self.journal(directory)
        journal.log(JournalEntry(t: t0, kind: .requestDone).with { $0.outcome = "failed for owner.person@example.com" })
        await journal.flush()
        let text = try Self.lines(directory).joined()
        #expect(!text.contains("example.com") && text.contains(Redactor.mask))
    }
}
