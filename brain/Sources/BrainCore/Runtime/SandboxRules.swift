import Foundation

/// The sandbox instance's limits (spec §3), compiled in: never options. An unknown or missing
/// role is the sandbox (`BrainRole.from(environment:)`), so these fail safe.
///
/// - no background or idle reads without a run (the owner's on-demand `checkPlugs` and location
///   search stay, under their usual cooldown and hourly budget);
/// - in a run, the map is read every 60 s in line and every 10 s near a deadline;
/// - Auto turns itself off 45 min after it was turned on (an `autoOff` request, source `brain`);
/// - a run ends 3 h after it started;
/// - no background password sign-in outside a run (the owner's "Sign in now" and the sign-in an
///   owner command needs still go).
public enum SandboxRules {
    public static let activeReadSeconds = 60
    public static let deadlineReadSeconds = 10
    public static let autoOnLimit: TimeInterval = 45 * 60
    public static let runLimit: TimeInterval = 3 * 3600
    /// The note on the brain's own `autoOff`.
    public static let autoExpiredNote = "Auto turned off after 45 min (sandbox limit)"
    /// Why the run ended at its limit.
    public static let runLimitReason = "the sandbox's 3 h run limit"

    /// The sandbox's run cadence (`RunCadence`), whatever the add-on options say.
    public static var runCadence: RunCadence {
        RunCadence(activeSeconds: activeReadSeconds, deadlineSeconds: deadlineReadSeconds)
    }

    /// Whether the loop may read with no run (idle reads).
    public static func allowsIdleReads(_ role: BrainRole) -> Bool { role != .sandbox }

    /// Whether a background password sign-in may go now.
    public static func allowsBackgroundSignIn(_ role: BrainRole, runActive: Bool) -> Bool {
        role != .sandbox || runActive
    }

    /// The run cadence for `role`: the add-on's for production, the sandbox's own otherwise.
    public static func cadence(_ role: BrainRole, configured: RunCadence) -> RunCadence {
        role == .sandbox ? runCadence : configured
    }

    /// Whether Auto, on since `since`, has reached its limit at `now`.
    static func autoExpired(since: Date, at now: Date) -> Bool {
        now.timeIntervalSince(since) >= autoOnLimit
    }

    /// Whether the run that started at `started` has reached its limit at `now`.
    static func runExpired(started: Date, at now: Date) -> Bool {
        now.timeIntervalSince(started) >= runLimit
    }
}
