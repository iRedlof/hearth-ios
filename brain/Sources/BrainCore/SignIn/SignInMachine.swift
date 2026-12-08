import Foundation

/// The ChargePoint hosts the brain talks to. Each host's 401 is its own kind of logout (spec §5.2).
public enum CpHost: String, Sendable, Codable {
    case map, account, portal, login
}

/// What the dashboard shows about the ChargePoint sign-in.
public enum SignInHealth: String, Sendable, Codable {
    case signedIn, signingIn, retrying, rejected, blocked, capped, noCredentials
}

/// Names one password sign-in. The runtime hands it back with the sign-in's result, so a late
/// result from an attempt the machine no longer wants can be told apart and discarded.
public struct SignInAttemptID: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
}

/// What the runtime must do after any call into `SignInMachine`.
///
/// The runtime keeps **one** sign-in timer and never signs in on it directly: when it fires, the
/// runtime calls `scheduledSignInDue(at:)` and does what that returns. So a timer that is early,
/// late or no longer wanted is harmless.
/// Only `signInAt` and `alertAndSignInAt` change the timer. Every other case keeps it as it is
/// (a kept timer that is no longer wanted gets `.none` from `scheduledSignInDue(at:)`).
/// - `signInNow(attempt:)`: start one password sign-in now; report it with
///   `result(_:attempt:at:)` using this attempt id. Keeps the timer.
/// - `signInAt(date)`: set the timer to `date`, replacing any earlier one.
/// - `alertAndSignInAt(text, date)`: tell the owner `text` now (time-sensitive push), and set the
///   timer to `date`, replacing any earlier one.
/// - `alert(text)`: tell the owner `text` now. No sign-in follows. Keeps the timer.
/// - `signInWhenAccountNeeded`: the account host lapsed; call `accountCallDue(at:)` before the
///   next call that needs the account host. Keeps the timer.
/// - `discardResult`: the result belonged to an attempt that is no longer wanted (superseded,
///   timed out, lost to a clock step or its credentials forgotten). Drop its session and cookies;
///   change nothing else. Keeps the timer.
/// - `none`: nothing new. Keeps the timer.
public enum SignInAction: Equatable, Sendable {
    case signInNow(attempt: SignInAttemptID)
    case signInAt(Date)
    case alertAndSignInAt(String, Date)
    case alert(String)
    case signInWhenAccountNeeded
    case discardResult
    case none

    /// The attempt to start now, for `.signInNow`.
    public var attempt: SignInAttemptID? {
        if case .signInNow(let attempt) = self { attempt } else { nil }
    }

    /// The time to set the sign-in timer to, for `.signInAt` and `.alertAndSignInAt`.
    public var scheduledFor: Date? {
        switch self {
        case .signInAt(let date), .alertAndSignInAt(_, let date): date
        default: nil
        }
    }
}

/// Fixed values of the sign-in manager (plan "Global Constraints", spec §5.2).
public enum SignInPolicy {
    /// Waits after the 1st, 2nd and 3rd failure in a row. Later failures reuse the last one.
    public static let retryDelays: [TimeInterval] = [20, 90, 600]
    /// The alert goes out once, on this failure in a row.
    public static let alertAfterFailures = 3
    /// At most `hourlyCap` password sign-ins start in any rolling `capWindow`. The window is
    /// half-open, (T − capWindow, T]: a sign-in exactly one hour after the oldest one is allowed.
    public static let hourlyCap = 5
    public static let capWindow: TimeInterval = 3600
    /// A sign-in without a result after this long is treated as lost (the login call's own
    /// timeout is 20 s), so a lost result can never wedge the machine.
    public static let attemptTimeout: TimeInterval = 60
    /// A backward clock step smaller than this (NTP slew, jitter) does not lose a running sign-in.
    public static let clockStepTolerance: TimeInterval = 5
    public static let failingAlert = "ChargePoint sign-in is failing — use the ChargePoint app"
    public static let rejectedAlert = "Sign-in rejected — update the password"
    public static let cappedNote = "Sign-in paused — 5 sign-ins in the last hour"
    public static let blockedReason = "blocked by DataDome"
    public static let interruptedReason = "interrupted by a restart"
}

