import Foundation

// MARK: - ChargePoint Live Activity: what it shows
//
// A Live Activity is a display and an action surface on the Lock Screen and in the Dynamic Island.
// It gives the app no extra background time. Its content is this small value, sent to the system
// whenever the app already has a fresh reading. Every word comes from the approved ChargePoint
// widget (`cpSnapshot`), so the two never disagree.

/// The waitlist step the activity is showing.
public enum CpLivePhase: String, Codable, Sendable, CaseIterable {
    case inLine = "in_line", offer, held, snoozed, charging, done
}

/// Which hold a `.held` activity shows (F-85): the same state that picks the widget's words.
public enum CpLiveHoldKind: String, Codable, Sendable, CaseIterable {
    /// PENDING_PLUG_IN or DIB_PENDING_PLUG_IN: "Held for you" / "Held again".
    case held
    /// CHARGING_FAULT: "Not charging".
    case notCharging
    /// DIB_PLUG_OUT: "Unplugged".
    case unplugged

    /// The kind for a waitlist `status` (nil for every state that is not a hold).
    public static func of(status: String) -> CpLiveHoldKind? { cpLiveHoldStatuses[status] }
}

/// The ONE table of the waitlist states an activity shows as `.held`, and which hold each is: both
/// `cpLivePhase` and `CpLiveHoldKind.of` read it, so the two can't drift.
public let cpLiveHoldStatuses: [String: CpLiveHoldKind] = [
    "PENDING_PLUG_IN": .held, "DIB_PENDING_PLUG_IN": .held,
    "CHARGING_FAULT": .notCharging,
    "DIB_PLUG_OUT": .unplugged,
]

/// Which done state a `.done` activity shows (QA-73, F-97): the same state that picks the widget's
/// words ("Complete" / "Overdue").
public enum CpLiveDoneKind: String, Codable, Sendable, CaseIterable {
    /// PENDING_PLUG_OUT: "Complete", the charge is done and the car is to move.
    case complete
    /// OVER_STAYED: "Overdue", the move-by time has passed.
    case overdue

    /// The kind for a waitlist `status` (nil for every state that is not a done state).
    public static func of(status: String) -> CpLiveDoneKind? { cpLiveDoneStatuses[status] }
}

/// The ONE table of the waitlist states an activity shows as `.done`, and which each is: both
/// `cpLivePhase` and `CpLiveDoneKind.of` read it, so the two can't drift (as `cpLiveHoldStatuses`).
public let cpLiveDoneStatuses: [String: CpLiveDoneKind] = [
    "PENDING_PLUG_OUT": .complete,
    "OVER_STAYED": .overdue,
]

/// Which line an `.inLine` activity shows when it is not plain WAITING (QA-73, F-98a): the same
/// status that picks the card's words ("Pending", "Blocked").
public enum CpLiveLineKind: String, Codable, Sendable, CaseIterable {
    /// PENDING: the waitlist has not opened yet.
    case pending
    /// BLOCKED: ChargePoint says the account can't queue now.
    case blocked
    /// UNKNOWN: a queue phase this build does not know.
    case unknown

    /// The kind for a waitlist `status` (nil for plain WAITING and every state not in line).
    public static func of(status: String) -> CpLiveLineKind? { cpLiveLineStatuses[status] }
}

/// The ONE table of the in-line statuses that are not plain WAITING, and which line each is.
public let cpLiveLineStatuses: [String: CpLiveLineKind] = [
    "PENDING": .pending,
    "BLOCKED": .blocked,
    "UNKNOWN": .unknown,
]

/// One key on the activity. The command is the existing ChargePoint command name.
public struct CpLiveKey: Sendable, Equatable, Hashable {
    public let command: String
    public let label: String
}

