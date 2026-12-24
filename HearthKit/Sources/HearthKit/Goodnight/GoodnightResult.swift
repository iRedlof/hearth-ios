import Foundation

/// How one Goodnight step ended.
public enum GoodnightOutcome: Sendable, Equatable {
    /// Home Assistant confirmed it, or it wasn't needed.
    case done
    /// Never sent, or Home Assistant refused it.
    case notDone
    /// Some lights are off, some still on.
    case partly
    /// The garage couldn't be read, so nothing was sent.
    case unread
    /// Sent, but not confirmed.
    case noAnswer
    /// The garage's last reading said closing: neither done nor failed.
    case closing
    /// Home Assistant took the garage's Close, and its last reading says open, too early to say that it didn't close.
    case stillOpen
    /// The same, as long after the Close as the card waits.
    case didntClose
    /// The alarm took this run's Arm and was still in its exit delay at the end.
    case arming
    /// The alarm took this run's Arm and ended otherwise; the sentence says how.
    case armedOther(String)
    /// Someone's newer command won, so Goodnight sent the device nothing.
    case left(GoodnightLeft)
    /// The alarm was already armed another way: nothing was sent, and the sentence says so.
    case leftArmed(String)
    /// The alarm was arming or going off: nothing was sent, and the sentence says so.
    case leftBusy(String)
    /// The person disarmed it after this run's Arm, and the card or a later reading confirmed that.
    case disarmed
}

/// The command Goodnight gave way to.
public enum GoodnightLeft: Sendable, Equatable {
    case disarmed, unlocked, opened, stopped
    /// Done by anyone since the run's start reading: at a keypad, with a key, in Home Assistant.
    case disarmedSince, unlockedSince, openedSince

    /// nil: the person asked for what Goodnight wants too.
    init?(_ command: PersonCommand) {
        switch command.action {
        case AlarmAction.disarm.rawValue: self = .disarmed
        case LockAction.unlock.rawValue: self = .unlocked
        case DoorAction.open.rawValue: self = .opened
        case DoorAction.stop.rawValue: self = .stopped
        default: return nil
        }
    }

    /// `name`: the door's; the alarm has none.
    func sentence(_ name: String = "") -> String {
        switch self {
        case .disarmed: "You disarmed the alarm, so Goodnight didn't arm it."
        case .unlocked: "You unlocked \(name), so Goodnight left it unlocked."
        case .opened: "You opened \(name), so Goodnight left it open."
        case .stopped: "You stopped \(name), so Goodnight left it alone."
        case .disarmedSince: "The alarm was disarmed after Goodnight started, so it was left disarmed."
        case .unlockedSince: "\(name.prefix(1).uppercased() + name.dropFirst()) was unlocked after Goodnight started, so it was left unlocked."
        case .openedSince: "\(name.prefix(1).uppercased() + name.dropFirst()) was opened after Goodnight started, so it was left open."
        }
    }
}

extension GoodnightOutcome {
    static let alreadyArming = GoodnightOutcome.leftBusy("The alarm was already arming.")
}

/// A Goodnight run, step by step.
public struct GoodnightResult: Sendable, Equatable {
    public struct Garage: Sendable, Equatable {
        public let name: String
        public let outcome: GoodnightOutcome
        /// Home Assistant has a name for it; else `name` is made from its id.
        public let hasOwnName: Bool
        /// A notice of its own tells how it ends (`GoodnightGarageCheck`), so Goodnight's leaves it out.
        public let watched: Bool
        public init(name: String, outcome: GoodnightOutcome, hasOwnName: Bool = false, watched: Bool = false) {
            self.name = name; self.outcome = outcome; self.hasOwnName = hasOwnName; self.watched = watched
        }
    }

    public let garages: [Garage]
    public let lights: GoodnightOutcome
    public let lock: GoodnightOutcome
    public let alarm: GoodnightOutcome
    /// The Arm to watch: the one this run sent, or the one it found arming.
    public let arm: GoodnightArm?
    /// Kept lights a reading then showed off too, by name: a group Hearth doesn't recognise can take one
    /// along (QA-204).
    public let keptWentOff: [String]
    /// Lights that were on and can't be read since, by id.
    public let untoldLights: [String]
    /// Lights Home Assistant only remembers, by id: Hearth can't tell whether they are on (QA-204).
    public let rememberedLights: [String]
    /// Picked covers without a type that are open, by name: they may be garages, but Goodnight can't tell.
    public let openCovers: [String]
    /// Doors that weren't shut or couldn't be read just before the Arm, a line each (`GoodnightDoors`).
    public let doorNotes: [String]
    /// What the person tapped during the run can't be read, so nobody can say it all ended as asked.
    public let tapsLost: Bool
    public let lockName: String

