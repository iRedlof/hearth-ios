import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// A rollback: an older brain opens a journal a newer one wrote. A line of a kind it does not know is
/// skipped by every read, and by nothing else. (Run on 0.3.41 as it is, with 0.3.42's `downtime`.)
@Suite struct JournalOtherVersionTests {
    static let downtime = JournalEntry.Kind(rawValue: "downtime") != nil

    static func line(_ id: String, _ time: String, _ rest: String) -> String {
        #"{"id":"\#(id)",\#(rest),"seq":1,"t":"2026-12-22T\#(time).000Z"}"#
    }

    @Test(arguments: ["downtime", "aKindFromTheFuture"])
    func aJournalWithAKindThisBrainDoesNotKnowIsReadWhole(kind: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent(JournalPolicy.directoryName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let time = try Date("2026-12-22T12:56:09Z", strategy: .iso8601)
        let ms = Int64(time.timeIntervalSince1970 * 1000)
        let ids = (0..<3).map { "\(ms + Int64($0) * 1000)-0000000\($0)" }
        let known = [Self.line(ids[0], "12:56:09", #""kind":"cpCall","host":"map","outcome":"ok""#),
                     Self.line(ids[2], "12:56:11", #""kind":"run","note":"after""#)]
        let odd = Self.line(ids[1], "12:56:10",
                            #""kind":"\#(kind)","ms":13579000,"note":"Back after 3 h 46 min off (unclean stop)","outcome":"unclean""#)
        let file = directory.appendingPathComponent("events-2026-12-22.jsonl")
        try Data(([known[0], odd, known[1]].joined(separator: "\n") + "\n").utf8).write(to: file)

        let journal = EventJournal(directory: directory, timeZone: losAngeles, secrets: SecretRegistry())
        // The older brain goes on writing to the same day's file.
        journal.log(JournalEntry(t: time + 60, kind: .error).with { $0.note = "written after the rollback" })
        await journal.flush()
        let read = kind == "downtime" && Self.downtime
        let expected = read ? ["cpCall", "downtime", "run", "error"] : ["cpCall", "run", "error"]
        #expect(await journal.entries(onDayOf: time).map(\.kind.rawValue) == expected, "the self-check's read")
        #expect(await journal.entries(since: time - 60, limit: 100).entries.map(\.kind.rawValue) == expected)
        #expect(await journal.newest(before: nil, limit: 100).map(\.kind.rawValue) == expected.reversed(), "the admin view")
        // A page that ended at the unknown line goes on from it.
        #expect(await journal.newest(before: ids[1], limit: 100).map(\.kind.rawValue) == ["cpCall"])
        // The file itself loses nothing.
        #expect(try String(contentsOf: file, encoding: .utf8).contains(odd))
        let report = DailyHealth.report(day: "2026-12-22", lines: await journal.entries(onDayOf: time), after: [],
                                        partial: false, at: time + 3600)
        #expect(!report.status.isEmpty)
    }

    /// 0.3.42's `released` lines (QA-48): a kind 0.3.41 knows, with an outcome and a note it does not.
    @Test func aJournalWithReleaseLinesIsReadWhole() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent(JournalPolicy.directoryName)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let time = try Date("2026-12-22T12:56:09Z", strategy: .iso8601)
        let ms = Int64(time.timeIntervalSince1970 * 1000)
        let notes = ["the phone registered with another account", "one token registered with another account"]
        let lines = notes.enumerated().map { index, note in
            Self.line("\(ms + Int64(index) * 1000)-0000000\(index)", "12:56:0\(9 - 1 + index)",
                      #""device":"4f2a","kind":"registration","note":"\#(note)","outcome":"released""#)
        }
        try Data((lines.joined(separator: "\n") + "\n").utf8)
            .write(to: directory.appendingPathComponent("events-2026-12-22.jsonl"))
        let journal = EventJournal(directory: directory, timeZone: losAngeles, secrets: SecretRegistry())
        journal.log(JournalEntry(t: time + 60, kind: .error).with { $0.note = "written after the rollback" })
        await journal.flush()
        let entries = await journal.entries(onDayOf: time)
        #expect(entries.map(\.kind) == [.registration, .registration, .error])
        #expect(entries.prefix(2).map(\.note) == notes && entries[0].outcome == "released")
        #expect(await journal.newest(before: nil, limit: 100).count == 3)
        let view = JournalView(timeZone: losAngeles, secrets: [])
        #expect(entries.allSatisfy { !JournalView.registrationText($0).isEmpty && !view.tone($0).isEmpty })
        let report = DailyHealth.report(day: "2026-12-22", lines: entries, after: [], partial: false, at: time + 3600)
        #expect(report.status == "ok")
    }

    /// The day's kept report too: 0.3.42's has numbers and findings 0.3.41 does not know.
    @Test func aKeptReportWithNumbersThisBrainDoesNotKnowIsRead() throws {
        let kept = #"{"day":"2026-12-22","computedAt":"2026-12-23T08:00:00-08:00","partial":false,"status":"p2","#
            + #""findings":[{"severity":"p2","check":"brainDown","count":228,"text":"the brain was off"}],"#
            + #""metrics":{"brainDownMin":228,"unreachableOffline":0,"fromTheFuture":1,"unreachable":3}}"#
        let report = try BrainJSON.decoder().decode(DailyHealthReport.self, from: Data(kept.utf8))
        #expect(report.status == "p2" && report.findings.count == 1 && report.metrics.unreachable == 3)
    }
}
