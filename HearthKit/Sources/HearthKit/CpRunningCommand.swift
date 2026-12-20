import Foundation

// QA-73 (#265): while a command runs, its key alone takes the row, the Live Activity's way. That key
// is named by the state that draws its progress ("Accepting…"), never by the words drawn: the
// phone's operation, or the brain command's phase. Carried on the widget's timeline entry.

/// The command words the widget's layout names its keys by (never their display copy).
public enum CpCommandWord {
    public static let join = "join"
    public static let signIn = "signin"
}

/// The command an operation of the phone's own card is running (`cpApplyingOperation` draws its key
/// working for this long and only without an error); nil when none runs.
public func cpRunningCommand(_ operation: CpOperation?, now: Date) -> String? {
    guard let operation, operation.error == nil,
          now.timeIntervalSince(operation.startedAt) < CP_OPERATION_SHOWN_RUNNING else { return nil }
    return operation.command
}

/// How long `cpApplyingOperation` draws a command as running before "No response".
public let CP_OPERATION_SHOWN_RUNNING: TimeInterval = 120

/// The command the phone's owned operation is running (`cpOwnedOperationDisplay` draws its key
/// working in every stage but `uncertain`); nil when none runs.
public func cpRunningCommand(action: CpOwnedAction, stage: CpOperationStage) -> String? {
    stage == .uncertain ? nil : action.rawValue
}

/// The same, from the store's operation.
public func cpRunningCommand(_ operation: CpOwnedOperation?) -> String? {
    operation.flatMap { cpRunningCommand(action: $0.action, stage: $0.stage) }
}

public extension CpBrainCommandFeedback {
    /// The command whose key `applied(to:now:)` draws running at `now`: not done, not failed, not a
    /// settings word, and within its wait (or still working on the brain); nil otherwise.
    func runningCommand(now: Date) -> String? {
        if done || CpBrainCommandRequest.settingsOnlyWords.contains(command) || failure != nil { return nil }
        if let stillWorkingSince {
            return now.timeIntervalSince(stillWorkingSince) < Self.stillWorkingShownFor ? command : nil
        }
        return now.timeIntervalSince(startedAt) < Self.pendingFor ? command : nil
    }
}
