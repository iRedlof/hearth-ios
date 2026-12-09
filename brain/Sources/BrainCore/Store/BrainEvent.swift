import Foundation

/// One thing the brain did or saw, kept by the event store (Task 4).
/// No case ever carries a secret: no password, email, session id or cookie value. Reasons and
/// notes are plain words written by the brain itself.
public enum BrainEvent: Sendable, Codable, Equatable {
    /// A password sign-in finished. `reason` says why it failed (nil when it succeeded).
    case login(ok: Bool, reason: String?)
    /// A host refused the session (HTTP 401). `sessionAge` is seconds since the session began.
    case logout(host: CpHost, sessionAge: TimeInterval)
    /// One ChargePoint call: its name, HTTP code (nil when no reply) and duration.
    case call(host: CpHost, name: String, code: Int?, ms: Int)
    /// One ChargePoint call refused by DataDome (a 403 whose body names datadome). Counted as a
    /// call and as "blocked", never as a logout.
    case callBlocked(host: CpHost, name: String, ms: Int)
    case requestReceived(id: UUID, source: String, command: String)
    case requestStep(id: UUID, label: String, detail: String?, tone: String)
    case requestFinished(id: UUID, outcome: String, note: String)
    case error(String)
    /// One push to APNs finished (`kind`: liveUpdate, liveStart, liveEnd or alert): sent, or failed
    /// with `note`. Counted as `pushes_sent` / `pushes_failed`. Never carries a token: the device
    /// is named by its last four characters.
    case push(kind: String, ok: Bool, note: String)
    /// The brain ended the open session itself (new sign-in details, Forget, a restart with none
    /// to keep). ChargePoint's own end is a `logout`.
    case sessionEnded(reason: SessionEndReason)
}
