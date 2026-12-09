import Foundation
import SQLite

typealias Column = SQLite.Expression

// Tables of the event store. Times are INTEGER Unix milliseconds (the dashboard's precision);
// `day` is the local `yyyy-MM-dd` from `LocalDays`. Every TEXT value has been through the redactor.

/// Everything the brain did or saw, in order (pruned after the retention period).
enum EventsTable {
    static var table: Table { Table("events") }
    static let id = Column<Int64>("id")
    static let at = Column<Int64>("at")
    static let day = Column<String>("day")
    static let kind = Column<String>("kind")
    /// `login` only: whether the sign-in succeeded.
    static let ok = Column<Bool?>("ok")
    static let host = Column<String?>("host")
    static let requestID = Column<String?>("request_id")
    /// The whole (redacted) event as JSON.
    static let payload = Column<String>("payload")
}

/// One row per request, updated as it moves from received to its outcome.
enum RequestsTable {
    static var table: Table { Table("requests") }
    static let id = Column<String>("id")
    static let at = Column<Int64>("at")
    static let day = Column<String>("day")
    static let source = Column<String>("source")
    static let command = Column<String>("command")
    static let title = Column<String>("title")
    static let outcome = Column<String>("outcome")
    static let note = Column<String>("note")
    static let finishedAt = Column<Int64?>("finished_at")
}

enum StepsTable {
    static var table: Table { Table("request_steps") }
    static let id = Column<Int64>("id")
    static let requestID = Column<String>("request_id")
    static let at = Column<Int64>("at")
    static let label = Column<String>("label")
    static let detail = Column<String?>("detail")
    static let tone = Column<String>("tone")
}

/// Sign-in sessions: opened by a successful sign-in, closed by a logout or the next sign-in.
enum SessionsTable {
    static var table: Table { Table("sessions") }
    static let id = Column<Int64>("id")
    static let startAt = Column<Int64>("start_at")
    static let endAt = Column<Int64?>("end_at")
    /// `SessionEndReason`'s word; nil while open, and for sessions ended before version 2.
    static let endReason = Column<String?>("end_reason")
}

/// Per-day counters, kept forever (prune never touches them).
enum DailyTotalsTable {
    static var table: Table { Table("daily_totals") }
    static let day = Column<String>("day")
    /// The latest successful sign-in that day (Unix ms); NULL when there was none.
    static let lastSignIn = Column<Int64?>("last_sign_in")

    enum Counter: String, CaseIterable {
        case requests, finished, failed, dropped
        case logins, failedLogins = "failed_logins", logouts
        case calls, refusedSignedOut = "refused_signed_out", blocked, errors
        case pushesSent = "pushes_sent", pushesFailed = "pushes_failed"

        var column: Column<Int64> { Column<Int64>(rawValue) }
    }
}

extension Date {
    /// Unix milliseconds, as stored.
    var unixMs: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }

    init(unixMs: Int64) { self.init(timeIntervalSince1970: Double(unixMs) / 1000) }
}

enum StoreSchema {
    /// Each entry moves the database from version `index` to `index + 1` (PRAGMA user_version).
    static let migrations: [@Sendable (Connection) throws -> Void] = [createVersion1, addSessionEndReason]

    /// Version 2: why each session ended (`SessionEndReason`).
    private static func addSessionEndReason(_ db: Connection) throws {
        try db.run(SessionsTable.table.addColumn(SessionsTable.endReason))
    }

    static func migrate(_ db: Connection) throws {
        let current = Int(try db.scalar("PRAGMA user_version") as? Int64 ?? 0)
        for (index, migration) in migrations.enumerated() where index >= current {
            try db.transaction {
                try migration(db)
                try db.run("PRAGMA user_version = \(index + 1)")
            }
        }
    }

    private static func createVersion1(_ db: Connection) throws {
        try db.run(EventsTable.table.create { t in
            t.column(EventsTable.id, primaryKey: .autoincrement)
            t.column(EventsTable.at)
            t.column(EventsTable.day)
            t.column(EventsTable.kind)
            t.column(EventsTable.ok)
            t.column(EventsTable.host)
            t.column(EventsTable.requestID)
            t.column(EventsTable.payload)
        })
        try db.run(EventsTable.table.createIndex(EventsTable.at))
        try db.run(EventsTable.table.createIndex(EventsTable.kind, EventsTable.at))

        try db.run(RequestsTable.table.create { t in
            t.column(RequestsTable.id, primaryKey: true)
            t.column(RequestsTable.at)
            t.column(RequestsTable.day)
            t.column(RequestsTable.source)
            t.column(RequestsTable.command)
            t.column(RequestsTable.title)
            t.column(RequestsTable.outcome)
            t.column(RequestsTable.note)
            t.column(RequestsTable.finishedAt)
        })
        try db.run(RequestsTable.table.createIndex(RequestsTable.at))
        try db.run(RequestsTable.table.createIndex(RequestsTable.outcome, RequestsTable.at))

        try db.run(StepsTable.table.create { t in
            t.column(StepsTable.id, primaryKey: .autoincrement)
            t.column(StepsTable.requestID)
            t.column(StepsTable.at)
            t.column(StepsTable.label)
            t.column(StepsTable.detail)
            t.column(StepsTable.tone)
            t.foreignKey(StepsTable.requestID, references: RequestsTable.table, RequestsTable.id, delete: .cascade)
        })
        try db.run(StepsTable.table.createIndex(StepsTable.requestID, StepsTable.id))

        try db.run(SessionsTable.table.create { t in
            t.column(SessionsTable.id, primaryKey: .autoincrement)
            t.column(SessionsTable.startAt)
            t.column(SessionsTable.endAt)
        })
        try db.run(SessionsTable.table.createIndex(SessionsTable.endAt))

        try db.run(DailyTotalsTable.table.create { t in
            t.column(DailyTotalsTable.day, primaryKey: true)
            for counter in DailyTotalsTable.Counter.allCases {
                t.column(counter.column, defaultValue: 0)
            }
            t.column(DailyTotalsTable.lastSignIn)
        })
    }
}
