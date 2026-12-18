import Foundation

// MARK: - ChargePoint Lock Screen widgets: what they show
//
// The rectangular, circular and inline Lock Screen widgets (owner pick 2026-12-17, options A + D of
// the cp-lockscreen-widget mock) are drawn from the same answer as the Home Screen ChargePoint
// widget: the brain's last view (or the phone's stored reading), read by the same timeline. They
// have no keys; a tap opens Hearth's ChargePoint page.

/// The last charging session the widget saw, kept so "Charging done" can say what it added after
/// ChargePoint has closed the session (its done states carry no numbers).
public struct CpLockSession: Codable, Sendable, Equatable {
    public let kwh: Double
    /// The session's length at its last reading; nil when ChargePoint gave none.
    public let seconds: Int?
    /// When the last reading that showed the session was made: when it ended, near enough.
    public let endedAt: Date

    public init(kwh: Double, seconds: Int?, endedAt: Date) {
        self.kwh = kwh; self.seconds = seconds; self.endedAt = endedAt
    }

    /// A summary older than this is from another day's charge and is never shown as this one's.
    public static let shownFor: TimeInterval = 12 * 60 * 60
}

/// The session to keep after a reading: a charging reading with energy replaces it; Not in line
/// (and not charging) clears it, so the next "Charging done" is only ever this cycle's; anything
/// else (in line, done, no reading) keeps it as it was.
public func cpLockSessionMemory(_ kept: CpLockSession?, state: CpState?, observedAt: Date?) -> CpLockSession? {
    guard let state else { return kept }
    if let charging = state.charging {
        guard let kwh = charging.energyKwh, kwh.isFinite, kwh >= 0, let observedAt else { return kept }
        return CpLockSession(kwh: kwh, seconds: charging.seconds ?? charging.minutes.map { $0 * 60 }, endedAt: observedAt)
    }
    if state.waitlist == .notQueued, !state.signedOut, !state.account.needsReauth { return nil }
    return kept
}

/// What the Lock Screen widgets read: the state and card the Home Screen widget was drawn from.
public struct CpLockInput: Sendable, Equatable {
    /// nil when the answer had no view (the brain has not read ChargePoint, an unknown shape, …).
    public var state: CpState?
    /// The card the Home Screen widget draws for the same answer (its words for notices).
    public var display: CpSnapshot
    /// When the reading was made.
    public var observedAt: Date?
    /// When the brain last read the plug counts; nil outside brain mode or never.
    public var plugsCheckedAt: Date?
    /// The brain's charging extras (`CpBrainCharging`); nil outside brain mode.
    public var charging: CpBrainCharging?
    /// The last read failed: what is drawn is the kept reading.
    public var readFailed: Bool
    /// Hearth Brain runs ChargePoint (its sign-in lives on the Hearth Brain page).
    public var brainMode: Bool
    /// The last session seen (`cpLockSessionMemory`).
    public var session: CpLockSession?

    public init(state: CpState?, display: CpSnapshot, observedAt: Date? = nil, plugsCheckedAt: Date? = nil,
                charging: CpBrainCharging? = nil, readFailed: Bool = false, brainMode: Bool = true,
                session: CpLockSession? = nil) {
        self.state = state; self.display = display; self.observedAt = observedAt
        self.plugsCheckedAt = plugsCheckedAt; self.charging = charging; self.readFailed = readFailed
        self.brainMode = brainMode; self.session = session
    }
}

/// An offer or a hold: the time to act by, when it opened (for the ring) and where.
public struct CpLockTimed: Sendable, Equatable {
    public var deadline: Date?
    public var opened: Date?
    /// The charger's name ("MG-29 P3"); nil when ChargePoint named none.
    public var charger: String?
    /// The offer is at an excluded charger and Auto lets it lapse (brain 0.3.7).
    public var excluded = false

    public init(deadline: Date?, opened: Date?, charger: String?, excluded: Bool = false) {
        self.deadline = deadline; self.opened = opened; self.charger = charger; self.excluded = excluded
    }
}

/// A live session's numbers, as far as they are known.
public struct CpLockCharging: Sendable, Equatable {
    public var kw: Double?
    public var kwh: Double?
    public var moveBy: Date?
    /// When the session started (the reading's time less its length); nil when unknown.
    public var startedAt: Date?
    /// ChargePoint gives no numbers for the session (brain 0.3.29, QA-45).
    public var numbersUnavailable = false

