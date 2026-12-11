import Foundation

/// The shared gate's fixed values (spec §3 and §4). They are constants per role, never options:
/// the only way to get a policy is `forRole(_:)`.
public struct GatePolicy: Sendable, Equatable {
    /// The DataDome hold after each block in a row: 10 min, doubling, up to 2 h. Later blocks
    /// reuse the last step.
    public static let ladder: [TimeInterval] = [600, 1200, 2400, 4800, 7200]
    /// The rolling window of the brain-wide sign-in cap.
    public static let signInWindow: TimeInterval = 3600
    /// The rolling window of the sandbox's daily sign-in cap.
    public static let dayWindow: TimeInterval = 86_400
    /// The window of `GateStatus.callsLastMinute`.
    public static let callWindow: TimeInterval = 60
    /// How long an admitted sign-in keeps its place before `recordSignIn` (the login call's own
    /// lost-result bound, `SignInPolicy.attemptTimeout`). It keeps counting after that.
    public static let admissionLife: TimeInterval = SignInPolicy.attemptTimeout

    public let role: BrainRole
    /// Calls started per second, brain-wide (the token bucket's refill).
    public let callsPerSecond: Double
    /// The most calls that may start at once after a quiet spell (the bucket's size).
    public let burst: Int
    /// Password sign-ins per rolling hour, brain-wide (each account also keeps its own 5/h).
    public let signInsPerHour: Int
    /// The least time between two sign-ins, brain-wide. Lane 1 may skip it, never the cap.
    public let signInSpacing: TimeInterval
    /// Sign-ins per rolling day; only the sandbox has this cap.
    public let sandboxSignInsPerDay: Int?
    /// The DataDome hold after the 1st, 2nd, … block in a row (`ladder`).
    public let holdLadder: [TimeInterval]
    /// In a hold, each account's one act (`GateAct`) per step may make at most this many calls…
    public let holdActCalls: Int
    /// …within this long of its first call. A DataDome reply ends it at once.
    public let holdActWindow: TimeInterval
    /// Stop's acknowledgement polls inside an act in a hold: their own allowance (not counted in
    /// `holdActCalls`), within the act's window…
    public let holdAckPolls: Int
    /// …and at least this far apart (the gate holds a poll until then; outside a hold they are not
    /// paced).
    public let holdAckPollSpacing: TimeInterval
    /// Tokens lanes 2–4 must leave in the bucket, so a lane-1 call never waits behind them.
    public let laneOneReserve: Int
    /// Under lane-1 load, a waiting lane-2 call gets the next token after this many lane-1
    /// calls in a row (so lane 2 is never starved).
    public let laneTwoTurnAfter: Int
    /// Periodic reads are offset by slot × period ÷ `staggerSlots`.
    public let staggerSlots: Int

    public static func forRole(_ role: BrainRole) -> GatePolicy {
        switch role {
        case .production: .production
        case .sandbox: .sandbox
        }
    }

    static let production = GatePolicy(role: .production, callsPerSecond: 2, burst: 4, signInsPerHour: 10,
                                       sandboxSignInsPerDay: nil)
    /// Spec §3: 1 call per 3 s; 3 sign-ins per rolling hour and 6 per day.
    static let sandbox = GatePolicy(role: .sandbox, callsPerSecond: 1.0 / 3.0, burst: 2, signInsPerHour: 3,
                                    sandboxSignInsPerDay: 6)

    private init(role: BrainRole, callsPerSecond: Double, burst: Int, signInsPerHour: Int,
                 sandboxSignInsPerDay: Int?) {
        self.role = role
        self.callsPerSecond = callsPerSecond
        self.burst = burst
        self.signInsPerHour = signInsPerHour
        self.signInSpacing = 60
        self.sandboxSignInsPerDay = sandboxSignInsPerDay
        self.holdLadder = Self.ladder
        self.holdActCalls = 8
        self.holdActWindow = 180
        self.holdAckPolls = 12
        self.holdAckPollSpacing = 5
        self.laneOneReserve = 1
        self.laneTwoTurnAfter = 4
        self.staggerSlots = 5
    }

    /// The longest window any sign-in stamp counts in.
    var longestSignInWindow: TimeInterval {
        sandboxSignInsPerDay == nil ? Self.signInWindow : Self.dayWindow
    }

    /// The longest hold a relay may impose from now: the top step.
    var longestHold: TimeInterval { holdLadder.last ?? Self.ladder[Self.ladder.count - 1] }
}