/// The sign-in manager as a pure state machine: no I/O and no clock (every call takes `at`).
///
/// Runtime contract:
/// - Persist the machine after every call and before acting on its action, so a sign-in that
///   starts is counted even if the brain then crashes. `pending` events are not persisted: drain
///   them into the event store after each call.
/// - After a restart (and on first boot), call `resume(at:)`.
/// - Act on every `SignInAction` as documented there.
/// - Call `credentialsChanged(at:)` only when the stored credentials actually changed, never on
///   every boot or options reload: it restarts the ladder and starts a sign-in.
/// - Never replace a corrupt or unreadable state file with a fresh `SignInMachine` that loses the
///   attempt history: the hourly cap depends on it.
/// - The machine runs on the wall clock only. On a device without a real-time clock that boots
///   before NTP, a clock step can briefly allow up to 2x the cap, so wait for a sane clock
///   (year 2026 or later) before the first sign-in after boot.
///
/// It never holds a secret. A `.signedIn` result's session and cookies belong to the runtime;
/// the machine only notes when the session began.
public struct SignInMachine: Sendable, Codable, Equatable {
    public private(set) var health: SignInHealth
    /// When the current session began (nil when unknown or ended).
    public private(set) var sessionStartedAt: Date?
    /// When the waiting sign-in is due (for display); nil when none waits. The runtime's timer
    /// comes from the actions, not from this.
    public private(set) var nextSignInAt: Date?
    /// Events for the event store, oldest first. Not persisted.
    public private(set) var pending: [BrainEvent] = []
    /// The sign-in that has started and has no result yet.
    private var running: Running?
    /// Real start times of sign-ins, counted toward the hourly cap.
    private var attempts: [Date] = []
    /// Failed or blocked sign-ins in a row since the ladder last reset.
    private var failuresInARow = 0
    /// The account host lapsed and no sign-in has succeeded since.
    private var accountLapsed = false
    private var lastAttemptID = 0

    private struct Running: Sendable, Codable, Equatable {
        let id: SignInAttemptID
        let startedAt: Date
    }

    private enum CodingKeys: String, CodingKey {
        case health, sessionStartedAt, nextSignInAt, running, attempts, failuresInARow, accountLapsed, lastAttemptID
    }

    public init(hasCredentials: Bool) {
        health = hasCredentials ? .signingIn : .noCredentials
    }

    /// Returns the pending events and clears them.
    public mutating func drainPending() -> [BrainEvent] {
        defer { pending = [] }
        return pending
    }

    // MARK: - Runtime entries

    /// A host answered 401. Records a logout and says when to sign in again. Returns `.none`
    /// when there are no usable credentials (rejected, or none saved) or when a sign-in is
    /// already running or waiting.
    public mutating func lapse(host: CpHost, at: Date) -> SignInAction {
        normalize(at: at)
        guard canSignIn, running == nil, nextSignInAt == nil else { return .none }
        if host == .account && health == .signedIn {
            if !accountLapsed { pending.append(.logout(host: host, sessionAge: sessionAge(at: at))) }
            accountLapsed = true
            return .signInWhenAccountNeeded
        }
        pending.append(.logout(host: host, sessionAge: sessionAge(at: at)))
        sessionStartedAt = nil
        return startSignIn(at: at)
    }

    /// An account-host call is due after `.signInWhenAccountNeeded`. Signs in only when the
    /// account host lapsed and the session is otherwise healthy; never touches the retry ladder.
    /// Returns `.none` when rejected, without credentials, capped, or while a sign-in is running
    /// or waiting.
    public mutating func accountCallDue(at: Date) -> SignInAction {
        normalize(at: at)
        guard accountLapsed, health == .signedIn, running == nil, nextSignInAt == nil else { return .none }
        return startSignIn(at: at)
    }

