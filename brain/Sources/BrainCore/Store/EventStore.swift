import Foundation
import SQLite

/// The brain's durable log: every request, sign-in and ChargePoint call, kept in SQLite (WAL) so
/// the dashboard's totals, sign-in stats, call stats and request log survive restarts.
///
/// - Every string field is redacted before it is written (see `Redactor`). The secrets come from
///   the injected `secrets` source, read on every append, so a secret registered a moment ago is
///   already removed (use `SecretRegistry`, which only ever adds). Values nobody registered are
///   still masked by name and shape.
/// - "Today" is a local day in `timeZone` (the HA time zone), never UTC or the process's zone.
/// - The database and its `-wal`/`-shm` companions are owner-only (0600); deleted rows are
///   overwritten (`secure_delete`).
/// - On open, any request still received or started becomes `dropped`, note "Brain restarted".
///
/// Appends are applied in the order they were called, even when several are waiting on the
/// secret source at once (see `AppendQueue`). A bad event is refused to its caller before it is
/// queued.
public actor EventStore {
    private let db: Connection
    private let days: LocalDays
    private let secrets: @Sendable () async -> [String]
    /// The rules compiled for the last list `secrets` returned.
    private var rules: RedactionRules
    private var queue = AppendQueue()
    /// Request ids `receive` is recording right now.
    private var accepting: Set<UUID> = []

    /// How long a write waits for another connection's lock before failing.
    private static let busyTimeoutSeconds = 5.0
    private static let ownerOnly = 0o600

    /// Opens (or creates) the database at `path`, runs the migrations, then drops in-flight
    /// requests left by the previous run. `now` is when the brain booted (the drop time).
    public init(
        path: String, timeZone: TimeZone, secrets: @escaping @Sendable () async -> [String], now: Date = Date()
    ) async throws {
        let db = try Self.openOwnerOnly(path: path)
        try StoreSchema.migrate(db)
        let days = LocalDays(timeZone: timeZone)
        let rules = RedactionRules(secrets: await secrets())
        try StoreWriter(db: db, days: days).dropInFlight(at: now) { $0.redacted(by: rules) }
        try Self.protect(path: path)
        self.db = db
        self.days = days
        self.secrets = secrets
        self.rules = rules
    }

    /// Validates, redacts and records one event, in call order. Nothing is written when it
    /// throws.
    public func append(_ e: BrainEvent, at: Date) async throws {
        try await append([e], at: at)
    }

    /// Validates, redacts and records `events` together: one transaction, so either all of them
    /// are written or none is.
    private func append(_ events: [BrainEvent], at: Date) async throws {
        do {
            try events.forEach(StoreVocabulary.validate)
        } catch let error as EventStoreError {
            throw error.scrubbed(by: rules)
        }
        let ticket = queue.enqueue(events, at: at)
        let current = await secrets()
        if current != rules.source { rules = RedactionRules(secrets: current) }
        // Secrets fetched after this append was called also cover every event queued before it.
        for entry in queue.takeThrough(ticket) {
            do {
                try writer.write(entry.events.map { $0.redacted(by: rules) }, at: entry.at)
            } catch {
                queue.record(error, for: entry.ticket)
            }
        }
        if let failure = queue.takeFailure(for: ticket) { throw failure }
    }

    /// Records an owner request as received, with its first step, unless the store already has
    /// this id (in flight, or long over). Returns whether it was new. The store is the source of
    /// truth for duplicates, so a client's retry, a replay after a restart or two racing posts of
    /// one id are all accepted once. The check and the claim happen with no suspension between
    /// them, and `accepting` covers the appends' own suspension, so two calls for one id cannot
    /// both see it as new.
    public func receive(id: UUID, source: String, command: String, label: String, at: Date) async throws -> Bool {
        let received = BrainEvent.requestReceived(id: id, source: source, command: command)
        let step = BrainEvent.requestStep(id: id, label: label, detail: nil, tone: "plain")
        guard !accepting.contains(id), try !reader.requestExists(id) else { return false }
        accepting.insert(id)
        defer { accepting.remove(id) }
        // One transaction: a failure leaves no "running" row that a retry would take for a duplicate.
        try await append([received, step], at: at)
        return true
    }

    /// Whether the store already has request `id` (in flight, being received, or long over). A
    /// look only: `receive` stays the one place that claims an id.
    public func hasRequest(_ id: UUID) throws -> Bool {
        try accepting.contains(id) || reader.requestExists(id)
    }

    /// The command request `id` was received as; nil when the store has none (or it is still being
    /// received).
    public func requestCommand(_ id: UUID) throws -> String? {
        try reader.requestCommand(id)
    }

    /// Requests newest first. `filter`: nil or "all", or `finished | failed | dropped`.
    /// `before`: the page after that request (`GET /v1/requests?before=`); throws
    /// `EventStoreError.unknownRequest` when the store has no such request.
    public func requests(filter: String?, limit: Int, before: UUID? = nil) throws -> [RequestRow] {
        if let filter, !StoreVocabulary.filters.contains(filter) {
            throw EventStoreError.invalidFilter(Redactor.scrub(filter, rules: rules))
        }
        guard limit >= 1 else { throw EventStoreError.invalidLimit(limit) }
        return try reader.requests(filter: filter, limit: limit, before: before)
    }

    /// Requests received on the local day containing `day`.
    public func totals(day: Date) throws -> RequestTotals {
        try reader.totals(day: day)
    }

    public func signInStats(day: Date) throws -> SignInStatsRow {
        try reader.signInStats(day: day)
    }

    public func callStats(day: Date) throws -> CallStatsRow {
        try reader.callStats(day: day)
    }

    /// Deletes detail older than `olderThan`; daily totals are kept forever.
    public func prune(olderThan: Date) throws {
        try writer.prune(olderThan: olderThan)
    }

    /// Moves everything in the WAL into the main file and empties the WAL.
    public func checkpoint() throws {
        try db.run("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    private var writer: StoreWriter { StoreWriter(db: db, days: days) }
    private var reader: StoreReader { StoreReader(db: db, days: days) }

    // MARK: - Opening

    private static func openOwnerOnly(path: String) throws -> Connection {
        let files = FileManager.default
        if !files.fileExists(atPath: path) {
            guard files.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: ownerOnly]) else {
                throw EventStoreError.cannotCreateFile(path: path)
            }
        }
        // SQLite gives -wal and -shm the main file's mode; fix any left looser by an older run.
        try protect(path: path)
        let db = try Connection(path)
        db.busyTimeout = busyTimeoutSeconds
        let mode = try db.scalar("PRAGMA journal_mode = WAL") as? String ?? ""
        guard mode.lowercased() == "wal" else { throw EventStoreError.walUnavailable(mode) }
        try db.run("PRAGMA synchronous = NORMAL")
        try db.run("PRAGMA foreign_keys = ON")
        try db.run("PRAGMA secure_delete = ON")
        return db
    }

    /// Sets the database and whichever of its companions exist to 0600.
    private static func protect(path: String) throws {
        let files = FileManager.default
        for file in [path, path + "-wal", path + "-shm"] where files.fileExists(atPath: file) {
            try files.setAttributes([.posixPermissions: ownerOnly], ofItemAtPath: file)
        }
    }
}