/// The activity's dynamic content (ActivityKit's `ContentState`). ActivityKit refuses a payload
/// over 4 KB, so it carries only what the views draw.
public struct CpLiveContent: Codable, Sendable, Hashable {
    public var phase: CpLivePhase
    /// ChargePoint's state word ("You're up", "On hold", "Snoozed", "Charging", "In line", "Complete").
    public var word: String
    public var place: Int?
    /// The chargers the waitlist covers ("43 chargers"), shown while in line.
    public var chargers: Int?
    public var deadline: Date?
    /// The parking level ("P3") and the charger's short name ("SEA41-29").
    public var level: String?
    public var charger: String?
    public var site: String
    /// nil: the allowance has not been confirmed.
    public var snoozesLeft: Int?
    public var kwh: Double?
    public var autoOn: Bool
    /// The encoded rendered origin the keys send, so a tap is checked against what was shown.
    /// Empty: the keys draw but do nothing (a fixture, or an origin too large to carry).
    public var origin: String
    /// When ChargePoint was last read for this content (the stored reading's time, the widget's
    /// "Checked"). It orders updates: an older read never replaces a newer one. nil: no reading
    /// (and content sent before this field existed decodes as nil).
    public var checkedAt: Date?
    /// Hearth Brain's time for the state this content shows (the brain's clock, whole seconds): it
    /// advances whenever the shown state changes, and a push and a snapshot answer of the same state
    /// carry the same time. It is the ActivityKit `timestamp` of every update, pushed or local
    /// (`cpLiveActivityTimestamp`), so ActivityKit itself drops an older state that arrives late
    /// (2026-12-11: a local update made after the brain stamped its push threw the push away).
    /// nil outside brain mode, from a brain before 0.3.2, and in content sent before this field.
    public var updatedAt: Date?
    /// A key's open confirm step (Accept, Snooze, Leave), drawn in place of the keys while the
    /// activity is not stale (`CpLiveStep`). Hearth Brain's pushes never carry one, so the next
    /// push closes it. nil in content sent before this field.
    public var pendingStep: CpLiveStep?
    /// When that step runs out: the activity's stale date while it shows (`activityStaleDate`),
    /// so it reverts at its time even with the app suspended.
    public var stepUntil: Date?
    /// How many local step writes have gone out over this brain state (`cpLiveLocalWrite`): each is
    /// stamped just after the brain's time, and after the one before it. nil: none since the brain's.
    public var stepRevision: Int?
    /// The offer is for a charger the owner excluded (brain 0.3.7): Auto lets it lapse, so the
    /// activity says so ("Excluded charger · letting it lapse") and draws no Accept. nil or false:
    /// an ordinary offer (and content sent before this field).
    public var offerExcluded: Bool?
    /// The other port's line under the charger (brain 0.3.9, `CpPortNote`): the offer's speed or
    /// the live session's. nil: none (and content sent before this field).
    public var portNote: CpPortNote?
    /// Which hold a `.held` activity shows (F-85, brain 0.3.36): `CpLiveHoldKind`'s raw value,
    /// "held" | "notCharging" | "unplugged". Absent (not null) in every other phase, and in content
    /// sent before this field. Kept a string so a value a phone does not know never fails the
    /// whole ContentState; read it through `hold`.
    public var holdKind: String?
    /// The site's levels while in line (QA-73, brain 0.3.40): `state.floors`, each level's free and
    /// total plugs. Absent (not null) in every other phase, when the site has no levels, and in
    /// content sent before this field.
    public var floors: [CpFloor]?
    /// The live session's power now, kW, while charging (QA-73, brain 0.3.40): ChargePoint's reading,
    /// else the brain's own session read. Absent when not charging or not known.
    public var sessionKw: Double?
    /// How long the live session has run, minutes, while charging (QA-73, brain 0.3.40). Absent when
    /// not charging or not known.
    public var sessionMinutes: Int?
    /// Which done state a `.done` activity shows (QA-73, brain 0.3.40): `CpLiveDoneKind`'s raw value,
    /// "complete" | "overdue". Absent (not null) in every other phase, and in content sent before
    /// this field. Kept a string, as `holdKind`; read it through `done`.
    public var doneKind: String?
    /// Which line an `.inLine` activity shows (QA-73, F-98a, brain 0.3.40): `CpLiveLineKind`'s raw
    /// value, "pending" | "blocked" | "unknown". Absent (not null) for plain WAITING, in every other
    /// phase, and in content sent before this field. Read it through `line`.
    public var lineKind: String?
    /// The sign-in lapsed while charging (QA-73, F-98a, brain 0.3.40): the activity still shows the
    /// session, from the last reading (its "Checked" time is that read's), with a warning. Present
    /// (true) only then; absent once signed in again, in every other case, and before this field.
    public var signInLapsed: Bool?
    /// A live session ChargePoint says can't be stopped (F-99a, brain 0.3.40): present (false) only
    /// then, from the same `CpCharging.canStop` the card's keys read (Stop or Open app), so neither
    /// surface offers a Stop that would be refused. Absent otherwise, and before this field.
    public var canStop: Bool?
    /// Auto's snooze of the hold shown failed (F-99a, brain 0.3.40): present (true) only then, from
    /// the same `cpAutoSnoozeFailed` that puts "Snooze now" first on the card (`cpSnoozeNowFirst`).
    /// Absent otherwise, and before this field.
    public var autoSnoozeFailed: Bool?

