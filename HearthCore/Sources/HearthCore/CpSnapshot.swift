import Foundation

/// One labelled stat row shown on the ChargePoint right panel while charging (Est. distance / Time / Charger).
public struct CpStat: Sendable, Equatable, Codable {
    public let label: String
    public let value: String
    public init(label: String, value: String) { self.label = label; self.value = value }
}

/// The other port's effect on this charger's speed (brain 0.3.9, "Avoid shared chargers"): one
/// line under the charger on the card, the widget and the Live Activity, e.g. "Other port free ·
/// full 6.6 kW" or "Charging · 6.6 kW · move by 2:15 PM". `slowed`: this charger gets about half
/// (the other port of a shared charger is in use, or the session slowed down), drawn in amber.
public struct CpPortNote: Sendable, Hashable, Codable {
    public let text: String
    public let slowed: Bool
    /// F-66 (Hearth Brain 0.3.41): the session is not drawing power (`cpNotDrawingPortNote`). On the
    /// wire only when true; nil for every other line, and from an older brain.
    public let notDrawing: Bool?
    public init(_ text: String, slowed: Bool, notDrawing: Bool? = nil) {
        self.text = text; self.slowed = slowed; self.notDrawing = notDrawing
    }
}

/// Every charger at the saved site is excluded (brain 0.3.9): nothing to join. The card's status
/// line, and its one key (`actionLabel`), which opens Settings › ChargePoint › Excluded chargers.
public let cpZeroIncludedLine = "Every charger is excluded"
public let cpExcludedChargersActionLabel = "Excluded chargers"

/// The card's one action when it has no key row (QA-73, F-97, brain 0.3.40): what its primary key
/// does, so a phone routes it by kind, never by its words. The ONE table of each kind's words
/// (`label`): `cpAnswer` names the kind and takes its label from here, so the two can't disagree.
public enum CpPrimaryAction: String, Codable, Sendable, CaseIterable {
    case join, signIn, location, open, excludedChargers, brainPage, openHearth
    /// This Hearth can't read the brain's view (QA-105, F-105 Q10): TestFlight, where Hearth is updated.
    /// Only the phone draws it (`CpBrainNotice.updateHearth`); the brain never sends it.
    case updateHearth

    /// The key's words for this action.
    public var label: String {
        switch self {
        case .join: "Join"
        case .signIn: "Sign in"
        case .location: "Choose location"
        case .open: "Open"
        case .excludedChargers: cpExcludedChargersActionLabel
        case .brainPage: "Open Hearth Brain"
        case .openHearth: "Open Hearth"
        case .updateHearth: "Update Hearth"
        }
    }
}

/// What the card's hero is (QA-73, F-97, brain 0.3.40), so a phone sizes it by kind, never by
/// looking for letters in it.
public enum CpHeroKind: String, Codable, Sendable, CaseIterable {
    /// A plug count, a place ("#3"), an energy ("7.4"), or the dash of one not read yet.
    case count
    /// A clock time ("8:00 AM", when the waitlist opens).
    case time
    /// Words ("Sign in", "You're up", "Done charging").
    case words
}

/// The body's label over an offered level.
public let cpGoToLabel = "Go to level"