    public init(kw: Double?, kwh: Double?, moveBy: Date?, startedAt: Date?, numbersUnavailable: Bool = false) {
        self.kw = kw; self.kwh = kwh; self.moveBy = moveBy; self.startedAt = startedAt
        self.numbersUnavailable = numbersUnavailable
    }
}

/// The state the Lock Screen widgets show.
public enum CpLockPhase: Sendable, Equatable {
    case notInLine(free: Int?, total: Int?, checkedAt: Date?)
    case inLine(place: Int?, autoOn: Bool, chargers: Int?)
    case offer(CpLockTimed)
    case held(CpLockTimed)
    case snoozed(back: Date?, opened: Date?, note: String?)
    case charging(CpLockCharging)
    case done(session: CpLockSession?, moveBy: Date?, overdue: Bool)
    /// A state that needs the owner in Hearth (not charging, unplugged, blocked, opens later): the
    /// card's own words.
    case attention(word: String?, answer: String)
    case signIn(brain: Bool)
    case setUp
    /// Nothing to show: no brain, no answer, an update needed. The card's own words.
    case unavailable(answer: String, detail: String?)

    /// The states a reading keeps current only while the brain keeps pushing (a run).
    var isActive: Bool {
        switch self {
        case .inLine, .offer, .held, .snoozed, .charging: return true
        default: return false
        }
    }
}

/// The Lock Screen's state for an answer.
public func cpLockPhase(_ input: CpLockInput, now: Date) -> CpLockPhase {
    guard let state = input.state else {
        return .unavailable(answer: input.display.bigAnswer.nilIfBlank ?? "Unavailable",
                            detail: input.display.statusDescription?.nilIfBlank ?? input.display.setupSentence)
    }
    if state.signedOut || state.account.needsReauth { return .signIn(brain: input.brainMode) }
    guard let location = state.location else { return .setUp }
    if let charging = state.charging { return .charging(cpLockCharging(charging, input)) }
    guard case let .inLine(place, status, stations, offer, _) = state.waitlist else {
        return .notInLine(free: state.now?.free, total: state.now?.total,
                          checkedAt: input.plugsCheckedAt ?? input.observedAt)
    }
    let deadline = cpDeadline(state)
    let opened = offer.flatMap { $0.startMs > 0 ? Date(timeIntervalSince1970: Double($0.startMs) / 1000) : nil }
    let timed = CpLockTimed(deadline: deadline, opened: opened, charger: offer?.charger.nilIfBlank,
                            excluded: input.display.offerExcluded == true)
    switch status {
    case "ACCEPT_PENDING": return .offer(timed)
    case "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN": return .held(timed)
    case "PASS": return .snoozed(back: deadline, opened: opened, note: input.display.railNotes.first?.nilIfBlank)
    case "CHARGING":
        return .charging(CpLockCharging(kw: input.charging?.kw, kwh: nil, moveBy: input.charging?.moveBy, startedAt: nil,
                                        numbersUnavailable: input.charging?.numbersUnavailable == true))
    case "PENDING_PLUG_OUT", "OVER_STAYED":
        let session = input.session.flatMap { now.timeIntervalSince($0.endedAt) <= CpLockSession.shownFor ? $0 : nil }
        return .done(session: session, moveBy: deadline, overdue: status == "OVER_STAYED")
    case "CHARGING_FAULT", "DIB_PLUG_OUT", "BLOCKED", "PENDING":
        return .attention(word: input.display.railHeadline?.nilIfBlank, answer: input.display.bigAnswer)
    default:
        return .inLine(place: place, autoOn: state.autoOn,
                       chargers: stations > 0 ? stations : location.deviceIds.isEmpty ? nil : location.deviceIds.count)
    }
}

private func cpLockCharging(_ charging: CpCharging, _ input: CpLockInput) -> CpLockCharging {
    let seconds = charging.seconds ?? charging.minutes.map { $0 * 60 }
    let started = zip2(input.observedAt, seconds).map { $0.addingTimeInterval(-Double($1)) }
    return CpLockCharging(kw: charging.powerKw ?? input.charging?.kw, kwh: charging.energyKwh,
                          moveBy: input.charging?.moveBy, startedAt: started,
                          numbersUnavailable: input.charging?.numbersUnavailable == true)
}

private func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}

extension String {
    var nilIfBlank: String? { trimmingCharacters(in: .whitespaces).isEmpty ? nil : self }
}
