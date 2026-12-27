import Foundation

// Safety alerts after an Arm that didn't arm (F-59, QA-213): readings, then exactly one ending. Nothing is sent: one tap
// sends one Arm (QA-546). It has its own life: the card's step
// is already over when it runs, so it never asks whether that step is still pending.

/// How a requested Arm ended, as far as the readings can tell.
public enum ArmRetryEnding: Equatable, Sendable {
    /// As asked.
    case armed
    /// Armed, but not as asked: the state Home Assistant reports.
    case otherMode(String)
    /// A good reading says it isn't armed.
    case notArmed
    /// Nothing readable says how it ended.
    case unknown
    /// Its exit delay still runs: it may yet arm, so nothing failed.
    case stillArming
    /// Triggered: the alarm speaks for itself.
    case triggered
}

/// After an Arm that didn't arm: reads until its ending is known, or `readings` reads have passed. It never sends: one tap
/// sends one Arm (QA-546). `sent`: that Arm left the phone. Then a panel that reads off may still be slow, so it reads on,
/// unless a reading showed it moving (`moved`) or the Arm isn't this one's to follow any more (`stillOurs`).
public func readFailedArm(entityID: String, action: String, sent: Bool, moved: Bool, readings: Int = 10,
                          stillOurs: @Sendable () -> Bool,
                          read: @Sendable () async throws -> HaStateReading,
                          wait: @Sendable () async throws -> Void) async -> ArmRetryEnding {
    guard let arm = AlarmAction(rawValue: action), arm.isArm else { return .unknown }
    var moved = moved, last = ArmRetryEnding.unknown
    for number in 0...max(1, readings) {
        if number > 0 {
            do { try await wait() } catch { return .unknown }
        }
        guard !Task.isCancelled else { return .unknown }
        last = armEnding((try? await read()).flatMap { alarmObservation($0, entityID: entityID)?.state }, target: arm.target)
        switch last {
        case .armed, .otherMode, .triggered: return last
        case .stillArming: moved = true
        case .unknown: break
        case .notArmed: if !sent || moved || !stillOurs() { return .notArmed }
        }
    }
    return last
}

/// What `state` says about an Arm whose target is `target`.
func armEnding(_ state: String?, target: String) -> ArmRetryEnding {
    switch state {
    case target?: .armed
    case "disarmed"?, "disarming"?: .notArmed
    case "arming"?, "pending"?: .stillArming
    case "triggered"?: .triggered
    case let state? where state.hasPrefix("armed_"): .otherMode(state)
    default: .unknown
    }
}

/// Whether `state` shows an Arm that did something: off after that, it isn't slow but over.
public func armMoved(_ state: String?) -> Bool {
    guard let state else { return false }
    return state == "arming" || state == "pending" || state == "triggered" || state.hasPrefix("armed_")
}

/// The one alert an Arm's ending posts.
public struct ArmSafetyAlert: Equatable, Sendable {
    public let title: String
    public let body: String
}

public enum ArmSafetyText {
    /// Handed to the system before anything is sent, so the ending is never silent if iOS stops Hearth.
    public static let cantConfirm = ArmSafetyAlert(title: "Couldn't confirm the alarm armed", body: "Check the alarm.")
    /// Longer than the readings after a failed Arm can take: 11, 2 s apart, each up to its 10 s timeout. And than the
    /// Arm's step, which is over 90 s after the tap.
    public static let cantConfirmAfter: TimeInterval = 150
    /// One id for every alert about the alarm not arming: a newer one replaces the older.
    public static let alertID = "safety-arm"
    /// How long an Arm waits for iOS to take its alert.
    public static let scheduleLimit = LockSafetyText.scheduleLimit

    /// nil: nothing to say. `sent`: an Arm left the phone; without one, how the panel is now is someone else's doing.
    public static func alert(_ ending: ArmRetryEnding, action: String, sent: Bool) -> ArmSafetyAlert? {
        switch ending {
        case .armed, .stillArming, .triggered: nil
        case .otherMode where !sent: nil
        case .notArmed where !sent: ArmSafetyAlert(title: alarmNotSentTitle(action), body: "Tap to check")
        case .otherMode(let state): ArmSafetyAlert(title: statusFor(state).title + " instead", body: "Tap to check")
        case .notArmed: ArmSafetyAlert(title: "Home alarm won't arm\(mode(action))", body: "Tap to check")
        case .unknown: cantConfirm
        }
    }

    private static func mode(_ action: String) -> String {
        switch AlarmAction(rawValue: action) {
        case .armHome: " (Home)"
        case .armAway: " (Away)"
        case .armNight: " (Night)"
        default: ""
        }
    }
}

/// Whether the failed Arm `operationID` is still worth reading on for: the same account and panel, and its check still
/// there. A newer Arm or Disarm takes that away, and so does a Goodnight that arms; a Lock or Unlock doesn't.
public func armStillFollowed(_ context: HaStoreSnapshot?, scope: String, config: HaConfig, operationID: String) -> Bool {
    guard let context, context.scope == scope, haSameConnection(context.config, config) else { return false }
    return context.config?.entityId == config.entityId && context.armCheck?.operationID == operationID
}
