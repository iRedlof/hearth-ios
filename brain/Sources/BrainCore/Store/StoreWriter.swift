import Foundation
import SQLite

/// Writes one (already redacted and validated) event: the `events` row plus its effect on
/// `requests`, `request_steps`, `sessions` and `daily_totals`, in one transaction.
///
/// Projections are idempotent: a repeated `requestReceived` or a second `requestFinished` for one
/// request changes nothing, so totals never count a request twice. A step or finish for a request
/// the store never saw, or one already over, is kept in `events` only.
struct StoreWriter {
    let db: Connection
    let days: LocalDays

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    func write(_ event: BrainEvent, at: Date) throws {
        try write([event], at: at)
    }

    /// Writes `events` in one transaction: all of them, or (when one fails) none.
    func write(_ events: [BrainEvent], at: Date) throws {
        try db.transaction {
            for event in events { try insert(event, at: at) }
        }
    }

    private func insert(_ event: BrainEvent, at: Date) throws {
        let payload = String(decoding: try Self.encoder.encode(event), as: UTF8.self)
        try db.run(EventsTable.table.insert(
            EventsTable.at <- at.unixMs,
            EventsTable.day <- days.key(for: at),
            EventsTable.kind <- event.kind,
            EventsTable.ok <- Self.loginOK(event),
            EventsTable.host <- event.host?.rawValue,
            EventsTable.requestID <- event.requestID?.uuidString,
            EventsTable.payload <- payload
        ))
        try project(event, at: at)
    }

    private static func loginOK(_ event: BrainEvent) -> Bool? {
        if case let .login(ok, _) = event { return ok }
        return nil
    }

    private func project(_ event: BrainEvent, at: Date) throws {
        let day = days.key(for: at)
        switch event {
        case let .login(ok, _):
            try bump([.logins] + (ok ? [] : [.failedLogins]), day: day)
            if ok {
                try openSession(at: at)
                try recordSignIn(at: at, day: day)
            }
        case let .logout(host, _):
            try bump([.logouts], day: day)
            // An account-host 401 alone does not end the session: map and portal still work.
            if host != .account { try closeOpenSession(at: at, reason: .signedOut) }
        case let .call(_, name, code, _):
            try bump([.calls] + Self.callCounters(code: code, sessionless: StoreVocabulary.sessionlessCalls.contains(name)),
                     day: day)
        case .callBlocked:
            try bump([.calls, .blocked], day: day)
        case let .requestReceived(id, source, command):
            try receive(id: id, source: source, command: command, at: at, day: day)
        case let .requestStep(id, label, detail, tone):
            try step(id: id, label: label, detail: detail, tone: tone, at: at)
        case let .requestFinished(id, outcome, note):
            try finish(id: id, outcome: outcome, note: note, at: at)
        case let .push(_, ok, _):
            try bump([ok ? .pushesSent : .pushesFailed], day: day)
        case .error:
            return
        case let .sessionEnded(reason):
            try closeOpenSession(at: at, reason: reason)
        }
    }

    /// A 401 is a signed-out refusal only on a call that carries the session; on a sessionless
    /// call (the public stations search) it is an error like any other refusal.
    static func callCounters(code: Int?, sessionless: Bool = false) -> [DailyTotalsTable.Counter] {
        guard let code else { return [.errors] }
        if code == 401 { return sessionless ? [.errors] : [.refusedSignedOut] }
        return (200..<400).contains(code) ? [] : [.errors]
    }

    // MARK: - Requests

    private func receive(id: UUID, source: String, command: String, at: Date, day: String) throws {
        try db.run(RequestsTable.table.insert(
            or: .ignore,
            RequestsTable.id <- id.uuidString,
            RequestsTable.at <- at.unixMs,
            RequestsTable.day <- day,
            RequestsTable.source <- source,
            RequestsTable.command <- command,
            RequestsTable.title <- StoreVocabulary.titles[command] ?? command,
            RequestsTable.outcome <- StoreVocabulary.received,
            RequestsTable.note <- ""
        ))
        // `changes` is 0 when the id was already there.
        if db.changes > 0 { try bump([.requests], day: day) }
    }

