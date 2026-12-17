import Foundation
import HearthCore
import Hummingbird

// `POST /v1/phone/diagnostics` (0.3.26, phone scope only): the phone's own record, `{"entries":
// [CpPhoneDiagnostic]}` (HearthCore), into the journal of the account its `X-Hearth-Install` is
// bound to, as kind `phone`, source `phone`, each line's time the receive and the phone's time kept
// (`phoneAt`). At most `CpPhoneDiagnosticPolicy.maxEntriesPerRequest` entries and
// `maxBytesPerRequest` bytes (else 400 / 413). Each entry is decoded on its own: unknown fields are
// dropped, and one that is not an entry (a wrong type, an unknown kind, a time out of range, no
// name) is dropped and counted. Every text field is scrubbed again (`CpPhoneDiagnosticText`, then
// the journal's `Redactor`). Each account is held to `PhoneDiagnosticsLimits` (else 429, which
// the phone retries later; a refused body counts too): by account, so linking the phone again
// never resets it. An entry this phone already sent that day (its `seq`) is not written again
// (`duplicate`), so a batch sent twice is one set of lines. The journal itself caps the phone's
// lines a day (`JournalLimits`). It answers 200 `{"accepted", "dropped", "duplicate"}`; it makes no
// ChargePoint call.

/// How much one account's phones may upload.
public enum PhoneDiagnosticsLimits {
    /// Uploads per window per account.
    public static let requestsPerWindow = 12
    public static let window: TimeInterval = 600
    /// Bytes per day per account: a little over a phone's own 1 MB.
    public static let bytesPerDay = CpPhoneDiagnosticPolicy.maxBytesPerDay * 3 / 2
    /// Accounts followed at once; the longest quiet is forgotten past this.
    static let accounts = 64
    /// Entry ids remembered per account and day (past it, the oldest day's set starts over).
    static let seenPerDay = 20_000
    static let tooMany = "Too many diagnostics uploads; try again later"
}

/// Per account: its uploads in the current window and its bytes in the current day. In memory only
/// (a restart forgets it: at worst one more window's worth; the journal's own cap still holds).
actor PhoneDiagnosticsLimiter {
    private struct Use {
        var windowStart: Date
        var requests: Int
        var dayStart: Date
        var bytes: Int
    }

    private var uses: [AccountId: Use] = [:]

    /// Whether `account` may take an upload now, counted before its body is read (so a refused body, too
    /// large or malformed, still counts); and when it may, counts the request.
    func admit(_ account: AccountId, at now: Date) -> Bool {
        var use = current(account, at: now)
        let allowed = use.requests < PhoneDiagnosticsLimits.requestsPerWindow
            && use.bytes < PhoneDiagnosticsLimits.bytesPerDay
        if allowed { use.requests += 1 }
        keep(use, for: account)
        return allowed
    }

    /// Whether the day still has room for `bytes` more for `account` (and counts them when it has).
    func spend(_ account: AccountId, bytes: Int, at now: Date) -> Bool {
        var use = current(account, at: now)
        let allowed = use.bytes + bytes <= PhoneDiagnosticsLimits.bytesPerDay
        if allowed { use.bytes += bytes }
        keep(use, for: account)
        return allowed
    }

    /// The phone's use, with a window or a day that has passed (or a clock stepped back) started over.
    private func current(_ account: AccountId, at now: Date) -> Use {
        var use = uses[account] ?? Use(windowStart: now, requests: 0, dayStart: now, bytes: 0)
        if now >= use.windowStart + PhoneDiagnosticsLimits.window || now < use.windowStart {
            use.windowStart = now
            use.requests = 0
        }
        if now >= use.dayStart + 86_400 || now < use.dayStart {
            use.dayStart = now
            use.bytes = 0
        }
        return use
    }

    private func keep(_ use: Use, for account: AccountId) {
        uses[account] = use
        if uses.count > PhoneDiagnosticsLimits.accounts,
           let quiet = uses.min(by: { $0.value.windowStart < $1.value.windowStart })?.key {
            uses[quiet] = nil
        }
    }
}

/// The entries each account's journal already has, by `<phone id>:<epoch>:<seq>`: a batch sent
/// again (its answer was lost, or a lease ran out) is written once. Seeded from today's and
/// yesterday's journal the first time a day is seen, so neither a restart nor midnight (a batch of
/// 23:55 sent again at 00:05) forgets anything.
actor PhoneDiagnosticsSeen {
    private var seen: [AccountId: (day: String, keys: Set<String>)] = [:]

    /// A ring that started over (a new epoch) reuses seqs: the epoch is part of the key.
    static func key(phone: String, epoch: String?, seq: Int) -> String { "\(phone):\(epoch ?? "-"):\(seq)" }

    /// The keys of `keys` not seen yet that day (each counted once, also within `keys`), now seen.
    func fresh(_ keys: [String], account: AccountId, day: String,
               seed: @Sendable () async -> Set<String>) async -> Set<String> {
        if seen[account]?.day != day {
            let seeded = await seed()
            seen[account] = (day, seeded)
        }
        var known = seen[account]?.keys ?? []
        var new: Set<String> = []
        for key in keys where !known.contains(key) {
            known.insert(key)
            new.insert(key)
        }
        if known.count > PhoneDiagnosticsLimits.seenPerDay { known = new }
        seen[account] = (day, known)
        if seen.count > PhoneDiagnosticsLimits.accounts, let other = seen.keys.first(where: { $0 != account }) {
            seen[other] = nil
        }
        return new
    }
}

