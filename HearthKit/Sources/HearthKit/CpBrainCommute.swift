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

/// Morning commute's arm: in brain mode Hearth Brain's `autoOn`, never the phone's `setAuto`.
public enum CpCommuteArm {
    /// True when Auto was armed (the day is then stamped, so it is armed once a morning).
    public static func arm(brainMode: Bool, brain: (CpBrainCommandRequest) async -> CpBrainCommandResult,
                           phone: () async throws -> Void) async -> Bool {
        guard brainMode else {
            do { try await phone(); return true } catch { return false }
        }
        return await armOnBrain(brain)
    }

    /// The brain's half alone, for a caller already on the brain's path.
    public static func armOnBrain(_ brain: (CpBrainCommandRequest) async -> CpBrainCommandResult) async -> Bool {
        guard let request = CpBrainCommandRequest.auto(CpDesiredAutoAction.join.rawValue) else { return false }
        return await brain(request) == .done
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
