import Foundation

/// Why an upload runs: the app came to the foreground, a background refresh ran, or the widget
/// already made a brain call (at most once per `widgetInterval`).
public enum CpPhoneDiagnosticsTrigger: String, Sendable {
    case foreground, backgroundRefresh, widget
}

/// What one run did.
public enum CpPhoneDiagnosticsUploadResult: Sendable, Equatable {
    /// This many entries are in the brain's journal (and deleted here).
    case uploaded(Int)
    /// Nothing of this account's to send (or no account signed in).
    case nothing
    /// A failure's wait, or the day's bytes, holds uploads off.
    case waiting
    /// Another upload (the app's or the widget's) is in flight.
    case busy
    /// The widget uploaded less than `widgetInterval` ago.
    case tooSoon
    /// The brain did not take the batch; everything is kept.
    case failed(HaBrainDiagnosticsReply)
}

/// Uploads the ring (`CpPhoneDiagnosticsStore`) to the brain, oldest first, in batches of at most
/// 200 entries and 64 KB (`CpPhoneDiagnosticBatch.first`), only the signed-in account's.
///
/// - Entries are deleted only after a 2xx. Anything else keeps them: a brain too old (404/501) or a
///   refused body waits a day, an outage (429, 503, no network) `retryLater`. One try per run:
///   never a loop.
/// - At most `CpPhoneDiagnosticPolicy.maxBytesPerDay` a day, counted on each attempt.
/// - The app and the widget extension never send the same entries: a run holds a lease in the
///   shared record while its batch is in flight.
public struct CpPhoneDiagnosticsUploader: Sendable {
    public static let widgetInterval: TimeInterval = 15 * 60
    public static let retryLater: TimeInterval = 15 * 60
    public static let retryNextDay: TimeInterval = 24 * 3600
    /// Longer than any one call (Home Assistant's 10 s timeout), so a killed process frees it.
    public static let lease: TimeInterval = 60
    /// Batches per run: a foreground drains a full ring (500) in three; the widget sends one.
    public static let batchesPerRun = 3

    public let store: CpPhoneDiagnosticsStore

    public init(store: CpPhoneDiagnosticsStore) {
        self.store = store
    }

    public func run(trigger: CpPhoneDiagnosticsTrigger, scope: String?, now: @Sendable () -> Date = Date.init,
                    send: (Data) async throws -> HaBrainDiagnosticsReply) async -> CpPhoneDiagnosticsUploadResult {
        guard let scope else { return .nothing }
        var uploaded = 0
        let batches = trigger == .widget ? 1 : Self.batchesPerRun
        for _ in 0..<batches {
            let claim: Claim
            switch claimBatch(trigger: trigger, scope: scope, at: now()) {
            case .ready(let ready): claim = ready
            case .stop(let result): return uploaded > 0 ? .uploaded(uploaded) : result
            }
            let reply: HaBrainDiagnosticsReply
            do {
                reply = try await send(claim.body)
            } catch {
                reply = .later
            }
            settle(claim, reply, at: now())
            guard case .accepted = reply else { return uploaded > 0 ? .uploaded(uploaded) : .failed(reply) }
            uploaded += claim.seqs.count
        }
        return uploaded > 0 ? .uploaded(uploaded) : .nothing
    }

    // MARK: - One batch

    struct Claim {
        let body: Data
        let seqs: Set<Int>
    }

    enum Step {
        case ready(Claim)
        case stop(CpPhoneDiagnosticsUploadResult)
    }

    /// Under the record's lock: the next batch and the lease, or why there is none.
    func claimBatch(trigger: CpPhoneDiagnosticsTrigger, scope: String, at now: Date) -> Step {
        let step = try? store.change { record -> Step in
            var upload = record.upload
            if let lease = upload.leaseUntil, lease > now, lease <= now + Self.lease { return .stop(.busy) }
            if let wait = upload.notBefore, wait > now { return .stop(.waiting) }
            if trigger == .widget, let last = upload.lastWidgetAttempt, now < last + Self.widgetInterval,
               now >= last {
                return .stop(.tooSoon)
            }
            let today = Calendar.current.startOfDay(for: now)
            if upload.dayStart != today {
                upload.dayStart = today
                upload.bytesToday = 0
            }
            let mine = record.entries.filter { $0.scope == scope }
            guard !mine.isEmpty else {
                record.upload = upload
                return .stop(.nothing)
            }
            let room = min(CpPhoneDiagnosticPolicy.maxBytesPerRequest,
                           CpPhoneDiagnosticPolicy.maxBytesPerDay - upload.bytesToday)
            let batch = CpPhoneDiagnosticBatch.first(of: mine.map(\.entry), limit: room)
            guard !batch.isEmpty, let body = try? CpPhoneDiagnosticBatch.encode(batch) else {
                record.upload = upload
                return .stop(.waiting)
            }
            upload.leaseUntil = now + Self.lease
            upload.bytesToday += body.count
            if trigger == .widget { upload.lastWidgetAttempt = now }
            record.upload = upload
            return .ready(Claim(body: body, seqs: Set(mine.prefix(batch.count).map(\.seq))))
        }
        // A record that cannot be written is not uploaded from (the lease could not be held).
        return step ?? .stop(.busy)
    }

    /// Under the lock: the lease freed; after a 2xx the sent entries deleted, else the wait set.
    func settle(_ claim: Claim, _ reply: HaBrainDiagnosticsReply, at now: Date) {
        _ = try? store.change { record in
            record.upload.leaseUntil = nil
            switch reply {
            case .accepted:
                record.entries.removeAll { claim.seqs.contains($0.seq) }
                record.upload.notBefore = nil
            case .tooOld, .refused:
                record.upload.notBefore = now + Self.retryNextDay
            case .later:
                record.upload.notBefore = now + Self.retryLater
            }
        }
    }
}
