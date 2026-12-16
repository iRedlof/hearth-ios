import Foundation
import SQLite

/// Answers the dashboard's questions from the store's tables.
struct StoreReader {
    let db: Connection
    let days: LocalDays

    // MARK: - Requests

    /// Whether the store has a request with this id (whatever its outcome).
    func requestExists(_ id: UUID) throws -> Bool {
        try db.pluck(RequestsTable.table.filter(RequestsTable.id == id.uuidString)) != nil
    }

    func requestCommand(_ id: UUID) throws -> String? {
        try db.pluck(RequestsTable.table.filter(RequestsTable.id == id.uuidString))?[RequestsTable.command]
    }

    /// Newest first. `filter` is nil, "all", or an outcome (`finished | failed | dropped`).
    /// `before`: only those after that request in this order (older, or as old and listed later);
    /// throws `EventStoreError.unknownRequest` when the store has no such request.
    func requests(filter: String?, limit: Int, before: UUID? = nil) throws -> [RequestRow] {
        var newest = RequestsTable.table.order(RequestsTable.at.desc, RequestsTable.id).limit(limit)
        if let before {
            guard let mark = try db.pluck(RequestsTable.table.filter(RequestsTable.id == before.uuidString)) else {
                throw EventStoreError.unknownRequest
            }
            let at = mark[RequestsTable.at], id = mark[RequestsTable.id]
            newest = newest.filter(RequestsTable.at < at || (RequestsTable.at == at && RequestsTable.id > id))
        }
        let outcome = filter.flatMap { $0 == StoreVocabulary.all ? nil : $0 }
        let query = outcome.map { newest.filter(RequestsTable.outcome == $0) } ?? newest
        let rows = Array(try db.prepare(query))
        let steps = try stepsByRequest(ids: rows.map { $0[RequestsTable.id] })
        return try rows.map { try requestRow($0, steps: steps[$0[RequestsTable.id]] ?? []) }
    }

    private func requestRow(_ row: Row, steps: [RequestStepRow]) throws -> RequestRow {
        let at = row[RequestsTable.at]
        let outcome = row[RequestsTable.outcome]
        let ran = outcome != StoreVocabulary.dropped
        let durationMs = row[RequestsTable.finishedAt].flatMap { finished in
            // A backward clock step can put the finish before the start.
            ran ? Int(max(0, finished - at)) : nil
        }
        guard let id = UUID(uuidString: row[RequestsTable.id]) else {
            throw EventStoreError.corruptRequestID(row[RequestsTable.id])
        }
        return RequestRow(
            id: id,
            at: Date(unixMs: at),
            source: row[RequestsTable.source],
            command: row[RequestsTable.command],
            title: row[RequestsTable.title],
            outcome: outcome,
            durationMs: durationMs,
            note: row[RequestsTable.note],
            steps: steps
        )
    }

    private func stepsByRequest(ids: [String]) throws -> [String: [RequestStepRow]] {
        guard !ids.isEmpty else { return [:] }
        let query = StepsTable.table.filter(ids.contains(StepsTable.requestID)).order(StepsTable.id)
        let pairs = try db.prepare(query).map { row in
            (row[StepsTable.requestID], RequestStepRow(
                at: Date(unixMs: row[StepsTable.at]),
                label: row[StepsTable.label],
                detail: row[StepsTable.detail],
                tone: row[StepsTable.tone]
            ))
        }
        return Dictionary(grouping: pairs, by: \.0).mapValues { $0.map(\.1) }
    }

    // MARK: - Day totals

    func totals(day: Date) throws -> RequestTotals {
        let counts = try counters(day: day)
        return RequestTotals(
            requests: counts[.requests], finished: counts[.finished],
            failed: counts[.failed], dropped: counts[.dropped]
        )
    }

    func callStats(day: Date) throws -> CallStatsRow {
        let counts = try counters(day: day)
        return CallStatsRow(
            calls: counts[.calls], refusedSignedOut: counts[.refusedSignedOut], blocked: counts[.blocked],
            errors: counts[.errors], pushesSent: counts[.pushesSent], pushesFailed: counts[.pushesFailed]
        )
    }

    private func counters(day: Date) throws -> DayCounters {
        let query = DailyTotalsTable.table.filter(DailyTotalsTable.day == days.key(for: day))
        guard let row = try db.pluck(query) else { return DayCounters(values: [:]) }
        let values = DailyTotalsTable.Counter.allCases.map { ($0, Int(row[$0.column])) }
        return DayCounters(values: Dictionary(uniqueKeysWithValues: values))
    }

    // MARK: - Sign-in

    func signInStats(day: Date) throws -> SignInStatsRow {
        let counts = try counters(day: day)
        let (start, end) = days.bounds(for: day)
        let sessions = try sessions(overlapping: start, end)
        let ended = sessions.compactMap { span in
            span.end.flatMap { $0 >= start && $0 < end ? $0.timeIntervalSince(span.start) / 60 : nil }
        }
        return SignInStatsRow(
            loginsToday: counts[.logins],
            failedLoginsToday: counts[.failedLogins],
            logoutsToday: counts[.logouts],
            longestEndedMin: Int((ended.max() ?? 0).rounded()),
            typicalMin: Int(Self.median(ended).rounded()),
            lastSignIn: try lastSignIn(onOrBefore: day),
            sessions: sessions,
            marks: try marks(from: start, to: end)
        )
    }

    private func sessions(overlapping start: Date, _ end: Date) throws -> [SessionSpanRow] {
        let query = SessionsTable.table
            .filter(SessionsTable.startAt < end.unixMs)
            .filter(SessionsTable.endAt == nil || SessionsTable.endAt > start.unixMs)
            .order(SessionsTable.startAt, SessionsTable.id)
        return try db.prepare(query).map { row in
            SessionSpanRow(
                start: Date(unixMs: row[SessionsTable.startAt]),
                end: row[SessionsTable.endAt].map(Date.init(unixMs:)),
                endReason: row[SessionsTable.endReason].flatMap(SessionEndReason.init(rawValue:))
            )
        }
    }

    private func marks(from start: Date, to end: Date) throws -> [SignInMarkRow] {
        let query = loginEvents
            .filter(EventsTable.at >= start.unixMs && EventsTable.at < end.unixMs)
            .order(EventsTable.at, EventsTable.id)
        return try db.prepare(query).map { row in
            SignInMarkRow(at: Date(unixMs: row[EventsTable.at]), ok: row[EventsTable.ok] ?? false)
        }
    }

    /// From `daily_totals`, which pruning never touches. Day keys sort as dates.
    private func lastSignIn(onOrBefore day: Date) throws -> Date? {
        let query = DailyTotalsTable.table.filter(DailyTotalsTable.day <= days.key(for: day))
        return try db.scalar(query.select(DailyTotalsTable.lastSignIn.max)).map(Date.init(unixMs:))
    }

    private var loginEvents: Table { EventsTable.table.filter(EventsTable.kind == "login") }

    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

/// One day's counters; a counter never written reads as 0.
private struct DayCounters {
    let values: [DailyTotalsTable.Counter: Int]
    subscript(counter: DailyTotalsTable.Counter) -> Int { values[counter] ?? 0 }
}
