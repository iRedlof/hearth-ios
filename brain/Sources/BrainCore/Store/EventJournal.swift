import Foundation

/// The limits of an account's event journal.
public enum JournalPolicy {
    /// Days of files kept: today and the 13 before it.
    public static let retentionDays = 14
    /// A day's file stops taking the brain's lines past this (one "full" line is written, then they
    /// are dropped until the next day); the phone's lines have their own quarter on top, so a file
    /// can reach 20 MB (`JournalLimits`). A busy day is well under 1 MB.
    public static let maxBytesPerDay = 16 * 1024 * 1024
    /// `GET /v1/accounts/{id}/events?limit=`: the accepted range and the default.
    public static let viewLimit = 1...100
    public static let defaultViewLimit = 50
    /// Requests remembered between their receive and their end, for the end's line (its
    /// command, source and time); the oldest is forgotten past this.
    static let openRequests = 200
    /// Lines waiting to be written at most; past it new lines are dropped and counted (the next
    /// batch says how many), so a stalled disk can never grow the brain's memory.
    static let inboxLimit = 10_000
    /// The journal's directory inside the account's (`accounts/<id>/events/`).
    public static let directoryName = "events"
    static let filePrefix = "events-"
    static let fileSuffix = ".jsonl"
}

/// A journal's byte caps per day file: the brain's own lines, and the phone's lines (kind `phone`,
/// 0.3.26), each counted on their own. Past its cap the phone's lines are dropped; the brain's are
/// held to `maxBytesPerDay` whatever the phone wrote, so a phone can never crowd them out. A day
/// file can therefore reach `maxBytesPerDay + maxPhoneBytesPerDay` (16 + 4 MB = 20 MB).
public struct JournalLimits: Sendable {
    public let maxBytesPerDay: Int
    public let maxPhoneBytesPerDay: Int

    public init(maxBytesPerDay: Int, maxPhoneBytesPerDay: Int) {
        self.maxBytesPerDay = maxBytesPerDay
        self.maxPhoneBytesPerDay = maxPhoneBytesPerDay
    }

    public static let standard = JournalLimits(maxBytesPerDay: JournalPolicy.maxBytesPerDay,
                                               maxPhoneBytesPerDay: JournalPolicy.maxBytesPerDay / 4)
}

/// What a journal read returns: the lines from `since` on, oldest first.
public struct JournalPage: Sendable, Equatable {
    public let entries: [JournalEntry]
    /// When there are more lines after these: the `since` of the next page (the time of the first
    /// line not returned).
    public let next: Date?
}

/// An account's durable event journal (owner, 2026-12-16: "log every request, so when I report a
/// problem we can trace exactly what happened"): one JSON line per event (`JournalEntry`) in
/// `accounts/<id>/events/events-<yyyy-MM-dd>.jsonl`, a file per local day (the HA time zone),
/// the last `JournalPolicy.retentionDays` days kept.
///
/// - `log` never waits and never throws: callers anywhere (a `didSet`, the transport, another
///   actor) hand it a line, and the lines are written in the order they were logged.
/// - Each line's text fields (note, label, why, the waitlist states, the host, a phone line's) are scrubbed by
///   `Redactor` with the brain's `SecretRegistry` before it is written, on top of `JournalEntry`
///   carrying no secret field.
/// - The files and their directory are owner-only (0600 / 0700). A missing account directory is
///   never recreated (the account was removed): its lines are dropped.
/// - A write that fails is dropped (the journal is a trace, never a reason to stop the brain).
public final class EventJournal: Sendable {
    public let directory: URL
    private let writer: JournalWriter
    private let files: JournalFiles
    private let inbox = JournalInbox()

    public init(directory: URL, timeZone: TimeZone, secrets: SecretRegistry, limits: JournalLimits = .standard) {
        self.directory = directory
        let days = LocalDays(timeZone: timeZone)
        files = JournalFiles(directory: directory, days: days)
        writer = JournalWriter(directory: directory, days: days, secrets: secrets, limits: limits)
    }

