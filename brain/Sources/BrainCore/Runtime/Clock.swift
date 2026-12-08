import CBrainClock
import Foundation

/// The brain's wall clock. Production uses `WallClock`; tests use a manual clock, so the runtime
/// never sleeps for real in a test.
public protocol BrainClock: Sendable {
    func now() -> Date
    /// Returns once `now()` has reached `deadline`. Throws `CancellationError` when the task is
    /// cancelled.
    func sleep(until deadline: Date) async throws
}

/// The system clock.
public struct WallClock: BrainClock {
    /// The longest single nap: the deadline is re-read against the clock at least this often, so
    /// a clock step is noticed within a minute.
    static let longestNap: TimeInterval = 60

    public init() {}

    public func now() -> Date { Date() }

    public func sleep(until deadline: Date) async throws {
        while true {
            let remaining = deadline.timeIntervalSince(Date())
            guard remaining > 0 else { return }
            try await Task.sleep(nanoseconds: UInt64(min(remaining, Self.longestNap) * 1_000_000_000))
        }
    }
}

/// Whether the system clock can be trusted yet. The sign-in machine's hourly cap depends on the
/// wall clock, so the runtime makes no ChargePoint call and no machine call until this says yes
/// (carry-forward item 4).
public protocol BrainClockSync: Sendable {
    /// The rule that shows the clock synchronized, or nil while it is not.
    func synchronizedBy() async -> ClockSyncRule?
}

/// Which rule passed the NTP gate (logged at boot).
public enum ClockSyncRule: String, Sendable {
    case timesyncMarker = "systemd-timesyncd marker"
    case kernel = "kernel clock error under 16 s"
    case saneFloor = "sane-clock floor (kernel could not be asked)"
}

/// Fixed values of the NTP gate.
public enum ClockSyncPolicy {
    /// systemd-timesyncd's flag file, written once it has synchronized the clock. Only visible
    /// when the host's `/run` is shared with the container.
    public static let timesyncMarker = "/run/systemd/timesync/synchronized"
    /// systemd's `ntp_synced()` limit: the kernel's maximum error must be below 16 s.
    public static let maxErrorMicroseconds = 16_000_000
    /// The sane-clock floor for when the kernel cannot be asked: a clock reading earlier than
    /// this is certainly wrong (it predates this code). Raise it with each release.
    public static let saneFloor = Date(timeIntervalSince1970: 1_796_083_200) // 2026-12-01T00:00:00Z
    /// How often the runtime asks again while the clock is not synchronized.
    public static let recheck: TimeInterval = 30
}

/// How the brain decides the clock is synchronized, in order:
/// 1. systemd-timesyncd's marker file exists (`/run/systemd/timesync/synchronized`).
/// 2. On Linux, the kernel's own answer, the same one `timedatectl show -p NTPSynchronized`
///    gives: `adjtimex` (read-only, unprivileged, and the container shares the host kernel)
///    reports a maximum error below 16 s. Whatever disciplines the HAOS host clock
///    (systemd-timesyncd, chrony) sets this when it syncs; an undisciplined clock reads 16 s.
/// 3. Fallback, when the kernel cannot be asked (`adjtimex` refused, or not Linux): the
///    sane-clock rule, `now >= ClockSyncPolicy.saneFloor`. This is weaker: a clock that is behind
///    but later than the floor passes. Only development machines (Darwin) are expected to use it.
public struct SystemClockSync: BrainClockSync {
    public init() {}

    public func synchronizedBy() async -> ClockSyncRule? {
        Self.decide(markerExists: FileManager.default.fileExists(atPath: ClockSyncPolicy.timesyncMarker),
                    kernelMaxError: brain_clock_max_error_us(), now: Date())
    }

    /// The rule above as a pure function. `kernelMaxError` is microseconds, or negative when the
    /// kernel could not be asked.
    static func decide(markerExists: Bool, kernelMaxError: Int, now: Date) -> ClockSyncRule? {
        if markerExists { return .timesyncMarker }
        if kernelMaxError >= 0 { return kernelMaxError < ClockSyncPolicy.maxErrorMicroseconds ? .kernel : nil }
        return now >= ClockSyncPolicy.saneFloor ? .saneFloor : nil
    }
}