    public init(garages: [Garage], lights: GoodnightOutcome, lock: GoodnightOutcome, alarm: GoodnightOutcome,
                arm: GoodnightArm? = nil, keptWentOff: [String] = [], untoldLights: [String] = [], rememberedLights: [String] = [],
                openCovers: [String] = [], doorNotes: [String] = [], tapsLost: Bool = false, lockName: String = "The door") {
        self.garages = garages; self.lights = lights; self.lock = lock; self.alarm = alarm; self.arm = arm
        self.keptWentOff = keptWentOff; self.untoldLights = untoldLights; self.rememberedLights = rememberedLights
        self.openCovers = openCovers; self.doorNotes = doorNotes; self.tapsLost = tapsLost; self.lockName = lockName
    }

    /// The card confirmed the person's Disarm at `off`: that is how the alarm's step ended, unless it was
    /// read on later or the step ended before any Arm.
    func disarmed(at off: Date) -> GoodnightResult {
        let mayBeOn = switch alarm {
        case .done, .arming, .noAnswer, .armedOther, .leftArmed, .leftBusy: true
        case .left, .notDone, .partly, .unread, .closing, .stillOpen, .didntClose, .disarmed: false
        }
        guard mayBeOn, arm?.seenOn.map({ $0.at <= off }) ?? true else { return self }
        return GoodnightResult(garages: garages, lights: lights, lock: lock, alarm: .disarmed, arm: arm, keptWentOff: keptWentOff,
                               untoldLights: untoldLights, rememberedLights: rememberedLights, openCovers: openCovers,
                               doorNotes: doorNotes, tapsLost: tapsLost, lockName: lockName)
    }

    public var garagesClosed: Bool { garages.allSatisfy { $0.outcome == .done } }
    public var lightsOff: Bool { lights == .done && allUntold.isEmpty }
    public var locked: Bool { lock == .done }
    public var armed: Bool { alarm == .done }
    /// Every step was confirmed or wasn't needed, as far as Hearth can tell (`rememberedLights`).
    public var completed: Bool { othersDone && armed && !tapsLost }
    /// Completed, or all but an alarm that was already armed another way, which `summary` tells.
    public var finished: Bool {
        completed || (othersDone && isLeftArmed && !tapsLost)
    }
    private var othersDone: Bool { stepsDone && untoldLights.isEmpty }
    /// But for the lights it can't tell about.
    private var stepsDone: Bool { garagesClosed && lights == .done && locked }
    var allUntold: [String] { untoldLights + rememberedLights }

    /// What the action answers, and what its late notification says.
    public var summary: String {
        ([headline].compactMap { $0 } + otherNotes() + alarmNotes).joined(separator: " ")
    }
    /// No garage failed; one may still be closing.
    private var garagesDidntFail: Bool { garages.allSatisfy { [.done, .closing].contains($0.outcome) } }
    /// nil: neither finished nor failed, as only an exit delay or a closing garage is left, the person disarmed it, a door
    /// it doesn't close is open or can't be read, or some lights can't be told.
    private var headline: String? {
        let steps = garagesDidntFail && lights == .done && locked
        let open = !garagesClosed || !allUntold.isEmpty
        if tapsLost, steps, armed || isLeftArmed {
            return GoodnightNotice.mayNotHaveFinished.title + ". " + GoodnightNotice.mayNotHaveFinished.body
        }
        if finished, !openCovers.isEmpty || !doorNotes.isEmpty { return nil }
        if steps, alarm == .arming || alarm == .disarmed || (open && (armed || isLeftArmed)) { return nil }
        return finished ? "Goodnight completed successfully." : Self.didntFinish
    }
    private var isLeftArmed: Bool { if case .leftArmed = alarm { true } else { false } }

    /// For the notification: what a door didn't do, with the lights beside it. nil: every door is as asked, or has
    /// a notice of its own.
    var untold: String? {
        garages.allSatisfy { $0.outcome == .done || $0.watched } && locked ? nil : otherNotes(inNotice: true).joined(separator: " ")
    }
    /// What `untold` says is only that a garage was still closing: that is no failure.
    var untoldIsClosing: Bool { garagesDidntFail && locked }