    /// `holdKind` as this build knows it; nil when absent or not a kind it knows.
    public var hold: CpLiveHoldKind? { holdKind.flatMap(CpLiveHoldKind.init(rawValue:)) }
    /// `lineKind` as this build reads it: nil for plain in line, absent or a value it does not know.
    public var line: CpLiveLineKind? { lineKind.flatMap(CpLiveLineKind.init(rawValue:)) }
    /// `doneKind` as this build reads it: nil when absent (a brain before 0.3.40, or not done); a
    /// value it does not know (a later brain) reads as `.complete`, the plain done state.
    public var done: CpLiveDoneKind? { doneKind.map { CpLiveDoneKind(rawValue: $0) ?? .complete } }

    public init(phase: CpLivePhase, word: String, place: Int? = nil, chargers: Int? = nil, deadline: Date? = nil,
                level: String? = nil, charger: String? = nil, site: String, snoozesLeft: Int? = nil,
                kwh: Double? = nil, autoOn: Bool, origin: String = "", checkedAt: Date? = nil, updatedAt: Date? = nil) {
        self.phase = phase; self.word = word; self.place = place; self.chargers = chargers; self.deadline = deadline
        self.level = level; self.charger = charger; self.site = site; self.snoozesLeft = snoozesLeft
        self.kwh = kwh; self.autoOn = autoOn; self.origin = origin; self.checkedAt = checkedAt
        self.updatedAt = updatedAt
    }

    /// The same content apart from `updatedAt` (and the count of local step writes): what the
    /// activity draws is unchanged. An open step is drawn, so it counts.
    public func showsSame(as other: CpLiveContent) -> Bool {
        var mine = self
        mine.updatedAt = other.updatedAt
        mine.stepRevision = other.stepRevision
        return mine == other
    }

    /// ActivityKit's limit for the whole content payload.
    public static let payloadLimitBytes = 4_096
    /// What the content may use, leaving room for ActivityKit's own envelope.
    public static let payloadBudgetBytes = 3_072

    public var encodedSize: Int { (try? JSONEncoder().encode(self).count) ?? Int.max }
}

// MARK: - Words (the approved widget's)

public extension CpLiveContent {
    /// True when the rail's hero is a running clock rather than a number.
    var isTimed: Bool { deadline != nil && [.offer, .held, .snoozed, .done].contains(phase) }

    /// The rail's number when no clock runs: "#3" in line, "7.4" charging.
    var hero: String? {
        switch phase {
        case .inLine: return place.map { "#\($0)" }
        case .charging: return kwh.map { String(format: "%.1f", $0) }
        default: return nil
        }
    }

