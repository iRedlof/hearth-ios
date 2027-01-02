import Foundation

// Safety alerts repeat a failed Lock by themselves (F-59). While they do, and while a Lock or Unlock of the card runs, only a Disarm
// takes the card over.

/// How long the front door takes no command, counted from the moment the store accepts the Disarm that ends the repeat, not from
/// that Disarm's end: from then on every Lock of the repeat fails its last check, and one already on its way gives up after
/// 10 s without an answer. So that Lock can't undo an Unlock. A Disarm that takes longer keeps the door off until it ends.
/// What the home still does with a Lock it has received isn't bounded by this.
let lockRetryOver: TimeInterval = 12

/// The repeat, or the card's own Lock or Unlock, that a Disarm ended after its command had left. Kept until the front door's next command.
public struct LockRetryLeft: Codable, Sendable, Equatable {
    /// The Lock's command: if the door stays open, that is still told.
    public let operationID: String
    let doorUntil: Date

    /// `now`: when the store accepts the Disarm.
    init(_ operation: AlarmOperation, at now: Date) {
        operationID = operation.id
        doorUntil = now.addingTimeInterval(lockRetryOver)
    }

    /// Whether the front door takes no command yet. Never longer than `lockRetryOver`, also if the clock is set back.
    func holdsDoor(at now: Date) -> Bool { now < doorUntil && doorUntil.timeIntervalSince(now) <= lockRetryOver }
}

extension HaStoreSnapshot {
    /// Whether the failure of this repeated Lock is still to be told: the card is still the Lock's, or a Disarm took it over.
    /// Then nothing on the card says any more that the door didn't lock.
    public func tellsLockFailure(_ operationID: String) -> Bool {
        alarmOperation?.id == operationID || lockRetryLeft?.operationID == operationID
    }
}

/// The card's numbers from which a Disarm still counts beside the newest; every other key counts only from the newest card.
/// For the front door's Lock or Unlock all of them, from the card it was tapped on to its end, its repeat and "Check again": iOS
/// draws no card while that action stays, so the one on screen can be several numbers old. Any other command begins anew.
struct DisarmRevisions: Codable, Sendable, Equatable {
    /// It counts only while this is the card's number: any other command of the card, home, sign-in, alarm or door ends that.
    /// Goodnight's Arm gives the card no new number, so it ends this itself (`changeGoodnightNotice`).
    let newest: String
    let before: String
    var earlier: [String]? = nil

    func accepts(_ revision: String, newest: String) -> Bool {
        newest == self.newest && (revision == before || earlier?.contains(revision) == true)
    }

    /// The card's next number in the course of one Lock or Unlock: `before` joins the ones kept so far.
    static func inDoorStep(newest: String, before: String, _ current: DisarmRevisions?) -> DisarmRevisions {
        guard let current, current.newest == before else { return DisarmRevisions(newest: newest, before: before) }
        return DisarmRevisions(newest: newest, before: before, earlier: (current.earlier ?? []) + [current.before])
    }
}

/// Until when the card on screen keeps its Arm keys dimmed for a running repeat. Each sign of life lengthens the store's
/// hold (`alarmRetryActive`); the card has to be drawn again only when that hold would outlast the one drawn.
public actor LockRetryPicture {
    /// Drawn so much longer than the store holds, so signs of life just after the drawing need no new one.
    static let margin: TimeInterval = 2
    private var until: Date

    static func letsGo(_ alive: Date) -> Date { alive.addingTimeInterval(widgetSafetyRetryStaleAfter + margin) }

    public init(began: Date) { until = Self.letsGo(began) }

    /// Whether the card must be drawn again after a sign of life at `sign`. At most 3 times in a repeat's two rounds.
    public func outlived(bySignAt sign: Date) -> Bool {
        guard sign.addingTimeInterval(widgetSafetyRetryStaleAfter) > until else { return false }
        until = Self.letsGo(sign)
        return true
    }
}