    /// Queues `entry` (its `seq` is set here, in call order) and starts a write if none is running.
    public func log(_ entry: JournalEntry) {
        guard inbox.put(entry) else { return }
        Task { [writer, inbox] in await writer.drain(inbox) }
    }

    /// Returns once every line logged before the call is written (tests, and before a read).
    public func flush() async {
        await writer.drain(inbox)
    }

    // Reads run on a utility dispatch queue, never on Swift's cooperative pool (a read may
    // decode megabytes), and read the files directly: a line still being appended is skipped.

    /// The lines from `since` (inclusive) on, oldest first, at most `limit`.
    public func entries(since: Date, limit: Int) async -> JournalPage {
        await flush()
        let files = self.files
        return await JournalFiles.offPool { files.read(since: since, limit: limit) }
    }

    /// The newest lines first, at most `limit`, older than the line `before` names when given.
    /// A `before` that names no line (malformed, or pruned) is the end of the history: no lines.
    public func newest(before: String?, limit: Int) async -> [JournalEntry] {
        await flush()
        let files = self.files
        return await JournalFiles.offPool { files.readNewest(before: before, limit: limit) }
    }

    /// Whether the journal has a file for the local day containing `day` (one cheap file check,
    /// no read): the self-check skips a day with none without queueing a read.
    public func hasDay(_ day: Date) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(
            JournalWriter.fileName(files.days.key(for: day))).path)
    }

    /// The lines of the local day containing `day`, oldest first (the daily self-check).
    public func entries(onDayOf day: Date) async -> [JournalEntry] {
        await flush()
        let files = self.files
        return await JournalFiles.offPool { files.read(day: day) }
    }

    /// Deletes the files older than the retention (also done whenever a new day's file opens).
    public func prune(at now: Date) async {
        await writer.prune(at: now)
    }

    /// Writes what is queued (the brain is stopping, or the account is being removed).
    public func close() async {
        await flush()
        await writer.close()
    }
}

/// The lines logged and not yet written, in order. Thread-safe.
///
/// Each line gets its id and `seq` here. A request's steps and end are given its command and
/// source, and its end the time since it was received, from the request's own line.
final class JournalInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [JournalEntry] = []
    private var seq = 0
    private var draining = false
    private var open: [String: JournalEntry] = [:]
    private var openOrder: [String] = []
    private var dropped = 0

    /// Queues one line; true when no drain is running (the caller starts one).
    func put(_ entry: JournalEntry) -> Bool {
        lock.withLock {
            seq += 1
            guard waiting.count < JournalPolicy.inboxLimit else {
                dropped += 1
                return false
            }
            let line = withRequest(entry).with {
                $0.seq = seq
                $0.id = JournalID.make(at: entry.t)
            }
            waiting.append(line)
            guard !draining else { return false }
            draining = true
            return true
        }
    }

    /// `entry` with what its request's own line said. Called under the lock.
    private func withRequest(_ entry: JournalEntry) -> JournalEntry {
        guard let request = entry.request else { return entry }
        switch entry.kind {
        case .request:
            if open[request] == nil { openOrder.append(request) }
            open[request] = entry
            if openOrder.count > JournalPolicy.openRequests { open[openOrder.removeFirst()] = nil }
            return entry
        case .requestStep, .requestDone:
            guard let received = open[request] else { return entry }
            if entry.kind == .requestDone {
                open[request] = nil
                openOrder.removeAll { $0 == request }
            }
            return entry.with {
                $0.command = $0.command ?? received.command
                $0.source = $0.source ?? received.source
                if entry.kind == .requestDone {
                    $0.ms = max(0, Int((entry.t.timeIntervalSince(received.t) * 1000).rounded()))
                }
            }
        default:
            return entry
        }
    }

    /// Everything waiting; empty when nothing is (and the drain is over).
    func take() -> [JournalEntry] {
        lock.withLock {
            var taken = waiting
            waiting = []
            if dropped > 0, let first = taken.first {
                taken.insert(JournalEntry(t: first.t, kind: .journal).with {
                    $0.id = JournalID.make(at: first.t)
                    $0.note = "\(dropped) lines were dropped: the journal could not keep up"
                }, at: 0)
                dropped = 0
            }
            if taken.isEmpty { draining = false }
            return taken
        }
    }
}