    /// The line that names the hero ("to accept", "place in line").
    var unitLine: String? {
        switch phase {
        case .offer: return offerExcluded == true ? cpExcludedLapseUnit : "to accept"
        case .held: return "to plug in"
        case .snoozed: return "snooze left"
        case .done: return "to move"
        case .inLine: return place == nil ? nil : "place in line"
        case .charging: return kwh == nil ? nil : "kWh added"
        }
    }

    /// The time to act by ("By 10:13 AM", "Back at 10:13 AM").
    var byLine: String? {
        guard let deadline, isTimed else { return nil }
        return phase == .snoozed ? "Back at \(cpClockString(deadline))" : "By \(cpClockString(deadline))"
    }

    /// The quiet line under the time.
    var noteLine: String? {
        switch phase {
        case .offer, .held:
            guard let n = snoozesLeft else { return cpCheckSnoozesLine }
            return n > 0 ? cpSnoozeLabel(n) : "No snoozes left"
        case .snoozed: return "Place kept"
        case .inLine, .charging, .done: return nil
        }
    }

    /// The snoozed island's line: the snoozes left beside "Place kept" ("0 snoozes left · Place
    /// kept"). nil when not snoozed, or the count is not known.
    var snoozedIslandLine: String? {
        guard phase == .snoozed, let n = snoozesLeft else { return nil }
        return "\(n) snooze\(n == 1 ? "" : "s") left · Place kept"
    }

    /// The time line on the rail. Snoozed puts its time in the body instead ("Back in line at").
    var railByLine: String? { phase == .snoozed ? nil : byLine }

    /// The body's small label over the level: "Go to level", or the done state's "Complete".
    var goToLabel: String {
        switch phase {
        case .done: return word
        case .charging: return "Charging at"
        case .inLine: return "Waiting for a charger"
        case .snoozed: return "Back in line at"
        default: return level == nil ? "Go to charger" : cpGoToLabel
        }
    }

    /// True when the label is a status headline (amber), as the approved Complete card draws it.
    var goToLabelIsStatus: Bool { phase == .done }

    /// The body's hero: the level ("P3"), else the charger; snoozed, the time it ends ("10:13 AM").
    var bodyHero: String? {
        switch phase {
        case .inLine: return chargers.map(String.init)
        case .snoozed: return deadline.map(cpClockString)
        default: return level ?? charger
        }
    }

    /// The line under the body's hero: the charger under its level; in line, "chargers" under the
    /// count (the widget's "43 chargers").
    var bodyDetail: String? {
        if phase == .inLine { return chargers.map { $0 == 1 ? "charger" : "chargers" } }
        guard phase != .snoozed, level != nil else { return nil }
        return charger
    }

    /// The charger count as one phrase ("43 chargers"), for the island.
    var chargersLine: String? { chargers.map { "\($0) charger\($0 == 1 ? "" : "s")" } }

    /// The keys, as the widget's (`cpManualKeys`): an offer Accept, a hold Open app, each beside
    /// Snooze, or Leave when ChargePoint says no snooze is left (an unknown count is Snooze, QA-104).
    var keys: [CpLiveKey] {
        let second = cpSnoozeMayBeLeft(snoozesLeft) ? CpLiveKey(command: "snooze", label: "Snooze")
                                            : CpLiveKey(command: "leave", label: "Leave")
        switch phase {
        case .offer:
            // An excluded charger's offer is let lapse: nothing invites Accept.
            return offerExcluded == true ? [second] : [CpLiveKey(command: "accept", label: "Accept"), second]
        case .held: return [CpLiveKey(command: "open", label: cpOpenAppKeyLabel), second]
        case .done: return [CpLiveKey(command: "open", label: cpOpenAppKeyLabel)]
        case .inLine, .snoozed, .charging: return []
        }
    }