struct PhoneDiagnosticsReplyJSON: Encodable {
    let accepted: Int
    let dropped: Int
    let duplicate: Int
}

extension BrainAPI {
    func phoneDiagnostics(_ request: Request, _ unit: AccountUnit) async -> Response {
        guard let install = PhoneHeaders.install(request) else {
            return await refusal(.badRequest, PhoneHeaders.installRule)
        }
        let now = unit.runtime.clock.now()
        guard await diagnosticsLimiter.admit(unit.id, at: now) else {
            await log.info("Refused phone diagnostics on \(unit.id.rawValue): the phone is over its limit")
            return await refusal(.tooManyRequests, PhoneDiagnosticsLimits.tooMany)
        }
        let body: Data
        do {
            let buffer = try await request.body.collect(upTo: CpPhoneDiagnosticPolicy.maxBytesPerRequest)
            body = Data(buffer.readableBytesView)
        } catch let error as HTTPResponseError where error.status == .contentTooLarge {
            return await refusal(.contentTooLarge, InputRefusal.tooLarge.message)
        } catch {
            return await refusal(.badRequest, "The request body could not be read")
        }
        guard await diagnosticsLimiter.spend(unit.id, bytes: body.count, at: now) else {
            await log.info("Refused phone diagnostics on \(unit.id.rawValue): the phone is over its day's bytes")
            return await refusal(.tooManyRequests, PhoneDiagnosticsLimits.tooMany)
        }
        // `try?`: the decoder's error text may quote the body, which is never echoed or logged.
        guard let decoded = try? CpPhoneDiagnosticBatch.decode(body) else {
            return await refusal(.badRequest, "The body must be {\"entries\":[…]}")
        }
        guard decoded.count <= CpPhoneDiagnosticPolicy.maxEntriesPerRequest else {
            return await refusal(.badRequest, "At most \(CpPhoneDiagnosticPolicy.maxEntriesPerRequest) entries")
        }
        let kept = decoded.compactMap { $0?.validated(now: now) }
        let phone = host.phoneIds.id(install)
        let fresh = await freshEntries(kept, phone: phone, unit: unit, at: now)
        for entry in fresh { unit.runtime.journal.log(JournalEntry.phone(entry, receivedAt: now, phone: phone)) }
        return await json(.ok, PhoneDiagnosticsReplyJSON(accepted: fresh.count, dropped: decoded.count - kept.count,
                                                         duplicate: kept.count - fresh.count))
    }

    /// `entries` less the ones this account's journal already has from this phone today (by
    /// `seq`; an entry with none is always new), in order.
    private func freshEntries(_ entries: [CpPhoneDiagnostic], phone: String, unit: AccountUnit,
                              at now: Date) async -> [CpPhoneDiagnostic] {
        let keys = entries.compactMap { entry in
            entry.seq.map { PhoneDiagnosticsSeen.key(phone: phone, epoch: entry.epoch, seq: $0) }
        }
        guard !keys.isEmpty else { return entries }
        let journal = unit.runtime.journal
        let days = LocalDays(timeZone: timeZone)
        let yesterday = days.bounds(for: now).start - 1
        let fresh = await diagnosticsSeen.fresh(keys, account: unit.id, day: days.key(for: now)) {
            let lines = await journal.entries(onDayOf: yesterday) + journal.entries(onDayOf: now)
            return Set(lines.compactMap { line in
                guard line.kind == .phone, let device = line.device, let seq = line.phoneSeq else { return nil }
                return PhoneDiagnosticsSeen.key(phone: device, epoch: line.phoneEpoch, seq: seq)
            })
        }
        var written: Set<String> = []
        return entries.filter { entry in
            guard let seq = entry.seq else { return true }
            let key = PhoneDiagnosticsSeen.key(phone: phone, epoch: entry.epoch, seq: seq)
            return fresh.contains(key) && written.insert(key).inserted
        }
    }
}

extension JournalEntry {
    /// A phone entry's journal line: received `receivedAt`, the phone's own times kept.
    /// `phone` is the phone's opaque id (`PhoneIds`), never its install id.
    static func phone(_ entry: CpPhoneDiagnostic, receivedAt t: Date, phone: String? = nil) -> JournalEntry {
        JournalEntry(t: t, kind: .phone).with {
            $0.source = PhoneDiagnosticsSource.phone
            $0.device = phone
            $0.phoneSeq = entry.seq
            $0.phoneEpoch = entry.epoch
            $0.phoneEvent = entry.kind.rawValue
            $0.name = entry.name
            $0.surface = entry.surface
            $0.outcome = entry.outcome
            $0.code = entry.code
            $0.note = entry.message
            $0.ms = entry.ms
            $0.http = entry.http
            $0.why = entry.reason
            $0.drawn = entry.state
            $0.app = entry.version
            $0.hasToken = entry.hasToken
            $0.phoneAt = entry.t
            $0.tapAt = entry.tapAt
            $0.ringAt = entry.ringAt
        }
    }
}

/// The source a phone line names (not a request source: the phone sends no command here).
enum PhoneDiagnosticsSource {
    static let phone = "phone"
}
