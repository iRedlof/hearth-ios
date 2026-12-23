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
        public init(name: String, outcome: GoodnightOutcome) { self.name = name; self.outcome = outcome }
    }

    public let garages: [Garage]
    public let lights: GoodnightOutcome
    public let lock: GoodnightOutcome
    public let alarm: GoodnightOutcome
    /// The Arm to watch: the one this run sent, or the one it found arming.
    public let arm: GoodnightArm?
    /// Lights Hearth couldn't tell about, by id.
    public let untoldLights: [String]
    public let lockName: String

    public init(garages: [Garage], lights: GoodnightOutcome, lock: GoodnightOutcome, alarm: GoodnightOutcome,
                arm: GoodnightArm? = nil, untoldLights: [String] = [], lockName: String = "The door") {
        self.garages = garages; self.lights = lights; self.lock = lock; self.alarm = alarm; self.arm = arm
        self.untoldLights = untoldLights; self.lockName = lockName
    }

    public var garagesClosed: Bool { garages.allSatisfy { $0.outcome == .done } }
    public var lightsOff: Bool { lights == .done && untoldLights.isEmpty }
    public var locked: Bool { lock == .done }
    public var armed: Bool { alarm == .done }
    /// Every step was confirmed or wasn't needed.
    public var completed: Bool { garagesClosed && lightsOff && locked && armed }
    /// Completed, or all but an alarm that was already armed another way, which `summary` tells.
    public var finished: Bool {
        completed || (othersDone && isLeftArmed)
    }
    private var othersDone: Bool { garagesClosed && lightsOff && locked }

    /// What the action answers, and what its late notification says.
    public var summary: String {
        ([headline].compactMap { $0 } + otherNotes + alarmNotes).joined(separator: " ")
    }
    /// No garage failed; one may still be closing.
    private var garagesDidntFail: Bool { garages.allSatisfy { [.done, .closing].contains($0.outcome) } }
    /// nil: neither finished nor failed, as only an exit delay or a closing garage is left, or some lights can't be told.
    private var headline: String? {
        let steps = garagesDidntFail && lights == .done && locked
        let open = !garagesClosed || !untoldLights.isEmpty
        if steps, alarm == .arming || (open && (armed || isLeftArmed)) { return nil }
        return finished ? "Goodnight completed successfully." : Self.didntFinish
    }
    private var isLeftArmed: Bool { if case .leftArmed = alarm { true } else { false } }

    /// What it didn't do but for the alarm. nil: nothing.
    var untold: String? {
        guard !otherNotes.isEmpty else { return nil }
        let failed = !(garagesDidntFail && lights == .done && locked)
        return ((failed ? [Self.didntFinish] : []) + otherNotes).joined(separator: " ")
    }

    private static let didntFinish = "Goodnight didn't finish."
    static let arming = "Alarm is arming."
    static let notArmed = "Alarm wasn't armed."
    /// What a later reading says: it may have been disarmed since.
    /// The person disarmed it after this run's Arm.
    static let stillArmed = "The alarm is still armed."
    static let isNotArmed = "The alarm isn't armed."

    /// One sentence per step not done, but for the alarm.
    private var otherNotes: [String] {
        let several = garages.count > 1
        var lines = garages.compactMap { garage -> String? in
            switch garage.outcome {
            case .done: nil
            case .unread: "Couldn't read \(several ? garage.name : "the garage"), so it wasn't closed."
            case .noAnswer: "No answer from \(several ? garage.name : "the garage")."
            case .closing: "\(several ? garage.name : "The garage") was still closing. Check that it shut."
            case .stillOpen: "\(several ? garage.name : "The garage") was still open. Check that it shut."
            case .didntClose: several ? "\(garage.name) didn't close." : GarageSafetyText.didntClose + "."
            case .left(let left): left.sentence(several ? garage.name : "the garage")
            case .notDone, .partly, .arming, .armedOther, .leftArmed, .leftBusy: "\(several ? garage.name : "Garage") wasn't closed."
            }
        }
        switch lights {
        case .done: break
        case .partly: lines.append("Some lights weren't turned off.")
        case .noAnswer: lines.append("No answer from the lights.")
        case .notDone, .unread, .closing, .stillOpen, .didntClose, .arming, .armedOther, .left, .leftArmed, .leftBusy: lines.append("Lights weren't turned off.")
        }
        if !untoldLights.isEmpty {
            lines.append("Couldn't tell for \(untoldLights.count) light\(untoldLights.count == 1 ? "" : "s").")
        }
        switch lock {
        case .done: break
        case .left(let left): lines.append(left.sentence(lockName))
        case .noAnswer: lines.append("No answer from the lock.")
        default: lines.append("Door wasn't locked.")
        }
        return lines
    }

    private var alarmNotes: [String] {
        switch alarm {
        case .done: []
        case .arming: [Self.arming]
        case .armedOther(let line), .leftArmed(let line), .leftBusy(let line): [line]
        case .left(let left): [left.sentence()]
        case .noAnswer: ["Couldn't confirm the alarm armed."]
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