    private static let didntFinish = "Goodnight didn't finish."
    static let arming = "Alarm is arming."
    static let notArmed = "Alarm wasn't armed."
    /// The person's Disarm after this run's Arm hasn't worked.
    static let stillArmed = "The alarm is still armed."
    /// What a later reading says: it may have been disarmed since.
    static let isNotArmed = "The alarm isn't armed."

    /// One sentence for each thing to say, but for the alarm.
    /// `inNotice`: a garage goes by its own name there even when it is the only one.
    private func otherNotes(inNotice: Bool = false) -> [String] {
        let several = garages.count > 1
        let closed = inNotice ? "didn't close" : "wasn't closed"
        var lines = garages.compactMap { garage -> String? in
            if inNotice, garage.watched { return nil }
            let byName = several || (inNotice && garage.hasOwnName)
            return switch garage.outcome {
            case .done: nil
            case .unread: "Couldn't read \(byName ? garage.name : "the garage"), so it wasn't closed."
            case .noAnswer: "No answer from \(byName ? garage.name : "the garage")."
            case .closing: "\(byName ? garage.name : "The garage") was still closing. Check that it shut."
            case .stillOpen: "\(byName ? garage.name : "The garage") was still open. Check that it shut."
            case .didntClose: byName ? "\(garage.name) didn't close." : GarageSafetyText.didntClose + "."
            case .left(let left): left.sentence(byName ? garage.name : "the garage")
            case .notDone, .partly, .arming, .armedOther, .leftArmed, .leftBusy, .disarmed: "\(byName ? garage.name : "Garage") \(closed)."
            }
        }
        // Only in the answer: whether an open door is worth a notification isn't decided.
        if !inNotice { lines += openCovers.map { "\($0) is open. Goodnight doesn't close it." } + doorNotes }
        switch lights {
        case .done: break
        case .partly: lines.append("Some lights weren't turned off.")
        case .noAnswer: lines.append("No answer from the lights.")
        case .notDone, .unread, .closing, .stillOpen, .didntClose, .arming, .armedOther, .left, .leftArmed, .leftBusy, .disarmed: lines.append("Lights weren't turned off.")
        }
        if !keptWentOff.isEmpty { lines.append("\(keptWentOff.joined(separator: ", ")) went off too.") }
        if !allUntold.isEmpty {
            lines.append("Couldn't tell for \(allUntold.count) light\(allUntold.count == 1 ? "" : "s").")
        }
        switch lock {
        case .done: break
        case .left(let left): lines.append(left.sentence(lockName))
        case .noAnswer: lines.append("No answer from the lock.")
        default: lines.append("Door wasn't locked.")
        }
        return lines
    }

    var alarmNotes: [String] {
        switch alarm {
        case .done: []
        case .arming: [Self.arming]
        case .armedOther(let line), .leftArmed(let line), .leftBusy(let line): [line]
        case .left(let left): [left.sentence()]
        case .noAnswer: [GoodnightArmCheck.words + "."]
        case .disarmed: ["You disarmed the alarm."]
        case .notDone, .partly, .unread, .closing, .stillOpen, .didntClose: [Self.notArmed]
        }
    }

    /// What a reading of `state` says about an Arm that asked for `target`. nil: not armed in another mode.
    static func armedOther(_ state: String, asked target: String) -> String? {
        let modes = ["armed_home": "Home", "armed_away": "Away", "armed_night": "Night", "armed_vacation": "Vacation",
                     "armed_custom_bypass": "Custom bypass"]
        guard state != target, let mode = modes[state], let asked = modes[target] else { return nil }
        return "The alarm is armed \(mode), not \(asked)."
    }

    /// Nothing is sent to an alarm that isn't disarmed. nil: `state` isn't one of those.
    static func alarmLeft(_ state: String?, wanted: GoodnightArmMode) -> GoodnightOutcome? {
        let modes = ["armed_home": " Home", "armed_away": " Away", "armed_night": " Night", "armed_vacation": " Vacation",
                     "armed_custom_bypass": ""]
        if let state, let mode = modes[state] {
            return .leftArmed("The alarm was already armed\(mode), so it wasn't changed to \(wanted == .night ? "Night" : "Home").")
        }
        switch state {
        case "arming", "pending": return .alreadyArming
        case "triggered": return .leftBusy("The alarm is going off, so Goodnight didn't change it.")
        default: return nil
        }
    }
}