/// Everything the ChargePoint Beacon view renders, already formatted (mirrors the other snapshots).
/// ChargePoint's rail is a FIXED brand orange (`.orange`), unlike the state-driven tones of the others.
public struct CpSnapshot: Sendable, Equatable, Codable {
    public var site: String          // the location title, e.g. "Main garage"
    public var account: String       // "driver" / "Signed out" / "Account unknown"
    public var checkedAt: String     // "9:41 AM" — drives the refresh/"Checked" stamp (empty = hidden)
    public var bigAnswer: String     // the hero: "Sign in" / "12" / "#3" / "Charging" / "Your turn"
    public var unit: String          // the hero's unit line: "plugs free" / "kWh added" / ""
    public var sub: String           // secondary: "Session expired" / "7.4 kW" / "WAITING" / "Respond now"
    public var freeDetail: [String]  // under the big number when idle: ["of 86 plugs", "7 in use", "1 offline"]
    public var plugsFree: String?    // "12 of 86 free" (shown when idle)
    public var autoOn: Bool          // the Auto-waitlist pill
    public var actionLabel: String   // "Sign in" / "Join" / "Open"
    public var showOpen: Bool        // idle: a secondary "Open" key beside the primary action (Android parity)
    public var keys: [CpKey]         // state-specific manual commands (Accept / Snooze / Leave / Rejoin)
    public var deadline: Date?       // when set, a live countdown to the offer/hold/snooze deadline
    public var goTo: String?         // "MG-29 P3" — which charger/level to go to (offer / held)
    public var floors: [CpFloor]     // per-level availability (idle, when a location is set)
    public var railNotes: [String]   // extra rail lines under the hero: "1 snooze left" / "Move by 10:14 AM"
    public var stats: [CpStat]       // charging right-panel rows: Est. distance / Time elapsed / Charger
    public var tone: BeaconTone      // always .orange
    public var stale: Bool           // last successful reading retained after a failed check
    public var working: Bool
    public var autoControl: CpAutoControl
    public var origin: CpRenderedOrigin? = nil
    /// Brain mode: the encoded Hearth Brain origin the keys send in place of `origin` (HearthKit's
    /// `CpBrainKeyOrigin`). Hearth on iPhone sets it after reading the brain; the brain never
    /// writes it, so its phone view is unchanged.
    public var brainOrigin: String? = nil
    /// Nobody knows how the last command ended (QA-416), so the card says it may still go through. Hearth on
    /// iPhone sets it with those words (`CpBrainCommandFeedback`); the brain never writes it. nil: not so.
    public var unanswered: Bool? = nil
    public var statusDescription: String? = nil
    /// The offer is for a charger the owner excluded, and Auto lets it lapse (brain 0.3.7): the
    /// card draws no Accept and its status line says so (`cpExcludedOfferLine`). nil: an ordinary
    /// offer, or a brain before it.
    public var offerExcluded: Bool? = nil
    /// The account's name ("driver"), signed in or not, for the rail's footer. Nil when unknown.
    public var accountName: String? = nil
    /// The state word above a timed rail's countdown, in ChargePoint's own words ("You're up", "On hold").
    public var railHeadline: String? = nil
    /// A command's live state on the rail ("Accepting…", "Didn't accept"), in bold full ink. While
    /// it shows, it takes the place of the extra rail lines ("1 snooze left").
    public var statusLine: String? = nil
    /// `sub` is the time to act by ("By 11:02 PM", "Back at …", "Past move-by"): drawn bold, full ink.
    public var subIsDeadline = false
    /// Shown in place of the countdown when the deadline has already passed ("Now").
    public var clockText: String? = nil
    /// The label over the assigned level in the body: "Go to level", "Complete" once charged,
    /// "Assigned level" while the offer can't be confirmed.
    public var goToLabel: String = cpGoToLabel
    /// The body's label is a status headline ("Complete"), drawn in amber.
    public var goToLabelIsStatus = false
    /// Not signed in, or no site chosen: one sentence in the body saying what the card needs. The
    /// header then has no "Checked" time and no reload, as there is nothing to check yet.
    public var setupSentence: String? = nil
    /// The other port's line under the charger (brain 0.3.9, `CpPortNote`): an offer's speed, or
    /// the live session's. nil: none (unknown sharing, or a brain before it).
    public var portNote: CpPortNote? = nil
    /// Every charger at the saved site is excluded (brain 0.3.9): no Join key; `actionLabel` is
    /// `cpExcludedChargersActionLabel` and `statusLine` `cpZeroIncludedLine`. nil: not so.
    public var zeroIncluded: Bool? = nil
    /// The card's one action when it has no key row (QA-73, brain 0.3.40): `CpPrimaryAction`'s raw
    /// value. Absent (not null) whenever there are keys, and from a brain before it. Read it through
    /// `primary`.
    public var primaryAction: String? = nil
    /// What the hero is (QA-73, brain 0.3.40): `CpHeroKind`'s raw value, always set by `cpSnapshot`.
    /// Absent from a brain before it. Read it through `answerKind`.
    public var heroKind: String? = nil