/// The journal's files: written and read one at a time. No file stays open between batches (a
/// brain of several accounts never holds a descriptor per account): each batch is appended with
/// one open, write and close per day file.
actor JournalWriter {
    private let directory: URL
    private let days: LocalDays
    private let secrets: SecretRegistry
    private let limits: JournalLimits
    private var rules = RedactionRules(secrets: [])
    /// One drain at a time, in call order.
    private var order = FIFOGate()
    /// The day file lines go to now: its size, the part of it that is the phone's lines, and
    /// whether the brain's lines or the phone's reached their caps (`limits`).
    private var current: DayFile?
    private let encoder = JournalCoding.encoder()

    struct DayFile {
        let day: String
        var bytes: Int
        var phoneBytes: Int
        var full: Bool
        var phoneFull: Bool
    }

    /// How a phone line is told apart in a written file (keys are sorted, so this is exact).
    static let phoneMarker = Data(#""kind":"phone""#.utf8)

    init(directory: URL, days: LocalDays, secrets: SecretRegistry, limits: JournalLimits) {
        self.directory = directory
        self.days = days
        self.secrets = secrets
        self.limits = limits
    }

    /// Writes whatever `inbox` holds until it is empty, one drain at a time (`order`), so lines
    /// are never reordered. Each batch is taken first and the secrets fetched after, so every
    /// secret registered before a line was logged is scrubbed from it.
    func drain(_ inbox: JournalInbox) async {
        if !order.claim() { await withCheckedContinuation { order.wait($0) } }
        defer { order.leave() }
        while true {
            let batch = inbox.take()
            if batch.isEmpty { return }
            let latest = await secrets.all()
            if latest != rules.source { rules = RedactionRules(secrets: latest) }
            var buffer = Data()
            for entry in batch { append(entry, to: &buffer) }
            write(&buffer)
        }
    }

    private func append(_ entry: JournalEntry, to buffer: inout Data) {
        guard let encoded = try? encoder.encode(scrubbed(entry)) else {
            return // Every field is plain data: unreachable.
        }
        let day = days.key(for: entry.t)
        // A new day: what is buffered goes to the day before's file first. A line stamped on an
        // earlier day than the current file's (a call that began just before midnight and ended
        // after it, or a clock stepped back) goes in the current file: a past day is never
        // reopened, and the line is never dropped.
        if let current, day > current.day {
            write(&buffer)
            self.current = nil
        }
        guard var file = currentFile(for: day, at: entry.t) else { return }
        var data = encoded + Data("\n".utf8)
        if entry.kind == .phone {
            // The phone's part of the day: past it, its lines are dropped (once noted), and they
            // never count against the brain's own.
            guard !file.phoneFull else { return }
            if file.phoneBytes + data.count > limits.maxPhoneBytesPerDay {
                file.phoneFull = true
                current = file
                append(Self.note(entry, "the phone's lines reached their part of this day; later ones are dropped"),
                       to: &buffer)
                return
            }
            file.phoneBytes += data.count
        } else {
            guard !file.full else { return }
            if file.bytes - file.phoneBytes + data.count > limits.maxBytesPerDay {
                file.full = true
                data = (try? encoder.encode(Self.note(entry, "this day's journal is full; later lines are dropped")))
                    .map { $0 + Data("\n".utf8) } ?? Data()
            }
        }
        buffer.append(data)
        file.bytes += data.count
        current = file
    }

    /// The journal's own note in `entry`'s place (its time, seq and id).
    private static func note(_ entry: JournalEntry, _ text: String) -> JournalEntry {
        JournalEntry(t: entry.t, kind: .journal).with {
            $0.seq = entry.seq
            $0.id = entry.id
            $0.note = text
        }
    }

    /// `entry` with every text field scrubbed (`Redactor`). The other fields are fixed words,
    /// numbers, times and brain-made ids, which hold nothing to scrub; scrubbing only the text
    /// keeps the cost off the lines that have none (most calls and pushes).
    private func scrubbed(_ entry: JournalEntry) -> JournalEntry {
        func scrub(_ text: String?) -> String? { text.map { Redactor.scrub($0, rules: rules) } }
        return entry.with {
            $0.note = scrub($0.note)
            $0.label = scrub($0.label)
            $0.why = scrub($0.why)
            $0.from = scrub($0.from)
            $0.to = scrub($0.to)
            $0.host = scrub($0.host)
            $0.outcome = scrub($0.outcome)
            $0.name = scrub($0.name)
            $0.surface = scrub($0.surface)
            $0.code = scrub($0.code)
            $0.drawn = scrub($0.drawn)
            $0.app = scrub($0.app)
        }
    }

    /// The current day file, or `day`'s when there is none (pruning old days as it starts). A file
    /// already there (a restart) is read once for the phone's part of it.
    private func currentFile(for day: String, at time: Date) -> DayFile? {
        if let current { return current }
        guard ensureDirectory() else { return nil }
        let url = directory.appendingPathComponent(Self.fileName(day))
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        let bytes = size?.intValue ?? 0
        let phoneBytes = bytes == 0 ? 0 : JournalFiles.lines(url)
            .filter { $0.range(of: Self.phoneMarker) != nil }.reduce(0) { $0 + $1.count + 1 }
        current = DayFile(day: day, bytes: bytes, phoneBytes: phoneBytes,
                          full: bytes - phoneBytes >= limits.maxBytesPerDay,
                          phoneFull: phoneBytes >= limits.maxPhoneBytesPerDay)
        pruneFiles(at: time)
        return current
    }

    /// Appends `buffer` to the current day file (made 0600 when missing) and empties it. A file
    /// that cannot be made or written drops the lines: the journal never stops the brain.
    private func write(_ buffer: inout Data) {
        defer { buffer = Data() }
        guard let current, !buffer.isEmpty else { return }
        let url = directory.appendingPathComponent(Self.fileName(current.day))
        let files = FileManager.default
        if !files.fileExists(atPath: url.path),
           !files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: buffer)
        } catch {
            // Dropped, as above.
        }
    }

    /// The journal's directory, made (0700) inside the account's when missing; never the account's own.
    private func ensureDirectory() -> Bool {
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        if files.fileExists(atPath: directory.path, isDirectory: &isDirectory) { return isDirectory.boolValue }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
            return true
        } catch {
            return false
        }
    }

    func prune(at now: Date) {
        pruneFiles(at: now)
    }

    /// Deletes every day's file older than the retention, counting today.
    private func pruneFiles(at now: Date) {
        let oldest = days.key(for: oldestKept(at: now))
        if let current, current.day < oldest { self.current = nil }
        for (day, url) in JournalFiles(directory: directory, days: days).dayFiles()
            where day < oldest && day != current?.day {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Local midnight of the oldest day kept.
    private func oldestKept(at now: Date) -> Date {
        var start = days.bounds(for: now).start
        for _ in 1..<JournalPolicy.retentionDays {
            start = days.bounds(for: start - 1).start
        }
        return start
    }

    /// Nothing stays open between batches: the next line starts from its own day.
    func close() {
        current = nil
    }

    static func fileName(_ day: String) -> String { JournalPolicy.filePrefix + day + JournalPolicy.fileSuffix }
}

/// An event's id: `<ms since 1970>-<8 hex>`. The time names the day file a cursor is in, so a
/// page needs no scan of the whole journal.
enum JournalID {
    static func make(at t: Date) -> String {
        let ms = Int64((t.timeIntervalSince1970 * 1000).rounded(.down))
        return "\(ms)-" + String(format: "%08x", UInt32.random(in: .min ... .max))
    }

    /// The time an id was made for; nil for anything else.
    static func time(_ id: String) -> Date? {
        let parts = id.split(separator: "-")
        guard parts.count == 2, parts[1].count == 8, parts[1].allSatisfy(\.isHexDigit),
              let ms = Int64(parts[0]), ms >= 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }
}

/// Reading the journal's day files (value type: any thread). Every read decodes lazily, newest
/// or oldest first as asked, and stops at its limit.
struct JournalFiles: Sendable {
    let directory: URL
    let days: LocalDays

    /// Runs `body` on a utility queue, off Swift's cooperative pool.
    static func offPool<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: body()) }
        }
    }

    /// The day files, oldest first.
    func dayFiles() -> [(day: String, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name -> (String, URL)? in
            guard name.hasPrefix(JournalPolicy.filePrefix), name.hasSuffix(JournalPolicy.fileSuffix) else { return nil }
            let day = String(name.dropFirst(JournalPolicy.filePrefix.count).dropLast(JournalPolicy.fileSuffix.count))
            return (day, directory.appendingPathComponent(name))
        }
        .sorted { $0.0 < $1.0 }
    }

    func read(since: Date, limit: Int) -> JournalPage {
        // A line is in the file of its own local day or a later one (a line stamped before
        // midnight and written after it): from the day before `since`'s on.
        let first = days.key(for: days.bounds(for: since).start - 1)
        let decoder = JournalCoding.decoder()
        var found: [JournalEntry] = []
        for (day, url) in dayFiles() where day >= first {
            for raw in Self.lines(url) {
                guard let entry = try? decoder.decode(JournalEntry.self, from: raw), entry.t >= since else { continue }
                if found.count == limit { return JournalPage(entries: found, next: entry.t) }
                found.append(entry)
            }
        }
        return JournalPage(entries: found, next: nil)
    }

    func read(day: Date) -> [JournalEntry] {
        let key = days.key(for: day)
        guard let url = dayFiles().first(where: { $0.day == key })?.url else { return [] }
        let decoder = JournalCoding.decoder()
        return Self.lines(url).compactMap { try? decoder.decode(JournalEntry.self, from: $0) }
    }

    /// Newest first. With `before`, only the files from the cursor's day on are searched for it
    /// (by bytes, nothing decoded), and the page starts just below it; a cursor found nowhere
    /// (malformed, or pruned) is the end: no lines.
    func readNewest(before: String?, limit: Int) -> [JournalEntry] {
        var files = dayFiles()
        var start: (file: Int, line: Int)?
        if let before {
            guard let time = JournalID.time(before) else { return [] }
            let key = days.key(for: time)
            let needle = Data("\"id\":\"\(before)\"".utf8)
            // Its own day's file, else the next (a line stamped before midnight, written after). A
            // line written in a later day's file (a clock stepped back) is not found: the page ends.
            for index in files.indices where files[index].day >= key {
                let raw = Self.lines(files[index].url)
                if let line = raw.lastIndex(where: { $0.range(of: needle) != nil }) {
                    start = (index, line)
                    break
                }
                if files[index].day > key { break }
            }
            guard start != nil else { return [] }
            files = Array(files.prefix(start!.file + 1))
        }
        let decoder = JournalCoding.decoder()
        var found: [JournalEntry] = []
        for index in files.indices.reversed() {
            var raw = Self.lines(files[index].url)
            if let start, start.file == index { raw = Array(raw.prefix(start.line)) }
            for line in raw.reversed() {
                guard let entry = try? decoder.decode(JournalEntry.self, from: line) else { continue }
                found.append(entry)
                if found.count == limit { return found }
            }
        }
        return found
    }

    /// The file's lines, undecoded; a line that does not parse is skipped when decoded.
    static func lines(_ url: URL) -> [Data] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return data.split(separator: UInt8(ascii: "\n"))
    }
}

/// How a line is written and read.
enum JournalCoding {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(JournalTime.style))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = try? Date(text, strategy: JournalTime.style) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "time"))
            }
            return date
        }
        return decoder
    }
}

/// The journal's times: UTC ISO 8601 with milliseconds (`2026-12-16T17:30:29.123Z`).
enum JournalTime {
    static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)
}
