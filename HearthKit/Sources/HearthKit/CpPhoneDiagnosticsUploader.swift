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
/// - The app and the widget extension never send the same entries while a batch is in flight: a
///   run holds a lease (with its own token) in the shared record. A lease that ran out (a process
///   killed mid-send) may be taken again; the entries then carry their `seq`, so the brain writes
///   each once, and the late settle frees only its own lease.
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
        /// The lease this claim holds: its settle frees the lease only while it is still this one.
        let token: UUID
        /// The ring its seqs count in: a ring that started over meanwhile loses nothing to it.
        let epoch: UUID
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
            // Each entry carries its `seq` and the ring's epoch: the brain writes an entry it
            // already has once, and never takes a ring that started over for a re-send.
            let batch = CpPhoneDiagnosticBatch.first(of: mine.map { kept in
                var entry = kept.entry
                entry.seq = kept.seq
                entry.epoch = record.epoch.uuidString.lowercased()
                return entry
            }, limit: room)
            guard !batch.isEmpty, let body = try? CpPhoneDiagnosticBatch.encode(batch) else {
                record.upload = upload
                return .stop(.waiting)
            }
            let token = UUID()
            upload.leaseUntil = now + Self.lease
            upload.leaseToken = token
            upload.bytesToday += body.count
            if trigger == .widget { upload.lastWidgetAttempt = now }
            record.upload = upload
            return .ready(Claim(body: body, seqs: Set(mine.prefix(batch.count).map(\.seq)), token: token, epoch: record.epoch))
        }
        // A record that cannot be written is not uploaded from (the lease could not be held).
        return step ?? .stop(.busy)
    }

    /// Under the lock: after a 2xx the sent entries deleted (whichever claim holds the lease now,
    /// and only while the ring is the one they were sent from: same epoch);
    /// then, only while the lease is still this claim's (it may have run out and been taken by
    /// another run), the lease freed and the wait set.
    func settle(_ claim: Claim, _ reply: HaBrainDiagnosticsReply, at now: Date) {
        _ = try? store.change { record in
            if case .accepted = reply, record.epoch == claim.epoch {
                record.entries.removeAll { claim.seqs.contains($0.seq) }
            }
            guard record.upload.leaseToken == claim.token else { return }
            record.upload.leaseUntil = nil
            record.upload.leaseToken = nil
            switch reply {
            case .accepted:
                record.upload.notBefore = nil
            case .tooOld, .refused:
                record.upload.notBefore = now + Self.retryNextDay
            case .later:
                record.upload.notBefore = now + Self.retryLater
            }
        }
    }
}