    /// The runtime's sign-in timer fired. Starts the waiting sign-in (counted at `at`, its real
    /// start) when it is due and the cap allows; otherwise re-arms or does nothing.
    public mutating func scheduledSignInDue(at: Date) -> SignInAction {
        normalize(at: at)
        guard canSignIn, running == nil, let due = nextSignInAt else { return .none }
        if at < due { return .signInAt(due) }
        if let release = capRelease(at: at) {
            wait(until: release, health: .capped)
            return .signInAt(release)
        }
        return begin(at: at, health: health == .capped ? .signingIn : health)
    }

    /// After a restart or on first boot. A sign-in that was running when the brain stopped
    /// counts as a failure (it was counted when it started); a waiting one is re-armed or started;
    /// a machine that is not signed in, with nothing running or waiting, signs in.
    public mutating func resume(at: Date) -> SignInAction {
        normalize(at: at, forgetLost: false)
        if running != nil {
            running = nil
            pending.append(.login(ok: false, reason: SignInPolicy.interruptedReason))
            return canSignIn ? scheduleRetry(at: at, health: .retrying) : .none
        }
        if nextSignInAt != nil { return scheduledSignInDue(at: at) }
        // Not signed in and nothing running or waiting (first boot, or a retry whose result was
        // lost): sign in, cap permitting.
        return canSignIn && health != .signedIn ? startSignIn(at: at) : .none
    }

    /// The result of the sign-in started as `attempt`. A result for any other attempt changes
    /// nothing and returns `.discardResult`.
    public mutating func result(_ r: CpSignInResult, attempt: SignInAttemptID, at: Date) -> SignInAction {
        normalize(at: at, forgetLost: false)
        guard let current = running, current.id == attempt else { return .discardResult }
        running = nil
        switch r {
        case .signedIn:
            pending.append(.login(ok: true, reason: nil))
            health = .signedIn
            sessionStartedAt = at
            failuresInARow = 0
            accountLapsed = false
            return .none
        case .rejected(let httpCode):
            pending.append(.login(ok: false, reason: "rejected (HTTP \(httpCode))"))
            health = .rejected
            failuresInARow = 0
            return .alert(SignInPolicy.rejectedAlert)
        case .blocked:
            pending.append(.login(ok: false, reason: SignInPolicy.blockedReason))
            return scheduleRetry(at: at, health: .blocked)
        case .failed(let reason):
            pending.append(.login(ok: false, reason: reason))
            return scheduleRetry(at: at, health: .retrying)
        }
    }

    // MARK: - Owner entries

    /// The owner's "Sign in now" (owner only: the runtime uses `accountCallDue(at:)` and
    /// `scheduledSignInDue(at:)`). It overrides a rejected password and a waiting retry, and
    /// restarts the retry ladder, but it is still held to the hourly cap: when the cap is reached
    /// it returns `.signInAt` the time the oldest sign-in leaves the hour. Returns `.none` when no
    /// credentials are saved or a sign-in is already running.
    public mutating func signInNow(at: Date) -> SignInAction {
        normalize(at: at)
        guard health != .noCredentials, running == nil else { return .none }
        nextSignInAt = nil
        failuresInARow = 0
        return startSignIn(at: at)
    }

    /// New credentials were saved: clear a rejection and sign in with them (cap permitting). A
    /// sign-in still running with the old credentials is superseded; its result is discarded.
    public mutating func credentialsChanged(at: Date) -> SignInAction {
        normalize(at: at, forgetLost: false)
        running = nil
        nextSignInAt = nil
        failuresInARow = 0
        health = .signingIn
        return startSignIn(at: at)
    }

    /// The owner pressed "Forget": stop signing in until new credentials arrive. A running
    /// sign-in's result is discarded.
    public mutating func credentialsForgotten(at: Date) -> SignInAction {
        normalize(at: at, forgetLost: false)
        running = nil
        nextSignInAt = nil
        failuresInARow = 0
        health = .noCredentials
        sessionStartedAt = nil
        accountLapsed = false
        return .none
    }

    // MARK: - Steps

    private var canSignIn: Bool { health != .rejected && health != .noCredentials }

