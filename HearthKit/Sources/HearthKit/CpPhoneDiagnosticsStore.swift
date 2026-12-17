import Foundation

/// The phone's diagnostics ring (brain 0.3.26): what the app, its widgets and its Live Activity did,
/// kept in the App Group for the upload to the brain (`CpPhoneDiagnosticsUploader`). Shared by the
/// app and the widget extension through one file (`CpBrainModeFileStorage`: an `flock` per write,
/// staged and renamed, so a reader never sees half a record and no write is lost).
///
/// - At most `capacity` entries: the oldest are dropped.
/// - Each entry is validated and scrubbed (`CpPhoneDiagnostic.validated`) before it is kept, and
///   tagged with the account it belongs to (`scope`: the Home Assistant connection and the brain
///   account it was recorded under); only that account's entries are ever uploaded.
/// - Recording never throws and never waits on the network: a write that fails is dropped (the
///   ring is a trace, never a reason for a widget or intent to fail).
public struct CpPhoneDiagnosticsStore: Sendable {
    public static let capacity = 500
    /// The record's base name in the directory (`<name>.json`).
    public static let name = "cp-phone-diagnostics"
    /// 500 scrubbed entries are well under this.
    public static let maximumBytes = 1024 * 1024

    /// One kept entry: its order (`seq`, increasing), its account and the entry.
    public struct Kept: Codable, Sendable, Equatable {
        public let seq: Int
        public let scope: String?
        public let entry: CpPhoneDiagnostic
    }

    /// The whole record: the ring and the upload's bookkeeping (`CpPhoneDiagnosticsUploader`).
    struct Record: Codable, Sendable {
        var nextSeq = 1
        var entries: [Kept] = []
        var upload = UploadState()
    }

    struct UploadState: Codable, Sendable, Equatable {
        /// No upload before this (a failure's wait).
        var notBefore: Date?
        /// An upload in flight (in either process) until this.
        var leaseUntil: Date?
        /// The widget's last upload attempt.
        var lastWidgetAttempt: Date?
        /// The local day the bytes are counted for, and the bytes sent that day.
        var dayStart: Date?
        var bytesToday = 0
    }

    let storage: CpBrainModeFileStorage

    public init(directory: URL) {
        storage = CpBrainModeFileStorage(directory: directory, name: Self.name, maximumBytes: Self.maximumBytes)
    }

    /// Keeps `entry` (validated and scrubbed) for `scope`'s account; false when it was not kept.
    @discardableResult
    public func record(_ entry: CpPhoneDiagnostic, scope: String?, now: Date = Date()) -> Bool {
        guard let valid = entry.validated(now: now) else { return false }
        do {
            try change { record in
                record.entries.append(Kept(seq: record.nextSeq, scope: scope, entry: valid))
                record.nextSeq += 1
                if record.entries.count > Self.capacity {
                    record.entries.removeFirst(record.entries.count - Self.capacity)
                }
            }
            return true
        } catch {
            // Dropped: the trace never fails its caller (a full disk, a locked phone).
            return false
        }
    }

    /// Every kept entry, oldest first.
    public func kept() -> [Kept] {
        (try? read())?.entries ?? []
    }

    // MARK: - The record

    func read() throws -> Record {
        guard let data = try storage.read() else { return Record() }
        // A record that does not decode (a newer app's, a damaged file) starts over: it is a trace.
        return (try? Self.decoder.decode(Record.self, from: data)) ?? Record()
    }

    /// Runs `body` on the record under the file's lock and writes the result; returns what `body`
    /// returns.
    func change<T>(_ body: (inout Record) -> T) throws -> T {
        var result: T?
        try storage.update { data in
            var record = data.flatMap { try? Self.decoder.decode(Record.self, from: $0) } ?? Record()
            result = body(&record)
            return try Self.encoder.encode(record)
        }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
