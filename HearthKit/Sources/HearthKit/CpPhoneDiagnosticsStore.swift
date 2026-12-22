import Foundation
import os
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The phone's diagnostics ring (brain 0.3.26): what the app, its widgets and its Live Activity did,
/// kept in the App Group for the upload to the brain (`CpPhoneDiagnosticsUploader`). Shared by the
/// app and the widget extension.
///
/// - Recording is one small append: a JSON line added to `<name>.pending/entries.jsonl` under its
///   own `flock` (no read, no rewrite), so a tap never waits on the ring. The pending lines are
///   folded into the ring (`<name>.json`, staged and renamed by `CpBrainModeFileStorage`) when the
///   ring is read or uploaded from, or when the pending file passes `pendingFoldBytes`; then the
///   pending file is removed. The ring notes which file (inode and birth) and how many of its bytes
///   it took, so a kill between the two, or a removal that fails, never folds a line twice.
/// - At most `capacity` entries: the oldest are dropped. Each is given its `seq` (increasing) as it
///   is folded in, counted in the ring's `epoch` (random, new whenever the ring starts over): the
///   brain writes an entry it already has (same epoch and seq) once.
/// - The ring is read leniently: unknown fields are ignored, missing ones take their defaults, and
///   an entry that cannot be read is dropped alone, so a schema change never starts it over.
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
        /// The ring `seq` counts in: new whenever the ring starts over.
        var epoch = UUID()
        var nextSeq = 1
        var entries: [Kept] = []
        var upload = UploadState()
        /// The pending file the ring last took lines from, and how many of its bytes.
        var fold: Fold?

        init() {}

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            epoch = (try? c.decodeIfPresent(UUID.self, forKey: .epoch)) ?? UUID()
            entries = ((try? c.decodeIfPresent([Lenient<Kept>].self, forKey: .entries)) ?? []).compactMap(\.value)
            let counted = (try? c.decodeIfPresent(Int.self, forKey: .nextSeq)) ?? 1
            nextSeq = max(counted, (entries.map(\.seq).max() ?? 0) + 1)
            upload = (try? c.decodeIfPresent(UploadState.self, forKey: .upload)) ?? UploadState()
            fold = try? c.decodeIfPresent(Fold.self, forKey: .fold)
        }
    }

    struct Fold: Codable, Sendable, Equatable {
        let file: String
        let bytes: Int
    }

    /// One array element, nil when it cannot be read (the others are kept).
    struct Lenient<T: Decodable & Sendable>: Decodable, Sendable {
        let value: T?
        init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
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

        init() {}

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            notBefore = try? c.decodeIfPresent(Date.self, forKey: .notBefore)
            leaseUntil = try? c.decodeIfPresent(Date.self, forKey: .leaseUntil)
            leaseToken = try? c.decodeIfPresent(UUID.self, forKey: .leaseToken)
            lastWidgetAttempt = try? c.decodeIfPresent(Date.self, forKey: .lastWidgetAttempt)
            dayStart = try? c.decodeIfPresent(Date.self, forKey: .dayStart)
            bytesToday = (try? c.decodeIfPresent(Int.self, forKey: .bytesToday)) ?? 0
        }
    }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPhoneDiagnostics")
    /// This process's ring writes under way (each holds the App Group file locks while it runs).
    private static let writes = OSAllocatedUnfairLock(initialState: 0)

    /// Whether this process is inside a ring write (the background task's expiry waits only then).
    public static var writeInProgress: Bool { writes.withLock { $0 > 0 } }

    let storage: CpBrainModeFileStorage
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
        storage = CpBrainModeFileStorage(directory: directory, name: Self.name, maximumBytes: Self.maximumBytes)
    }

    /// The pending lines' own folder (so its file can be replaced without touching the ring's).
    var pendingDirectory: URL { directory.appendingPathComponent(Self.name + ".pending", isDirectory: true) }
    var pendingFile: URL { pendingDirectory.appendingPathComponent("entries.jsonl") }
    private var pendingLock: URL { directory.appendingPathComponent(Self.name + "-pending.lock") }

    /// Keeps `entry` (validated and scrubbed) for `scope`'s account: one appended line. False when
    /// it was not kept.
    @discardableResult
    public func record(_ entry: CpPhoneDiagnostic, scope: String?, now: Date = Date()) -> Bool {
        guard let valid = entry.validated(now: now),
              let line = try? Self.encoder.encode(Pending(scope: scope, entry: valid)) else { return false }
        do {
            Self.writes.withLock { $0 += 1 }
            defer { Self.writes.withLock { $0 -= 1 } }
            let size = try withPendingLock { () throws -> Int in
                try Self.append(line + Data("\n".utf8), to: pendingFile)
            }
            // Rare (about every 800 entries): the ring takes the pending lines, so neither grows
            // without bound between uploads.
            if size > Self.pendingFoldBytes { fold() }
            return true
        } catch {
            // Dropped: the trace never fails its caller (a full disk, a locked phone).
            return false
        }
    }

    /// The pending lines into the ring now; a failure is logged (they wait for the next fold).
    private func fold() {
        do {
            try change { _ in () }
        } catch {
            Self.logger.error("diagnostics pending lines not folded: \(String(describing: type(of: error)), privacy: .public)")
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
        Self.writes.withLock { $0 += 1 }
        defer { Self.writes.withLock { $0 -= 1 } }
        return try withPendingLock {
            let (data, file) = Self.readPending(pendingFile)
            var result: T?
            var folded = false
            try storage.update { raw in
                // A ring that cannot be read at all starts over, with a new epoch (`Record()`).
                let before = raw.flatMap { try? Self.decoder.decode(Record.self, from: $0) } ?? Record()
                var record = before
                // Only what the ring has not taken from this very file yet.
                let skip = record.fold.flatMap { $0.file == file && $0.bytes <= data.count ? $0.bytes : nil } ?? 0
                let lines = data.count > skip ? Self.pendingLines(data.dropFirst(skip)) : []
                for line in lines {
                    record.entries.append(Kept(seq: record.nextSeq, scope: line.scope, entry: line.entry))
                    record.nextSeq += 1
                }
                if let file, data.count > skip { record.fold = Fold(file: file, bytes: data.count) }
                if record.entries.count > Self.capacity {
                    record.entries.removeFirst(record.entries.count - Self.capacity)
                }
                result = body(&record)
                folded = file != nil
                return record == before && raw != nil ? nil : try Self.encoder.encode(record)
            }
            // The ring has the file's lines now: the file goes (a failure is retried at the next
            // fold, which skips what the ring already took).
            if folded { removePending() }
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return result
        }
    }

    private func removePending() {
        do {
            try FileManager.default.removeItem(at: pendingFile)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        } catch {
            Self.logger.error("diagnostics pending file not removed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// The pending file's bytes, and which file it is (inode and birth time, off Apple platforms inode
    /// and first line; nil when there is none), so a fold can tell a file it already took lines from.
    private static func readPending(_ url: URL) -> (Data, String?) {
        var info = stat()
        guard stat(url.path, &info) == 0, let data = try? Data(contentsOf: url) else { return (Data(), nil) }
        #if canImport(Darwin)
        let born = info.st_birthtimespec
        return (data, "\(info.st_ino)-\(born.tv_sec).\(born.tv_nsec)")
        #else
        // Only the package's tests run here. `stat` has no birth time, and the change time moves with
        // every append; the inode alone may be a new file's, so the file's first line tells them apart.
        return (data, "\(info.st_ino)-\(firstLineHash(data))")
        #endif
    }

    #if !canImport(Darwin)
    /// FNV-1a of the first line, which an append never changes (each line carries its entry's time).
    private static func firstLineHash(_ data: Data) -> UInt64 {
        data.prefix { $0 != UInt8(ascii: "\n") }.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }
    #endif

    /// The pending lines that decode, oldest first (a torn last line is skipped).
    private static func pendingLines(_ data: Data.SubSequence) -> [Pending] {
        data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Pending.self, from: Data($0)) }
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
        if !FileManager.default.fileExists(atPath: pendingDirectory.path) {
            try FileManager.default.createDirectory(at: pendingDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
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
