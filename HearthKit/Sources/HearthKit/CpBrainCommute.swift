import Foundation

/// Morning commute while Hearth Brain runs ChargePoint: the same decision as today's
/// (`commuteDecide`), from the brain's view of ChargePoint. The brain signs in to ChargePoint
/// itself, so "Check before I leave" never asks the owner to sign in on the phone.
public enum CpBrainCommute {
    /// nil `state`: the brain has no view yet, so nothing is known and nothing is done.
    public static func action(state: CpState?, autojoinEnabled: Bool, chargeNow: Bool, lastArmDay: CommuteDay?,
                              today: CommuteDay, inWindow: Bool) -> CommuteAction {
        guard let state else { return .none }
        let phase: String = if case let .inLine(_, value, _, _, _) = state.waitlist { value } else { "" }
        return commuteDecide(autojoinEnabled: autojoinEnabled, checkBeforeLeaveEnabled: false, chargeNow: chargeNow,
                             signinNeeded: false, alreadyArmed: state.autoOn,
                             charging: state.charging != nil || phase == "CHARGING",
                             signedOutOrExpired: state.signedOut || state.account.needsReauth,
                             lastArmDay: lastArmDay, lastNotifyDay: nil, today: today, inWindow: inWindow)
    }
}

/// Morning commute's arm: in brain mode Hearth Brain's Join + Auto, never the phone's `setAuto`.
public enum CpCommuteArm {
    /// True when Auto was armed (the day is then stamped, so it is armed once a morning). `state`
    /// is the brain's view: already in line only turns Auto on, as the phone's `setAuto(.join)`.
    public static func arm(brainMode: Bool, state: CpState?,
                           brain: ([CpBrainCommandRequest]) async -> CpBrainCommandResult,
                           phone: () async throws -> Void) async -> Bool {
        guard brainMode else {
            do { try await phone(); return true } catch { return false }
        }
        return await armOnBrain(state: state, brain: brain)
    }

    /// The brain's half alone, for a caller already on the brain's path.
    public static func armOnBrain(state: CpState?,
                                  brain: ([CpBrainCommandRequest]) async -> CpBrainCommandResult) async -> Bool {
        let inLine = if case .inLine = state?.waitlist { true } else { false }
        guard let steps = CpBrainCommandRequest.autoSteps(inLine ? CpDesiredAutoAction.resume.rawValue
                                                                 : CpDesiredAutoAction.join.rawValue) else { return false }
        return await brain(steps) == .done
    }
}

/// How often Morning commute may try to arm Hearth Brain: once a morning when it works, and after
/// a failure not again for `retryAfter`, so a brain that keeps refusing never loops a widget.
public enum CpBrainCommuteGate {
    public static let retryAfter: TimeInterval = 15 * 60

    public static func due(now: Date, lastAttempt: Date?, lastArmDay: CommuteDay?, today: CommuteDay) -> Bool {
        guard lastArmDay != today else { return false }
        guard let lastAttempt else { return true }
        let elapsed = now.timeIntervalSince(lastAttempt)
        return elapsed >= retryAfter || elapsed < -retryAfter   // a clock set back far: ask again
    }
}

/// Morning commute from a brain read (a widget timeline, the app's fetch): decided at once, and
/// when due started without being waited for. The caller's `send` writes no card feedback and
/// reloads nothing, so the arm can never start another timeline.
public enum CpBrainCommuteRun {
    /// The arm's task, or nil when nothing was started (a failed read, not due, nothing to do).
    @discardableResult
    public static func start(read: CpBrainReadResult, autojoinEnabled: Bool, chargeNow: Bool, today: CommuteDay,
                             inWindow: Bool, now: Date, lastArmDay: CommuteDay?, lastAttempt: Date?,
                             recordAttempt: (Date) -> Void,
                             recordArmed: @escaping @Sendable (CommuteDay) -> Void,
                             send: @escaping @Sendable ([CpBrainCommandRequest]) async -> CpBrainCommandResult)
        -> Task<Void, Never>? {
        guard read.failure == nil,
              CpBrainCommuteGate.due(now: now, lastAttempt: lastAttempt, lastArmDay: lastArmDay, today: today),
              CpBrainCommute.action(state: read.state, autojoinEnabled: autojoinEnabled, chargeNow: chargeNow,
                                    lastArmDay: lastArmDay, today: today, inWindow: inWindow) == .armAuto else {
            return nil
        }
        recordAttempt(now)
        let state = read.state
        return Task {
            if await CpCommuteArm.armOnBrain(state: state, brain: send) { recordArmed(today) }
        }
    }
}

/// Morning commute's lines while Hearth Brain runs ChargePoint.
public enum CpBrainCommuteText {
    /// "Check before I leave": the brain keeps its own ChargePoint sign-in.
    public static let checkBeforeLeave = "Hearth Brain keeps ChargePoint ready — see the Hearth Brain page"
    public static let workplaceSubtitle = "Set on the Hearth Brain page"

    /// The workplace is the brain's location; its name when the brain's view has one.
    public static func workplaceTitle(_ location: CpLocation?) -> String { location?.title ?? "Hearth Brain’s location" }
}
