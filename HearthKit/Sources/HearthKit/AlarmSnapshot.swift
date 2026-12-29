import Foundation

/// Everything the Alarm Beacon view renders, already formatted (mirrors CarSnapshot's style).
public struct AlarmSnapshot: Codable, Sendable, Equatable {
    public var name: String          // the home's name, e.g. "Home"
    public var checkedAt: String     // "7:17 PM"
    public var stateWord: String     // "Disarmed" / "Armed home" / "Alarm triggered"
    public var detail: String        // "Disarmed at 7:00 AM" (always shown, v1.4.26)
    public var tone: BeaconTone      // rail/panel tone
    public var glyph: AlarmGlyph     // shield glyph: off / home / lock / alert
    public var doorName: String      // "Front Door"
    public var doorState: String     // "Locked" / "Unlocked" / "—"
    public var doorSince: String?    // "since 7:44 PM"
    public var doorLocked: Bool?     // true locked, false not secure, nil unknown/in-transit
    public var actions: [AlarmAction]
    public var actionSlots: [AlarmAction]
    public var entityID = ""
    public var lockID = ""
    public var requestScope = ""
    public var alarmRevision = ""
    public var setup = false
    /// Home Assistant is connected (so a setup card asks to choose the alarm, not to connect).
    /// Optional: older stored snapshots have none.
    public var haConnected: Bool?
    public var error: String?
    public var stale = false
    public var doorSelected = true
    public var doorStale = false
    public var doorError: String?
    public var doorAction: LockAction?
    public var needsSettings = false
    public var needsSignIn = false
    public var commandPending = false
    public var commandFeedback: String?
    public var commandError: String?
    public var operation: AlarmOperation?
    /// The garage row under the front door; nil when no garage is configured.
    public var garage: AlarmGarageRow?
    /// The rail's table of the house doors with no row in the body; nil when there are none, and
    /// the rail keeps its plain layout.
    public var house: AlarmHouseTable?
    /// The front door's own Lock / Unlock while it runs (progress transparency): its ring on the
    /// key and its line on the rail. Nil once its deadline passes (then `lockHeld` reads no answer).
    public var lockProgress: WidgetProgress?
    /// The time the step is drawn at (`WidgetProgress.drawnTime`), for its line.
    public var lockProgressDrawnAt: Date?
    /// A held lock line ("No answer from the lock · Check again", "Lock jammed · Try again").
    public var lockHeld: WidgetHeldLine?
    /// The operation a held line's Check again re-reads.
    public var lockHeldOperation: String?
    /// What a held line's Try again re-sends (a `LockAction` raw value), and whether it is the
    /// gated retry of an Unlock that left the lock jammed.
    public var lockRetry: String?
    public var lockRetryJammed: Bool?
    /// Arm home / Arm away take no tap yet (`KeyHold`) and are drawn dimmed.
    public var armDimmed: Bool?
    /// Disarm right after "Check again", the same.
    public var disarmDimmed: Bool?
    /// The front door's Unlock, the same.
    public var unlockDimmed: Bool?

    /// Front door and garage share the middle of the card as two compact rows. With no garage
    /// (or during setup) the single front-door row keeps its roomier layout.
    public var compactDoorRows: Bool { garage != nil && !setup }

    /// The home can't be reached or the reading is no use: "Check again" stands alone where the alarm's keys were.
    public var checksAgainForHome: Bool {
        actionSlots.isEmpty && !setup && !commandPending && (stale || error != nil || tone == .offline)
    }

    /// An Arm without an answer, or never sent: its key reads "Check again".
    private var checksAgainAfterArm: Bool {
        guard !commandPending, let operation, operation.sendUncertain == true || operation.notSent == true,
              let action = AlarmAction(rawValue: operation.action) else { return false }
        return action.isArm && actions.contains(action)
    }

    /// A tap beside the keys opens Hearth, so the card doesn't lie on the tap catcher: while it can't reach the home, and
    /// while an Arm's key reads "Check again". There only a key starts a reading. Not for the garage's "Check again":
    /// Disarm can stand live under it, and a tap beside Disarm must do nothing.
    public var tapBesideKeysOpensHearth: Bool {
        checksAgainForHome || checksAgainAfterArm
    }

    public init(name: String, checkedAt: String, stateWord: String, detail: String, tone: BeaconTone,
                glyph: AlarmGlyph, doorName: String, doorState: String, doorSince: String?,
                doorLocked: Bool?, actions: [AlarmAction]) {
        self.name = name; self.checkedAt = checkedAt; self.stateWord = stateWord; self.detail = detail
        self.tone = tone; self.glyph = glyph; self.doorName = doorName; self.doorState = doorState
        self.doorSince = doorSince; self.doorLocked = doorLocked; self.actions = actions
        self.actionSlots = actions
        self.doorAction = doorLocked.map { $0 ? .unlock : .lock }
    }

    public static let sample = AlarmSnapshot(
        name: "Home", checkedAt: "7:17 PM", stateWord: "Disarmed", detail: "Disarmed at 7:00 AM",
        tone: .blue, glyph: .off, doorName: "Front Door", doorState: "Locked",
        doorSince: "since 7:44 PM", doorLocked: true, actions: [.armHome, .armAway])
}