    public init(site: String, account: String, bigAnswer: String, unit: String, sub: String,
                plugsFree: String?, autoOn: Bool, actionLabel: String, keys: [CpKey] = [],
                deadline: Date? = nil, goTo: String? = nil, floors: [CpFloor] = [],
                checkedAt: String = "", freeDetail: [String] = [], showOpen: Bool = false,
                railNotes: [String] = [], stats: [CpStat] = [],
                tone: BeaconTone = .orange, stale: Bool = false, working: Bool = false,
                autoControl: CpAutoControl = .disabled) {
        self.site = site; self.account = account; self.checkedAt = checkedAt; self.bigAnswer = bigAnswer
        self.unit = unit; self.sub = sub; self.freeDetail = freeDetail; self.plugsFree = plugsFree
        self.autoOn = autoOn; self.actionLabel = actionLabel; self.showOpen = showOpen
        self.keys = keys; self.deadline = deadline; self.goTo = goTo; self.floors = floors
        self.railNotes = railNotes; self.stats = stats; self.tone = tone
        self.stale = stale
        self.working = working; self.autoControl = autoControl
    }

    /// Sample previews an offered state (keys + a live countdown visible), in the approved
    /// wording: "You're up", the clock "to accept", "By <time>".
    public static let sample: CpSnapshot = {
        let deadline = Date().addingTimeInterval(165)
        return CpSnapshot(
            site: "Main garage", account: "driver", bigAnswer: "You're up", unit: "to accept",
            sub: "By \(cpClockString(deadline))", plugsFree: nil, autoOn: true, actionLabel: "Open",
            keys: [CpKey(command: "accept", label: "Accept"), CpKey(command: "snooze", label: "Snooze")],
            deadline: deadline, goTo: "MG-29 P3")
            .withAccountName("driver")
            .withRailHeadline(cpRailHeadline("ACCEPT_PENDING"))
    }()

    func withRailHeadline(_ word: String?) -> CpSnapshot {
        var copy = self; copy.railHeadline = word; return copy
    }
    func withAccountName(_ name: String?) -> CpSnapshot {
        var copy = self; copy.accountName = name; return copy
    }
}

public extension CpSnapshot {
    /// Sets the card's one action (QA-73): present only while the card has no key row. Called
    /// wherever the action or the keys are decided (`cpSnapshot`, `withZeroIncluded`).
    mutating func setPrimaryAction(_ action: CpPrimaryAction) {
        primaryAction = keys.isEmpty ? action.rawValue : nil
    }

    /// `primaryAction` as this build knows it; nil when absent or not a kind it knows.
    var primary: CpPrimaryAction? { primaryAction.flatMap(CpPrimaryAction.init(rawValue:)) }
    /// `heroKind` as this build knows it; nil when absent or not a kind it knows.
    var answerKind: CpHeroKind? { heroKind.flatMap(CpHeroKind.init(rawValue:)) }

    /// The card asks for a sign-in: its answer ("Sign in") sits in the middle of the rail, as on
    /// Android, instead of above the details a count would have.
    var centresAnswer: Bool { actionLabel == "Sign in" }

    /// Not in line and Auto is off: the widget offers "Join" and "Join + Auto" side by side.
    /// Android asks this in a sheet on every Join; an iPhone widget cannot show a sheet, so the
    /// choice is two buttons (owner decision, 2026-11-27).
    var offersJoinWithAuto: Bool { actionLabel == "Join" && autoControl == .join }
}