    /// The Dynamic Island's trailing text when no clock runs.
    var compactTrailing: String? {
        switch phase {
        case .inLine: return hero
        case .charging: return kwh.map { String(format: "%.1f kWh", $0) }
        default: return nil
        }
    }

    /// The whole state in one sentence, for VoiceOver.
    var spokenSummary: String {
        [word, place.map { "Place \($0) in line" }, byLine, level.map { "Level \($0)" }, charger, site]
            .compactMap { $0 }.joined(separator: ". ")
    }

    /// When the content goes stale if the app is not heard from: the time to act by.
    var staleDate: Date? { isTimed ? deadline : nil }

    /// The time printed after "Checked" ("9:41 AM"), formatted where it is drawn, as the widget's
    /// stamp is. nil: no reading, so no stamp (never "Checked —").
    var checkedTime: String? { checkedAt.map(cpClockString) }
}

/// True when a read made at `checkedAt` is older than the one `current` shows: it must not replace
/// it. Unknown on either side is not older (content from before the stamp, or no reading yet).
/// With Hearth Brain's state time on both sides (`updatedAt`), that time decides instead: a state
/// can change without a new reading (Auto turned off, an accept confirmed), so two contents with
/// the same reading are ordered by the brain alone.
public func cpLiveReadIsOlder(_ checkedAt: Date?, updatedAt: Date? = nil, than current: CpLiveContent?) -> Bool {
    if let updatedAt, let shown = current?.updatedAt { return updatedAt < shown }
    guard let checkedAt, let shown = current?.checkedAt else { return false }
    return checkedAt < shown
}

/// How long content Hearth Brain sent stays current with no word from it: its own stale date (an
/// offer's deadline), else this long after the brain's state time. The brain pushes the "Checked"
/// time every 10 minutes during a run at priority 5, which iOS may hold back for the device's
/// sake: 30 minutes leaves a delayed refresh 20 minutes before the card looks old, and a brain
/// that has gone quiet still shows as old.
public let CP_LIVE_BRAIN_STALE_SECONDS: TimeInterval = 30 * 60

/// How a local Live Activity write is stamped (`cpLiveLocalStamp`).
public enum CpLiveLocalStamp: Equatable, Sendable {
    /// ActivityKit's `timestamp` is this time.
    case at(Date)
    /// No timestamp: ActivityKit's own now (phone mode with nothing from the brain shown, or iOS
    /// before 17.2).
    case now
    /// Not sent: before iOS 17.2 a local update cannot be stamped, and in brain mode the brain's
    /// pushes keep an activity with an update token current; an update stamped now could make
    /// the next push obsolete.
    case skip
}

/// The stamp of a local write of `content` over `shown` at `now`:
/// - brain content: the brain's time for its state; a stale mark (`staleMark`, the same state
///   written again with a stale date) half a second after it, so it is never equal to the update
///   it marks (ActivityKit may treat an equal timestamp as old) and still older than the brain's
///   next state (whole seconds, strictly later);
/// - phone-mode content over content the brain stamped (a move out of brain mode), or after any
///   earlier stamped write (`lastStamp`, the last time this activity was stamped with): now, or
///   just after the later of the two when it runs ahead of the phone's clock, so neither the
///   first write nor the ones after it (ends included) is ever obsolete;
/// - `canTimestamp` false (iOS 17.0–17.1): brain content on an activity the brain can push to
///   (`pushUpdated`) is skipped; anything else goes out unstamped.
/// - after the phone's own start of the activity (`localStart`, `Activity.request`, which
///   ActivityKit stamps with the phone's clock): brain content is stamped no earlier than a second
///   after that start, else it is obsolete (Lane 4, Simulator). The brain's first push to a new
///   activity is already at least that late, and an equal timestamp is not obsolete.
public func cpLiveLocalStamp(_ content: CpLiveContent, shown: CpLiveContent?, lastStamp: Date? = nil,
                             localStart: Date? = nil, now: Date, staleMark: Bool = false, canTimestamp: Bool,
                             pushUpdated: Bool) -> CpLiveLocalStamp {
    guard canTimestamp else { return content.updatedAt != nil && pushUpdated ? .skip : .now }
    if let time = content.updatedAt {
        let brain = staleMark ? time.addingTimeInterval(0.5) : time
        return .at(localStart.map { max(brain, $0.addingTimeInterval(1)) } ?? brain)
    }
    guard let latest = [shown?.updatedAt, lastStamp].compactMap({ $0 }).max() else { return .now }
    return .at(max(now, latest.addingTimeInterval(1)))
}

