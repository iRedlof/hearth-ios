import Foundation

// Safety alerts' retry of an Arm that didn't arm (F-59, QA-213): at most one more send, then exactly
// one ending. It has its own life: the card's step is already over when it runs, so it never asks
// whether that step is still pending. An Arm that may have gone through is never sent again.

/// How a requested Arm ended, as far as this retry can tell.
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

/// Reads until the Arm's ending is known, or `readings` reads have passed. Sends once more only when a
/// fresh read offers the Arm, no read since the first send showed the panel moving (`moved`), and
/// `maySend` allows it. A send that fails, for whatever reason, is never repeated.
/// `disarmedSince`: since when the panel was off before the first send (`ArmPanelReadings`).
public func runArmSafetyRetry(entityID: String, action: String, moved: Bool, disarmedSince: Date? = nil, readings: Int = 10,
                              maySend: @Sendable () -> Bool,
                              read: @Sendable () async throws -> HaStateReading,
                              send: @Sendable (AlarmCommand) async throws -> Void,
                              wait: @Sendable () async throws -> Void) async -> ArmRetryEnding {
    guard let arm = AlarmAction(rawValue: action), arm.isArm else { return .unknown }
    var moved = moved, sent = false, last = ArmRetryEnding.unknown
    for number in 0...max(1, readings) {
        if number > 0 {
            do { try await wait() } catch { return .unknown }
        }
        guard !Task.isCancelled else { return .unknown }
        let reading = try? await read()
        let panel = reading.flatMap { alarmObservation($0, entityID: entityID) }
        last = armEnding(panel?.state, target: arm.target)
        if armedAndOffAgain(panel, since: disarmedSince) { moved = true }
        switch last {
        case .armed, .otherMode, .triggered: return last
        case .stillArming: moved = true
        case .unknown: break
        case .notArmed:
            if sent { continue }   // the panel may need a moment
            guard !moved, maySend(), !Task.isCancelled, let reading,
                  let command = alarmCommand(reading, entityID: entityID, action: action) else { return .notArmed }
            sent = true
            // The readings after it decide, whatever the answer was.
            try? await send(command)
        }
    }
    return last
}

/// Whether a card's reading ended this Arm (`settleArm`) while Hearth's own part still ran: then nobody else follows
/// it. A newer command has another id.
public func armEndedByCard(_ context: HaStoreSnapshot?, scope: String, operationID: String) -> Bool {
    guard let context, context.scope == scope, let operation = context.alarmOperation, operation.id == operationID else { return false }
    return AlarmAction(rawValue: operation.action)?.isArm == true && !operation.pending && operation.sendUncertain == true
}

/// After an Arm's step ended on "arming": reads until it is armed or something else, about 20 s, so its alert is settled
/// and the card can be drawn again. It never sends.
public func followArming(_ operation: AlarmOperation, scope: String, store: HaStateStore, notifier: ArmSafetyNotifier,
                         read: @escaping @Sendable () async throws -> HaStateReading, wait: @Sendable () async throws -> Void) async {
    _ = await runArmSafetyRetry(entityID: operation.entityID, action: operation.action, moved: true, maySend: { false },
                                read: {
                                    let reading = try await read()
                                    await notifier.settle(reading, scope: scope, store: store)
                                    return reading
                                }, send: { _ in }, wait: wait)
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

/// Whether `state` shows an Arm that did something: from then on it is never sent again.
public func armMoved(_ state: String?) -> Bool {
    guard let state else { return false }
    return state == "arming" || state == "pending" || state == "triggered" || state.hasPrefix("armed_")
}

/// What the readings of one Arm showed, for the steps after it.
public struct ArmPanelReadings: Sendable {
    public private(set) var last: String?
    /// The Arm did something, so it is never sent again.
    public private(set) var moved = false
    /// Home Assistant's own time for the "disarmed" before the send.
    public private(set) var disarmedSince: Date?
    public init() {}

    public mutating func saw(_ panel: AlarmState?) {
        last = panel?.state
        if disarmedSince == nil, panel?.state == "disarmed" { disarmedSince = panel?.lastChanged }
        moved = moved || armMoved(last) || armedAndOffAgain(panel, since: disarmedSince)
    }
}

/// The panel is off, but not since `since`: it was something else between two readings, however far apart they were,
/// as when iOS paused Hearth. Someone may have turned it off, so the Arm isn't sent again. Both times are Home
/// Assistant's, so the phone's clock doesn't matter.
func armedAndOffAgain(_ panel: AlarmState?, since: Date?) -> Bool {
    guard panel?.state == "disarmed", let since, let now = panel?.lastChanged else { return false }
    return now != since
}

/// The one alert an Arm's ending posts.
public struct ArmSafetyAlert: Equatable, Sendable {
    public let title: String
    public let body: String
}

public enum ArmSafetyText {
    /// Handed to the system before anything is sent, so the ending is never silent if iOS stops Hearth.
    public static let cantConfirm = ArmSafetyAlert(title: "Couldn't confirm the alarm armed", body: "Check the alarm.")
    /// Longer than a retry that may send can take: 11 reads 2 s apart and one send, each up to its 10 s timeout. And than
    /// the first Arm's step, which is over 90 s after the tap. After "arming" it reads up to 21 times and never sends: with
    /// a home that keeps not answering, the alert can come while it still reads. "Armed" then takes it away.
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

/// Whether the retry may still send for `operationID`: the same account and panel, no newer command, and its
/// check still there (a Goodnight that arms takes it away).
public func armRetryMaySend(_ context: HaStoreSnapshot?, scope: String, config: HaConfig, operationID: String,
                            now: Date = .now) -> Bool {
    guard let context, context.scope == scope, haSameConnection(context.config, config),
          context.config?.entityId == config.entityId,
          context.armCheck?.operationID == operationID,
          let operation = context.alarmOperation, operation.id == operationID else { return false }
    let age = now.timeIntervalSince(operation.startedAt)
    return age >= -widgetDispatchSkewTolerance && age <= 90
}
