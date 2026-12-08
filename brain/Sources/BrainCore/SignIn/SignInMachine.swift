import Foundation

/// The ChargePoint hosts the brain talks to. Each host's 401 is its own kind of logout (spec §5.2).
public enum CpHost: String, Sendable, Codable {
    case map, account, portal, login
}

/// What the dashboard shows about the ChargePoint sign-in.
public enum SignInHealth: String, Sendable, Codable {
    case signedIn, signingIn, retrying, rejected, blocked, capped, noCredentials
}

/// What the runtime must do after a call into `SignInMachine`. Each action replaces any earlier
/// scheduled sign-in.
/// - `signInNow`: start one password sign-in now and report it through `result(_:at:)`.
/// - `signInAt(date)`: start one password sign-in at `date` (not before).
/// - `signInWhenAccountNeeded`: the account host lapsed; call `signInNow(at:)` before the next
///   call that needs the account host.
/// - `none`: nothing to do.
/// - `alert(text)`: tell the owner now (time-sensitive push). If `nextSignInAt` is set, also sign
///   in at that time.
public enum SignInAction: Equatable, Sendable {
    case signInNow, signInAt(Date), signInWhenAccountNeeded, none, alert(String)
}

/// Fixed values of the sign-in manager (plan "Global Constraints", spec §5.2).
public enum SignInPolicy {
    /// Waits after the 1st, 2nd and 3rd failure in a row. Later failures reuse the last one.
    public static let retryDelays: [TimeInterval] = [20, 90, 600]
    /// The alert goes out once, on this failure in a row.
    public static let alertAfterFailures = 3
    /// At most `hourlyCap` password sign-ins in any rolling `capWindow`.
    public static let hourlyCap = 5
    public static let capWindow: TimeInterval = 3600
    /// A sign-in without a result after this long is treated as lost (the login call's own
    /// timeout is 20 s), so a lost result or a restart can never wedge the machine.
    public static let attemptTimeout: TimeInterval = 60
    public static let failingAlert = "ChargePoint sign-in is failing — use the ChargePoint app"
    public static let rejectedAlert = "Sign-in rejected — update the password"
    public static let cappedNote = "Sign-in paused — 5 sign-ins in the last hour"
    public static let blockedReason = "blocked by DataDome"
}

/// The sign-in manager as a pure state machine: no I/O and no clock (every call takes `at`).
/// Codable so the runtime can persist it across restarts; drain `pending` after each call.
///
/// It never holds a secret. A `.signedIn` result's session and cookies belong to the runtime;
/// the machine only notes when the session began.
public struct SignInMachine: Sendable, Codable, Equatable {
    public private(set) var health: SignInHealth
    /// When the current session began (nil when unknown or ended).
    public private(set) var sessionStartedAt: Date?
    /// The sign-in that is running or due (from the last `.signInNow`/`.signInAt`/`.alert`);
    /// nil when none is. After a restart, sign in at this time if it is set.
    public private(set) var nextSignInAt: Date?
    /// Events for the event store, oldest first.
    public private(set) var pending: [BrainEvent] = []
    /// Start times of sign-ins counted toward the hourly cap (a scheduled one is counted ahead).
    private var attempts: [Date] = []
    /// Failed or blocked sign-ins in a row since the ladder last reset.
    private var failuresInARow = 0
    /// The account host lapsed and no sign-in has happened since.
    private var accountLapsed = false

    public init(hasCredentials: Bool) {
        health = hasCredentials ? .signingIn : .noCredentials
    }

    /// Returns the pending events and clears them.
    public mutating func drainPending() -> [BrainEvent] {
        defer { pending = [] }
        return pending
    }

    /// A host answered 401. Records a logout and says when to sign in again. Returns `.none`
    /// when there are no usable credentials (rejected, or none saved) or when a sign-in is
    /// already running or due (one with no result after `attemptTimeout` counts as lost).
    public mutating func lapse(host: CpHost, at: Date) -> SignInAction {
        guard health != .rejected, health != .noCredentials, !isDueOrRunning(at: at) else { return .none }
        if host == .account {
            if !accountLapsed { pending.append(.logout(host: host, sessionAge: sessionAge(at: at))) }
            accountLapsed = true
            return .signInWhenAccountNeeded
        }
        pending.append(.logout(host: host, sessionAge: sessionAge(at: at)))
        sessionStartedAt = nil
        return startSignIn(at: at)
    }

