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
// the journal's `Redactor`). Each phone is held to `PhoneDiagnosticsLimits` (else 429, which the
// phone retries later; a refused body counts too). It answers 200 `{"accepted", "dropped"}`; it makes no ChargePoint call.

/// How much one phone may upload.
public enum PhoneDiagnosticsLimits {
    /// Uploads per window per phone.
    public static let requestsPerWindow = 12
    public static let window: TimeInterval = 600
    /// Bytes per day per phone: a little over the phone's own 1 MB.
    public static let bytesPerDay = CpPhoneDiagnosticPolicy.maxBytesPerDay * 3 / 2
    /// Phones followed at once; the longest quiet is forgotten past this.
    static let phones = 64
    static let tooMany = "Too many diagnostics uploads; try again later"
}

/// Per phone: its uploads in the current window and its bytes in the current day. In memory only
/// (a restart forgets it: at worst one more window's worth).
actor PhoneDiagnosticsLimiter {
    private struct Use {
        var windowStart: Date
        var requests: Int
        var dayStart: Date
        var bytes: Int
    }

    private var uses: [UUID: Use] = [:]

    /// Whether `install` may upload now, counted before its body is read (so a refused body, too
    /// large or malformed, still counts); and when it may, counts the request.
    func admit(_ install: UUID, at now: Date) -> Bool {
        var use = current(install, at: now)
        let allowed = use.requests < PhoneDiagnosticsLimits.requestsPerWindow
            && use.bytes < PhoneDiagnosticsLimits.bytesPerDay
        if allowed { use.requests += 1 }
        keep(use, for: install)
        return allowed
    }

    /// Whether the day still has room for `bytes` more from `install` (and counts them when it has).
    func spend(_ install: UUID, bytes: Int, at now: Date) -> Bool {
        var use = current(install, at: now)
        let allowed = use.bytes + bytes <= PhoneDiagnosticsLimits.bytesPerDay
        if allowed { use.bytes += bytes }
        keep(use, for: install)
        return allowed
    }

    /// The phone's use, with a window or a day that has passed (or a clock stepped back) started over.
    private func current(_ install: UUID, at now: Date) -> Use {
        var use = uses[install] ?? Use(windowStart: now, requests: 0, dayStart: now, bytes: 0)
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

    private func keep(_ use: Use, for install: UUID) {
        uses[install] = use
        if uses.count > PhoneDiagnosticsLimits.phones,
           let quiet = uses.min(by: { $0.value.windowStart < $1.value.windowStart })?.key {
            uses[quiet] = nil
        }
    }
}

struct PhoneDiagnosticsReplyJSON: Encodable {
    let accepted: Int
    let dropped: Int
}

extension BrainAPI {
    func phoneDiagnostics(_ request: Request, _ unit: AccountUnit) async -> Response {
        guard let install = PhoneHeaders.install(request) else {
            return await refusal(.badRequest, PhoneHeaders.installRule)
        }
        let now = unit.runtime.clock.now()
        guard await diagnosticsLimiter.admit(install, at: now) else {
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
        guard await diagnosticsLimiter.spend(install, bytes: body.count, at: now) else {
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
        for entry in kept { unit.runtime.journal.log(JournalEntry.phone(entry, receivedAt: now)) }
        return await json(.ok, PhoneDiagnosticsReplyJSON(accepted: kept.count, dropped: decoded.count - kept.count))
    }
}

extension JournalEntry {
    /// A phone entry's journal line: received `receivedAt`, the phone's own times kept.
    static func phone(_ entry: CpPhoneDiagnostic, receivedAt t: Date) -> JournalEntry {
        JournalEntry(t: t, kind: .phone).with {
            $0.source = PhoneDiagnosticsSource.phone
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