    private func sessionAge(at: Date) -> TimeInterval {
        sessionStartedAt.map { max(0, at.timeIntervalSince($0)) } ?? 0
    }

    /// Runs first in every entry, so no stored time can wedge the machine after a clock step.
    /// - A running sign-in is lost after `attemptTimeout`, or when it started more than
    ///   `clockStepTolerance` "after" `at` (the clock stepped back). `forgetLost` is false where
    ///   the entry decides about `running` itself (`result`, `resume`, credentials changes).
    /// - Every stored time later than `at` is pulled back to `at`: sign-in starts (so they age out
    ///   within one `capWindow` of the corrected clock, yet still count for that hour), a kept
    ///   running start (so it can still time out), and the session start (so ages stay sane).
    /// - A waiting sign-in is never more than `capWindow` away (no ladder step or cap wait is
    ///   longer), so one scheduled on a clock that ran ahead comes back within an hour.
    private mutating func normalize(at: Date, forgetLost: Bool = true) {
        if forgetLost, let current = running,
           at >= current.startedAt + SignInPolicy.attemptTimeout
            || at < current.startedAt - SignInPolicy.clockStepTolerance {
            running = nil
        }
        if let current = running, current.startedAt > at { running = Running(id: current.id, startedAt: at) }
        attempts = attempts.map { min($0, at) }
        if let due = nextSignInAt { nextSignInAt = min(due, at + SignInPolicy.capWindow) }
        if let start = sessionStartedAt { sessionStartedAt = min(start, at) }
    }

    /// Starts a sign-in now, or makes it wait until the hourly cap allows one.
    private mutating func startSignIn(at: Date) -> SignInAction {
        if let release = capRelease(at: at) {
            wait(until: release, health: .capped)
            return .signInAt(release)
        }
        return begin(at: at, health: .signingIn)
    }

    /// Counts a sign-in starting at `at` and names it.
    private mutating func begin(at: Date, health newHealth: SignInHealth) -> SignInAction {
        lastAttemptID += 1
        let id = SignInAttemptID(rawValue: lastAttemptID)
        running = Running(id: id, startedAt: at)
        attempts = attempts.filter { $0 > at - SignInPolicy.capWindow } + [at]
        nextSignInAt = nil
        health = newHealth
        return .signInNow(attempt: id)
    }

    /// Puts the next sign-in on the 20 s / 90 s / 10 min ladder, held to the hourly cap. The third
    /// failure in a row also alerts the owner (once).
    private mutating func scheduleRetry(at: Date, health retryHealth: SignInHealth) -> SignInAction {
        failuresInARow += 1
        let delays = SignInPolicy.retryDelays
        var due = at + delays[min(failuresInARow, delays.count) - 1]
        if let release = capRelease(at: due) {
            due = max(due, release)
            wait(until: due, health: .capped)
        } else {
            wait(until: due, health: retryHealth)
        }
        return failuresInARow == SignInPolicy.alertAfterFailures
            ? .alertAndSignInAt(SignInPolicy.failingAlert, due) : .signInAt(due)
    }

    /// Makes the sign-in at `due` the waiting one. Entering `.capped` records why sign-in paused.
    private mutating func wait(until due: Date, health newHealth: SignInHealth) {
        if newHealth == .capped && health != .capped { pending.append(.error(SignInPolicy.cappedNote)) }
        health = newHealth
        nextSignInAt = due
    }

    /// When the cap is reached at `at`: the time the oldest counted sign-in leaves the rolling
    /// hour. Nil when a sign-in at `at` is allowed. `normalize` has already pulled any sign-in
    /// stamped "in the future" back to `at`, so after a clock step they all still count.
    private func capRelease(at: Date) -> Date? {
        let inWindow = attempts.filter { $0 > at - SignInPolicy.capWindow }.sorted()
        guard inWindow.count >= SignInPolicy.hourlyCap else { return nil }
        return inWindow[inWindow.count - SignInPolicy.hourlyCap] + SignInPolicy.capWindow
    }
}