public extension CpLiveContent {
    /// The ActivityKit `timestamp` for this content: Hearth Brain's state time, the same for a push
    /// and a local update of one state. nil: no brain time, so ActivityKit's own (now) is used.
    var activityTimestamp: Date? { updatedAt }

    /// The stale date this content goes out with, pushed or local: its own (the time to act by),
    /// else, with a brain state time, `CP_LIVE_BRAIN_STALE_SECONDS` after it; else none.
    var activityStaleDate: Date? {
        // A lapsed sign-in (F-98b): stale 30 min after the last good read, never the lapse's own time,
        // so the last known numbers read as old on time.
        let lapsed = signInLapsed == true ? checkedAt.map { $0.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS) } : nil
        let normal = lapsed ?? staleDate ?? updatedAt.map { $0.addingTimeInterval(CP_LIVE_BRAIN_STALE_SECONDS) }
        // An open step goes stale when it runs out (never later than the content itself), so the
        // activity draws its keys again by itself.
        guard pendingStep != nil, let stepUntil else { return normal }
        return normal.map { min($0, stepUntil) } ?? stepUntil
    }

    /// `planned` (`activityStaleDate`) as it may be sent at `now`: never a time already past. Cards
    /// started with one stayed off the Lock Screen (QA-429). The card says by itself that its time ran
    /// out. An open step then runs until its own end; past that, it stays stale.
    func sentStaleDate(_ planned: Date?, at now: Date) -> Date? {
        guard let planned, planned <= now else { return planned }
        return pendingStep == nil ? nil : stepUntil.flatMap { $0 > now ? $0 : nil }
    }
}


// MARK: - From the ChargePoint state

