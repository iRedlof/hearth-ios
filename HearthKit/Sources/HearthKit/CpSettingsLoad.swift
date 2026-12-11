import Foundation

/// The ChargePoint Settings page's load order (Codex P1 and the stand-in review on PR #90): first
/// ask whether Hearth Brain runs ChargePoint here, for at most `probeLimit`, then read through
/// exactly one path. In brain mode the phone's own read (`CpLiveSnapshot.fetch`, which runs
/// `CpOwnedRuntime.refresh` and Morning commute's `setAuto`) is never started. Until the path is
/// decided the page shows `Phase.checking`, with no control that touches ChargePoint.
public enum CpSettingsLoad {
    public enum Path: Sendable, Equatable { case brain, phone }

    /// What the page draws.
    public enum Phase: Sendable, Equatable {
        /// Home Assistant is set up and the probe has not answered: a neutral "Checking" state.
        case checking
        case phone
        case brain

        /// Whether the phone's own ChargePoint controls (sign-in, Auto, place search) may show.
        public var phoneControlsLive: Bool { self == .phone }
    }

    /// The longest the page waits for the probe. Past it the cached verdict decides: a probe with
    /// no answer keeps that verdict anyway. The probe itself keeps running and updates the cache.
    public static let probeLimit: Duration = .milliseconds(2500)

    /// The phase before and after the path is decided. Without Home Assistant there is no brain to
    /// ask, so the page is the phone's at once.
    public static func phase(probeNeeded: Bool, decided: Path?) -> Phase {
        switch decided {
        case .brain?: return .brain
        case .phone?: return .phone
        case nil: return probeNeeded ? .checking : .phone
        }
    }

    /// `decided` runs between the probe and the read, so the page can draw the right content and
    /// open a setup route only on the phone path. `sleep` is the limit's clock (tests pass their own).
    @MainActor @discardableResult
    public static func run(probe: @escaping @MainActor () async -> Void, limit: Duration = probeLimit,
                           sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                           runsOnBrain: () -> Bool, decided: (Path) -> Void,
                           phone: () async -> Void, brain: () async -> Void) async -> Path {
        await waitAtMost(limit, sleep: sleep, for: Task { @MainActor in await probe() })
        let path: Path = runsOnBrain() ? .brain : .phone
        decided(path)
        switch path {
        case .brain: await brain()
        case .phone: await phone()
        }
        return path
    }

    /// The probe alone, as Home runs it before its ChargePoint read (`CpHomeCheck`): returns when
    /// `probe` finishes or `limit` passes, whichever is first; the probe is not cancelled.
    public static func probe(_ probe: @escaping @Sendable () async -> Void, limit: Duration = probeLimit,
                             sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) async {
        await waitAtMost(limit, sleep: sleep, for: Task { await probe() })
    }

    /// Returns when `task` finishes or `limit` passes, whichever is first; `task` is not cancelled.
    private static func waitAtMost(_ limit: Duration, sleep: @escaping @Sendable (Duration) async -> Void,
                                   for task: Task<Void, Never>) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { await task.value; once.resume() }
            Task { await sleep(limit); once.resume() }
        }
    }

    /// Resumes its continuation the first time only (both racers call it, from any thread).
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func resume() {
            let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                defer { continuation = nil }
                return continuation
            }
            pending?.resume()
        }
    }
}
