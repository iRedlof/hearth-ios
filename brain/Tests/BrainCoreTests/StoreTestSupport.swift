import Foundation
import SQLite
import Testing
@testable import BrainCore

// Shared fixtures for the event store suites.

let losAngeles = TimeZone(identifier: "America/Los_Angeles")!

/// A local time written with its offset, e.g. "2026-12-07T23:59:00-08:00".
func when(_ iso: String, sourceLocation: SourceLocation = #_sourceLocation) -> Date {
    guard let date = ISO8601DateFormatter().date(from: iso) else {
        Issue.record("bad ISO date \(iso)", sourceLocation: sourceLocation)
        return Date(timeIntervalSince1970: 0)
    }
    return date
}

/// `date` moved by whole milliseconds, the store's precision.
func plusMs(_ date: Date, _ ms: Int64) -> Date { Date(unixMs: date.unixMs + ms) }

/// A fresh directory for one test's database; removed by `cleanup()`.
struct StoreDir {
    let url: URL
    var dbPath: String { url.appendingPathComponent("brain.sqlite").path }

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("brain-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func open(
        timeZone: TimeZone = losAngeles, secrets: [String] = [], now: Date = Date()
    ) async throws -> EventStore {
        try await EventStore(path: dbPath, timeZone: timeZone, secrets: { secrets }, now: now)
    }

    /// The raw bytes of the database, its WAL and its shared memory, as (lossy) text.
    func rawFiles() -> [(name: String, text: String)] {
        ["", "-wal", "-shm"].compactMap { suffix in
            FileManager.default.contents(atPath: dbPath + suffix)
                .map { ("brain.sqlite\(suffix)", String(decoding: $0, as: UTF8.self)) }
        }
    }

    func cleanup() { try? FileManager.default.removeItem(at: url) }
}

/// Every value of every column of every table, read through a separate connection.
func dumpEveryColumn(path: String) throws -> [String] {
    let db = try Connection(path)
    let tables = try db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'")
        .compactMap { $0[0] as? String }
    var values: [String] = tables
    for table in tables {
        let statement = try db.prepare("SELECT * FROM \"\(table)\"")
        values.append(contentsOf: statement.columnNames)
        for row in statement {
            values.append(contentsOf: row.map { value in value.map { "\($0)" } ?? "NULL" })
        }
    }
    return values
}

/// SQL a test runs directly against the database file, for facts the store does not expose.
func scalar(_ sql: String, path: String) throws -> Int64 {
    let db = try Connection(path)
    return try db.scalar(sql) as? Int64 ?? -1
}

func scalarStrings(_ sql: String, path: String) throws -> [String] {
    let db = try Connection(path)
    return try db.prepare(sql).compactMap { $0[0] as? String }
}

func permissions(of path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    let value = attributes[.posixPermissions]
    // Linux Foundation hands back an Int, Darwin an NSNumber.
    return (value as? Int) ?? (value as? NSNumber)?.intValue ?? -1
}