/// The activity's content for a core state, or nil when there is nothing to show (not in line,
/// not charging, no site; signed out, anything but a live session, which is shown from its last
/// reading with `signInLapsed`, F-98a). `sessionKw`: the session's power the caller read itself
/// (Hearth Brain's session read), used when ChargePoint's reading has none. `origin` is the encoded rendered origin; it is dropped
/// when it would take the payload past its budget, which leaves the keys inert. `checkedAt` is
/// the stored reading's time (`CpStoreSnapshot.reading?.observedAt`).
public func cpLiveContent(_ state: CpState, origin: String = "", checkedAt: Date? = nil,
                          updatedAt: Date? = nil, offerExcluded: Bool = false,
                          portNote: CpPortNote? = nil, sessionKw: Double? = nil,
                          signInLapsed: Bool = false, autoSnoozeFailed: Bool = false,
                          now: Date? = nil) -> CpLiveContent? {
    guard let location = state.location else { return nil }
    // Signed out, only a live session is still shown (F-98a), from the last reading, marked.
    let signedOut = state.signedOut || state.account.needsReauth
    let status: String
    let place: Int?
    let offer: CpOffer?
    switch state.waitlist {
    case let .inLine(p, s, _, o, _): status = s; place = p; offer = o
    case .notQueued:
        guard state.charging != nil else { return nil }
        status = "CHARGING"; place = nil; offer = nil
    }
    let phase = cpLivePhase(status: status, charging: state.charging != nil)
    if signedOut, phase != .charging { return nil }
    // Lapsed (F-98a/b): signed out now, or signed in again with no good reading since
    // (`signInLapsed`, the caller's). Never past `CP_LIVE_LAPSE_CAP_SECONDS` of no good reading.
    let lapsed = phase == .charging && (signedOut || signInLapsed)
    if lapsed, let now, let checkedAt, now.timeIntervalSince(checkedAt) >= CP_LIVE_LAPSE_CAP_SECONDS { return nil }
    var stations: Int?
    if case let .inLine(_, _, count, _, _) = state.waitlist, count > 0 { stations = count }
    let chargerName = state.charging?.charger ?? offer?.charger
    var content = CpLiveContent(
        phase: phase,
        word: cpRailHeadline(status) ?? (phase == .charging ? "Charging" : "In line"),
        place: phase == .inLine ? place : nil,
        chargers: phase == .inLine ? stations : nil,
        deadline: cpDeadline(state),
        level: chargerName.flatMap(cpLevelOf),
        charger: chargerName.map(cpChargerShort).flatMap { $0.isEmpty ? nil : $0 },
        site: location.title,
        snoozesLeft: state.snoozesLeft,
        kwh: state.charging?.energyKwh,
        autoOn: state.autoOn,
        origin: origin,
        checkedAt: checkedAt,
        updatedAt: updatedAt)
    if offerExcluded, phase == .offer {
        content.offerExcluded = true
        content.word = CP_LIVE_EXCLUDED_WORD
    }
    if content.offerExcluded != true, [.offer, .charging].contains(phase) { content.portNote = portNote }
    if phase == .held { content.holdKind = CpLiveHoldKind.of(status: status)?.rawValue }
    // QA-73 (F-97): the unified card's structured lines, each from the state its words come from.
    if phase == .inLine, !state.floors.isEmpty { content.floors = state.floors }
    if phase == .charging {
        content.sessionKw = state.charging?.powerKw ?? sessionKw
        content.sessionMinutes = state.charging?.minutes
    }
    if phase == .done { content.doneKind = CpLiveDoneKind.of(status: status)?.rawValue }
    if phase == .inLine { content.lineKind = CpLiveLineKind.of(status: status)?.rawValue }
    if phase == .charging, state.charging?.canStop == false { content.canStop = false }
    if autoSnoozeFailed, [.offer, .held].contains(phase) { content.autoSnoozeFailed = true }
    if lapsed { content.signInLapsed = true }
    if content.encodedSize > CpLiveContent.payloadBudgetBytes { content.origin = "" }
    return content
}

/// How long a lapsed sign-in keeps a charging card with no good reading (F-98b): then it ends.
public let CP_LIVE_LAPSE_CAP_SECONDS: TimeInterval = 60 * 60

/// An excluded charger's offer, which Auto lets lapse (brain 0.3.7): the activity's word, its
/// unit line, and the card's status line (`CpSnapshot.statusLine`, with `offerExcluded`).
public let CP_LIVE_EXCLUDED_WORD = "Excluded charger"
public let cpExcludedLapseUnit = "letting it lapse"
public let cpExcludedOfferLine = "Excluded charger · letting it lapse"

func cpLivePhase(status: String, charging: Bool) -> CpLivePhase {
    if charging || status == "CHARGING" { return .charging }
    switch status {
    case "ACCEPT_PENDING": return .offer
    case _ where cpLiveHoldStatuses[status] != nil: return .held
    case "PASS": return .snoozed
    case _ where cpLiveDoneStatuses[status] != nil: return .done
    default: return .inLine
    }
}

// MARK: - When it runs

/// The countdown ring in the Dynamic Island's minimal view runs over this window, the usual
/// length of a ChargePoint offer or hold (the content does not carry when the window opened).
public let CP_LIVE_RING_WINDOW_SECONDS: TimeInterval = 30 * 60

/// ActivityKit ends an activity after 8 hours; Hearth starts a new one at the next refresh.
public let CP_LIVE_ACTIVITY_MAX_SECONDS: TimeInterval = 8 * 60 * 60
