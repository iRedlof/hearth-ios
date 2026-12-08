import Foundation
import SQLite

/// The brain's durable log: every request, sign-in and ChargePoint call, kept in SQLite (WAL) so
/// the dashboard's totals, sign-in stats, call stats and request log survive restarts.
///
/// - Every string field is redacted before it is written (see `Redactor`); the secrets to remove
///   are passed at init and replaced with `setSecrets(_:)` whenever they change (new password,
///   new session id).
/// - "Today" is a local day in `timeZone` (the HA time zone), never UTC or the process's zone.
/// - The database and its `-wal`/`-shm` companions are owner-only (0600).
/// - On open, any request still received or started becomes `dropped`, note "Brain restarted".
public actor EventStore {
    private let db: Connection
    private let days: LocalDays
    private var secretForms: [String]

    /// How long a write waits for another connection's lock before failing.
    private static let busyTimeoutSeconds = 5.0
    private static let ownerOnly = 0o600

    /// Opens (or creates) the database at `path`, runs the migrations, then drops in-flight
    /// requests left by the previous run. `now` is when the brain booted (the drop time).
    public init(path: String, timeZone: TimeZone, secrets: [String] = [], now: Date = Date()) throws {
        let db = try Self.openOwnerOnly(path: path)
        try StoreSchema.migrate(db)
        let days = LocalDays(timeZone: timeZone)
        try StoreWriter(db: db, days: days).dropInFlight(at: now)
        try Self.protect(path: path)
        self.db = db
        self.days = days
        self.secretForms = Redactor.forms(of: secrets)
    }

    /// Replaces the secrets to remove from everything written from now on.
    public func setSecrets(_ secrets: [String]) {
        secretForms = Redactor.forms(of: secrets)
    }

    /// Redacts, validates and records one event. Nothing is written when it throws.
    public func append(_ e: BrainEvent, at: Date) throws {
        let clean = e.redacted(forms: secretForms)
        try StoreVocabulary.validate(clean)
        try writer.write(clean, at: at)
    }

    /// Requests newest first. `filter`: nil or "all", or `finished | failed | dropped`.
    public func requests(filter: String?, limit: Int) throws -> [RequestRow] {
        if let filter, !StoreVocabulary.filters.contains(filter) {
            throw EventStoreError.invalidFilter(Redactor.scrub(filter, forms: secretForms))
        }
        guard limit >= 1 else { throw EventStoreError.invalidLimit(limit) }
        return try reader.requests(filter: filter, limit: limit)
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
