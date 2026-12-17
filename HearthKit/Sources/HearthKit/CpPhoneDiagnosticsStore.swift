import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The phone's diagnostics ring (brain 0.3.26): what the app, its widgets and its Live Activity did,
/// kept in the App Group for the upload to the brain (`CpPhoneDiagnosticsUploader`). Shared by the
/// app and the widget extension.
///
/// - Recording is one small append: a JSON line added to `<name>-pending.jsonl` under its own
///   `flock` (no read, no rewrite), so a tap never waits on the ring. The pending lines are folded
///   into the ring (`<name>.json`, staged and renamed by `CpBrainModeFileStorage`) when the ring is
///   read or uploaded from, or when the pending file passes `pendingFoldBytes`.
/// - At most `capacity` entries: the oldest are dropped. Each is given its `seq` (increasing, this
///   install's own) as it is folded in: the brain writes an entry it already has once.
/// - Each entry is validated and scrubbed (`CpPhoneDiagnostic.validated`) before it is kept, and
///   tagged with the account it belongs to (`scope`: the Home Assistant connection and the brain
///   account it was recorded under); only that account's entries are ever uploaded.
/// - Recording never throws and never waits on the network: a write that fails is dropped (the
///   ring is a trace, never a reason for a widget or intent to fail).
///
/// Locks are always taken pending first, then the ring, so the two processes never deadlock.
public struct CpPhoneDiagnosticsStore: Sendable {
    public static let capacity = 500
    /// The ring's base name in the directory (`<name>.json`).
    public static let name = "cp-phone-diagnostics"
    /// 500 scrubbed entries are well under this.
    public static let maximumBytes = 1024 * 1024
    /// Past this the pending lines are folded in at the next record (about 800 entries).
    public static let pendingFoldBytes = 256 * 1024

    /// One kept entry: its order (`seq`, increasing), its account and the entry.
    public struct Kept: Codable, Sendable, Equatable {
        public let seq: Int
        public let scope: String?
        public let entry: CpPhoneDiagnostic
    }

    /// A pending line: an entry and its account, before it has its `seq`.
    struct Pending: Codable, Sendable {
        let scope: String?
        let entry: CpPhoneDiagnostic
    }

    /// The whole record: the ring and the upload's bookkeeping (`CpPhoneDiagnosticsUploader`).
    struct Record: Codable, Sendable, Equatable {
        var nextSeq = 1
        var entries: [Kept] = []
        var upload = UploadState()
    }

    struct UploadState: Codable, Sendable, Equatable {
        /// No upload before this (a failure's wait).
        var notBefore: Date?
        /// An upload in flight (in either process) until this, and the claim it belongs to: only
        /// that claim's settle may free it.
        var leaseUntil: Date?
        var leaseToken: UUID?
        /// The widget's last upload attempt.
        var lastWidgetAttempt: Date?
        /// The local day the bytes are counted for, and the bytes sent that day.
        var dayStart: Date?
        var bytesToday = 0
    }

    let storage: CpBrainModeFileStorage
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
        storage = CpBrainModeFileStorage(directory: directory, name: Self.name, maximumBytes: Self.maximumBytes)
    }

    private var pendingFile: URL { directory.appendingPathComponent(Self.name + "-pending.jsonl") }
    private var pendingLock: URL { directory.appendingPathComponent(Self.name + "-pending.lock") }

    /// Keeps `entry` (validated and scrubbed) for `scope`'s account: one appended line. False when
    /// it was not kept.
    @discardableResult
    public func record(_ entry: CpPhoneDiagnostic, scope: String?, now: Date = Date()) -> Bool {
        guard let valid = entry.validated(now: now),
              let line = try? Self.encoder.encode(Pending(scope: scope, entry: valid)) else { return false }
        do {
            let size = try withPendingLock { () throws -> Int in
                try Self.append(line + Data("\n".utf8), to: pendingFile)
            }
            // Rare (about every 800 entries): the ring takes the pending lines, so neither grows
            // without bound between uploads.
            if size > Self.pendingFoldBytes { _ = try? change { _ in () } }
            return true
        } catch {
            // Dropped: the trace never fails its caller (a full disk, a locked phone).
            return false
        }
    }

    /// Every kept entry, oldest first (the pending lines folded in first).
    public func kept() -> [Kept] {
        (try? change { $0.entries }) ?? []
    }

    // MARK: - The record

    /// Runs `body` on the record (the pending lines folded in) under both locks, and writes it only
    /// when something changed; returns what `body` returns.
    func change<T>(_ body: (inout Record) -> T) throws -> T {
        try withPendingLock {
            let pending = Self.pendingLines(pendingFile)
            var result: T?
            try storage.update { data in
                let before = data.flatMap { try? Self.decoder.decode(Record.self, from: $0) } ?? Record()
                var record = before
                for line in pending {
                    record.entries.append(Kept(seq: record.nextSeq, scope: line.scope, entry: line.entry))
                    record.nextSeq += 1
                }
                if record.entries.count > Self.capacity {
                    record.entries.removeFirst(record.entries.count - Self.capacity)
                }
                result = body(&record)
                return record == before && data != nil ? nil : try Self.encoder.encode(record)
            }
            // The ring has them now (written above, or nothing new was pending).
            if !pending.isEmpty { try? Data().write(to: pendingFile) }
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return result
        }
    }

    /// The pending lines that decode, oldest first (a torn last line is skipped).
    private static func pendingLines(_ url: URL) -> [Pending] {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Pending.self, from: $0) }
    }

    /// Appends `data` (O_APPEND, made 0600 when missing); the file's size after it.
    private static func append(_ data: Data, to url: URL) throws -> Int {
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        defer { close(descriptor) }
        let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        guard written == data.count else { throw posixError() }
        var info = stat()
        return fstat(descriptor, &info) == 0 ? Int(info.st_size) : data.count
    }

    private func withPendingLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(pendingLock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw Self.posixError() }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw Self.posixError()
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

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