    /// The result of the sign-in the machine asked for.
    public mutating func result(_ r: CpSignInResult, at: Date) -> SignInAction {
        nextSignInAt = nil
        switch r {
        case .signedIn:
            pending.append(.login(ok: true, reason: nil))
            guard health != .noCredentials else { return .none }
            health = .signedIn
            sessionStartedAt = at
            failuresInARow = 0
            accountLapsed = false
            return .none
        case .rejected(let httpCode):
            pending.append(.login(ok: false, reason: "rejected (HTTP \(httpCode))"))
            guard health != .noCredentials else { return .none }
            health = .rejected
            failuresInARow = 0
            return .alert(SignInPolicy.rejectedAlert)
        case .blocked:
            pending.append(.login(ok: false, reason: SignInPolicy.blockedReason))
            return health == .noCredentials ? .none : scheduleRetry(at: at, health: .blocked)
        case .failed(let reason):
            pending.append(.login(ok: false, reason: reason))
            return health == .noCredentials ? .none : scheduleRetry(at: at, health: .retrying)
        }
    }

    /// The owner's "Sign in now" (also used by the runtime once an account-host call is due after
    /// `.signInWhenAccountNeeded`). It overrides a rejected password and a waiting retry, and
    /// restarts the retry ladder, but it is still held to the hourly cap: when the cap is reached
    /// it returns `.signInAt` the time the oldest sign-in leaves the hour. Returns `.none` when no
    /// credentials are saved or a sign-in is already running.
    public mutating func signInNow(at: Date) -> SignInAction {
        guard health != .noCredentials, !isRunning(at: at) else { return .none }
        cancelWaitingSignIn(at: at)
        failuresInARow = 0
        return startSignIn(at: at)
    }

    /// New credentials were saved: clear a rejection and sign in with them (cap permitting).
    public mutating func credentialsChanged(at: Date) -> SignInAction {
        cancelWaitingSignIn(at: at)
        failuresInARow = 0
        health = .signingIn
        return startSignIn(at: at)
    }

    /// The owner pressed "Forget": stop signing in until new credentials arrive.
    public mutating func credentialsForgotten(at: Date) -> SignInAction {
        cancelWaitingSignIn(at: at)
        failuresInARow = 0
        health = .noCredentials
        sessionStartedAt = nil
        accountLapsed = false
        return .none
    }

    // MARK: - Steps

    private func sessionAge(at: Date) -> TimeInterval {
        sessionStartedAt.map { max(0, at.timeIntervalSince($0)) } ?? 0
    }

    /// A sign-in started at `nextSignInAt` is still within its timeout.
    private func isRunning(at: Date) -> Bool {
        guard let start = nextSignInAt else { return false }
        return start <= at && at < start + SignInPolicy.attemptTimeout
    }

    /// A sign-in is waiting for its time or running within its timeout.
    private func isDueOrRunning(at: Date) -> Bool {
        guard let start = nextSignInAt else { return false }
        return at < start + SignInPolicy.attemptTimeout
    }

    /// Drops a sign-in that was scheduled for later and has not started, uncounting it.
    private mutating func cancelWaitingSignIn(at: Date) {
        guard let due = nextSignInAt else { return }
        if due > at, let index = attempts.lastIndex(of: due) { attempts.remove(at: index) }
        nextSignInAt = nil
    }

    /// Starts a sign-in now, or schedules it for when the hourly cap allows one.
    private mutating func startSignIn(at: Date) -> SignInAction {
        if let release = capRelease(at: at) {
            schedule(due: release, now: at, health: .capped)
            return .signInAt(release)
        }
        schedule(due: at, now: at, health: .signingIn)
        return .signInNow
    }

    /// Puts the next sign-in on the 20 s / 90 s / 10 min ladder, held to the hourly cap. The third
    /// failure in a row also alerts the owner (once).
    private mutating func scheduleRetry(at: Date, health retryHealth: SignInHealth) -> SignInAction {
        failuresInARow += 1
        let delays = SignInPolicy.retryDelays
        var due = at + delays[min(failuresInARow, delays.count) - 1]
        if let release = capRelease(at: due) {
            due = max(due, release)
            schedule(due: due, now: at, health: .capped)
        } else {
            schedule(due: due, now: at, health: retryHealth)
        }
        return failuresInARow == SignInPolicy.alertAfterFailures ? .alert(SignInPolicy.failingAlert) : .signInAt(due)
    }

    /// Makes the sign-in at `due` the next one and counts it toward the cap. Entering `.capped`
    /// records why sign-in paused.
    private mutating func schedule(due: Date, now: Date, health newHealth: SignInHealth) {
        if newHealth == .capped && health != .capped { pending.append(.error(SignInPolicy.cappedNote)) }
        health = newHealth
        attempts = attempts.filter { $0 > now - SignInPolicy.capWindow } + [due]
        nextSignInAt = due
    }

    /// When the cap is reached at `at`: the time the oldest counted sign-in leaves the rolling
    /// hour. Nil when a sign-in at `at` is allowed.
    private func capRelease(at: Date) -> Date? {
        let inWindow = attempts.filter { $0 > at - SignInPolicy.capWindow && $0 <= at }.sorted()
        guard inWindow.count >= SignInPolicy.hourlyCap else { return nil }
        return inWindow[inWindow.count - SignInPolicy.hourlyCap] + SignInPolicy.capWindow
    }
}