    /// A step for a request that is over (or unknown) is kept in `events` only: a replayed id can
    /// never add to a finished request's timeline.
    private func step(id: UUID, label: String, detail: String?, tone: String, at: Date) throws {
        let request = RequestsTable.table.filter(RequestsTable.id == id.uuidString)
        guard try db.pluck(request.filter(StoreVocabulary.inFlight.contains(RequestsTable.outcome))) != nil else {
            return
        }
        try db.run(StepsTable.table.insert(
            StepsTable.requestID <- id.uuidString,
            StepsTable.at <- at.unixMs,
            StepsTable.label <- label,
            StepsTable.detail <- detail,
            StepsTable.tone <- tone
        ))
        try db.run(request.filter(RequestsTable.outcome == StoreVocabulary.received)
            .update(RequestsTable.outcome <- StoreVocabulary.started))
    }

    private func finish(id: UUID, outcome: String, note: String, at: Date) throws {
        let request = RequestsTable.table.filter(RequestsTable.id == id.uuidString)
        guard let row = try db.pluck(request.filter(StoreVocabulary.inFlight.contains(RequestsTable.outcome))) else {
            return
        }
        try db.run(request.update(
            RequestsTable.outcome <- outcome,
            RequestsTable.note <- note,
            RequestsTable.finishedAt <- at.unixMs
        ))
        guard let counter = DailyTotalsTable.Counter(rawValue: outcome) else { return }
        // Counted on the day the request was received, even when it ends after midnight.
        try bump([counter], day: row[RequestsTable.day])
    }

    // MARK: - Boot and retention

    /// Ends every request still received or started with `dropped`, note "Brain restarted",
    /// through the normal `requestFinished` path so the event log and totals see it too.
    func dropInFlight(at: Date, redact: (BrainEvent) -> BrainEvent) throws {
        let query = RequestsTable.table
            .filter(StoreVocabulary.inFlight.contains(RequestsTable.outcome))
            .order(RequestsTable.at, RequestsTable.id)
        let ids = try db.prepare(query).compactMap { UUID(uuidString: $0[RequestsTable.id]) }
        for id in ids {
            let drop = BrainEvent.requestFinished(
                id: id, outcome: StoreVocabulary.dropped, note: StoreVocabulary.restartNote)
            try write(redact(drop), at: at)
        }
    }

    /// Deletes events, requests (their steps go with them through the foreign-key cascade) and
    /// ended sessions older than `cutoff`. `daily_totals` (with each day's last sign-in) is kept
    /// forever; an open session is kept however old it is. `secure_delete` overwrites the rows and
    /// the closing checkpoint empties the WAL, so pruned text leaves the disk without the caller
    /// doing anything more.
    func prune(olderThan cutoff: Date) throws {
        let cutoffMs = cutoff.unixMs
        let oldRequests = RequestsTable.table.filter(RequestsTable.at < cutoffMs)
        try db.transaction {
            try db.run(oldRequests.delete())
            try db.run(EventsTable.table.filter(EventsTable.at < cutoffMs).delete())
            try db.run(SessionsTable.table.filter(SessionsTable.endAt < cutoffMs).delete())
        }
        // secure_delete overwrites the rows in the pages, but the WAL still holds the old page
        // images; a TRUNCATE checkpoint copies the clean pages home and empties the WAL.
        try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    // MARK: - Sessions

    /// A successful sign-in ends whatever session was still open and starts a new one.
    private func openSession(at: Date) throws {
        try closeOpenSession(at: at, reason: .signedInAgain)
        try db.run(SessionsTable.table.insert(SessionsTable.startAt <- at.unixMs))
    }

    private func closeOpenSession(at: Date, reason: SessionEndReason) throws {
        // Never end a session before it began, even after a backward clock step.
        try db.run(
            "UPDATE sessions SET end_at = MAX(start_at, ?), end_reason = ? WHERE end_at IS NULL",
            at.unixMs, reason.rawValue)
    }

    // MARK: - Daily totals

    private func recordSignIn(at: Date, day: String) throws {
        try db.run(
            "UPDATE daily_totals SET last_sign_in = MAX(COALESCE(last_sign_in, ?1), ?1) WHERE day = ?2",
            at.unixMs, day)
    }

    private func bump(_ counters: [DailyTotalsTable.Counter], day: String) throws {
        guard !counters.isEmpty else { return }
        let names = counters.map(\.rawValue)
        let values = Array(repeating: "1", count: names.count).joined(separator: ", ")
        let updates = names.map { "\($0) = \($0) + 1" }.joined(separator: ", ")
        // Column names come from `Counter`, never from event text.
        try db.run(
            "INSERT INTO daily_totals (day, \(names.joined(separator: ", "))) VALUES (?, \(values)) "
                + "ON CONFLICT(day) DO UPDATE SET \(updates)",
            day)
    }
}
