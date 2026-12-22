import Foundation

/// Coherent local ownership. Provider labels and the run's historical timestamp are not identities.
public struct CpContextStamp: Codable, Sendable, Equatable {
    public let accountGeneration: String
    public let selectionRevision: String
    public let runID: String
    public let modeRevision: String
    public let settingsRevision: String
}

/// Captured when a Settings or setup surface is rendered, before asynchronous work begins.
public struct CpSettingsOrigin: Codable, Sendable, Equatable {
    public let context: CpContextStamp
    public init(context: CpContextStamp) { self.context = context }
}

public struct CpSignInOwner: Codable, Sendable, Equatable {
    public let accountGeneration: String
    public let attemptID: String
}

public struct CpReadOwner: Codable, Sendable, Equatable {
    public let accountGeneration: String
    public let selectionRevision: String
    public let readID: String
    public let startedAt: Date
    public let expiresAt: Date
}

/// Provider evidence only. Local account, building, mode and history come from the coherent store.
/// These values describe a reading; they do not authorize a provider command.
public struct CpProviderReading: Codable, Sendable, Equatable {
    public let waitlist: CpWaitlist
    public let charging: CpCharging?
    public let availability: CpNow?
    public let floors: [CpFloor]
    public let snoozesLeft: Int?

    public init(waitlist: CpWaitlist = .notQueued, charging: CpCharging? = nil,
                availability: CpNow? = nil, floors: [CpFloor] = [], snoozesLeft: Int? = nil) {
        self.waitlist = waitlist; self.charging = charging; self.availability = availability
        self.floors = floors; self.snoozesLeft = snoozesLeft
    }

    private enum CodingKeys: String, CodingKey { case waitlist, charging, availability, floors, snoozesLeft }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        waitlist = try values.decode(WaitlistWire.self, forKey: .waitlist).value()
        charging = try values.decodeIfPresent(ChargingWire.self, forKey: .charging)?.value
        availability = try values.decodeIfPresent(AvailabilityWire.self, forKey: .availability)?.value
        floors = try values.decode([CpFloor].self, forKey: .floors)
        snoozesLeft = try values.decodeIfPresent(Int.self, forKey: .snoozesLeft)
        guard valid else { throw CpStateStoreError.corrupt }
    }

    public func encode(to encoder: Encoder) throws {
        guard valid else { throw CpStateStoreError.corrupt }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(WaitlistWire(waitlist), forKey: .waitlist)
        try values.encodeIfPresent(charging.map(ChargingWire.init), forKey: .charging)
        try values.encodeIfPresent(availability.map(AvailabilityWire.init), forKey: .availability)
        try values.encode(floors, forKey: .floors)
        try values.encodeIfPresent(snoozesLeft, forKey: .snoozesLeft)
    }

    private var valid: Bool {
        if let snoozesLeft, snoozesLeft < 0 { return false }
        if let availability {
            guard availability.free >= 0, availability.inUse >= 0, availability.offline >= 0,
                  availability.stations >= 0 else { return false }
            let occupied = availability.free.addingReportingOverflow(availability.inUse)
            let total = occupied.partialValue.addingReportingOverflow(availability.offline)
            guard !occupied.overflow, !total.overflow else { return false }
        }
        if floors.contains(where: { $0.level.isEmpty || $0.free < 0 || $0.total < $0.free }) { return false }
        if case let .inLine(place, state, stations, offer, _) = waitlist {
            guard place.map({ $0 > 0 }) ?? true, !state.isEmpty, stations >= 0 else { return false }
            if let offer {
                guard offer.deviceId >= 0, offer.port >= 0, offer.startMs >= 0, offer.untilMs >= 0 else { return false }
            }
        }
        if let charging {
            guard charging.sessionId > 0,
                  [charging.powerKw, charging.energyKwh, charging.miles].allSatisfy({
                      $0.map { $0.isFinite && $0 >= 0 } ?? true
                  }),
                  [charging.minutes, charging.seconds].allSatisfy({ $0.map { $0 >= 0 } ?? true }) else { return false }
            // The existing pure display mapper converts miles to Int and fallback minutes to seconds.
            if let miles = charging.miles, miles >= Double(Int.max) { return false }
            if charging.seconds == nil, let minutes = charging.minutes, minutes > Int.max / 60 { return false }
        }
        return true
    }

    private struct OfferWire: Codable {
        let deviceId: Int64
        let port: Int
        let charger: String
        let untilMs: Int64
        let startMs: Int64
        init(_ value: CpOffer) {
            deviceId = value.deviceId; port = value.port; charger = value.charger
            untilMs = value.untilMs; startMs = value.startMs
        }
        var value: CpOffer {
            CpOffer(deviceId: deviceId, port: port, charger: charger, untilMs: untilMs, startMs: startMs)
        }
    }

    private struct WaitlistWire: Codable {
        enum Kind: String, Codable { case notQueued, inLine }
        let kind: Kind
        let place: Int?
        let state: String?
        let stations: Int?
        let offer: OfferWire?
        let auto: Bool?
        init(_ value: CpWaitlist) {
            switch value {
            case .notQueued:
                kind = .notQueued; place = nil; state = nil; stations = nil; offer = nil; auto = nil
            case let .inLine(place, state, stations, offer, auto):
                kind = .inLine; self.place = place; self.state = state; self.stations = stations
                self.offer = offer.map(OfferWire.init); self.auto = auto
            }
        }
        func value() throws -> CpWaitlist {
            switch kind {
            case .notQueued:
                guard place == nil, state == nil, stations == nil, offer == nil, auto == nil else {
                    throw CpStateStoreError.corrupt
                }
                return .notQueued
            case .inLine:
                guard let state, let stations, let auto else { throw CpStateStoreError.corrupt }
                return .inLine(place: place, state: state, stations: stations, offer: offer?.value, auto: auto)
            }
        }
    }

    private struct AvailabilityWire: Codable {
        let free, inUse, offline, stations: Int
        init(_ value: CpNow) {
            free = value.free; inUse = value.inUse; offline = value.offline; stations = value.stations
        }
        var value: CpNow { CpNow(free: free, inUse: inUse, offline: offline, stations: stations) }
    }

    private struct ChargingWire: Codable {
        let sessionId: Int64
        let powerKw, energyKwh, miles: Double?
        let minutes, seconds: Int?
        let canStop: Bool
        let vehicle, charger: String?
        init(_ value: CpCharging) {
            sessionId = value.sessionId; powerKw = value.powerKw; energyKwh = value.energyKwh
            miles = value.miles; minutes = value.minutes; seconds = value.seconds
            canStop = value.canStop; vehicle = value.vehicle; charger = value.charger
        }
        var value: CpCharging {
            CpCharging(sessionId: sessionId, powerKw: powerKw, energyKwh: energyKwh, minutes: minutes,
                canStop: canStop, miles: miles, seconds: seconds, vehicle: vehicle, charger: charger)
        }
    }
}

public struct CpStoredReading: Codable, Sendable, Equatable {
    public let provider: CpProviderReading
    public let observedAt: Date
}

public struct CpStateFailure: Codable, Sendable, Equatable {
    public let message: String
    public let attemptedAt: Date
    /// What failed, so the display and diagnostics can show a real reason. Optional for backward
    /// compatibility with records persisted before this field existed (they decode as nil).
    public let kind: CpReadFailureKind?
    /// Host that produced the failure, for diagnostics. Never a secret.
    public let host: String?
    /// HTTP status of the response that failed. For a parse failure this is the 2xx that was
    /// received but could not be read (nil only for a transport failure with no response).
    public let status: Int?
    /// For a parse failure: the request whose reply could not be read (e.g. "status"). Optional for
    /// backward compatibility with records persisted before this field existed.
    public let request: String?
    /// For a parse failure: a structural, secret-free description of what was wrong (key path +
    /// expected/found type, or "empty body"/"not JSON"/"HTML page" with a body length).
    public let detail: String?

    public init(message: String, attemptedAt: Date, kind: CpReadFailureKind? = nil,
                host: String? = nil, status: Int? = nil, request: String? = nil, detail: String? = nil) {
        self.message = message; self.attemptedAt = attemptedAt
        self.kind = kind; self.host = host; self.status = status
        self.request = request; self.detail = detail
    }

    /// How this failure is presented to the user (real reason + whether retrying can help). Falls
    /// back to the stored message for legacy records that predate `kind`.
    public var presentation: CpFailurePresentation {
        if let kind { return cpFailurePresentation(kind) }
        return CpFailurePresentation(reason: message, canRetry: true)
    }
}

public enum CpAlertPreference: String, Codable, Sendable {
    /// `move` is "Done charging" (Android's `note_move`).
    case offer, accepted, snoozed, second, move
}

/// Enabling Auto requires the later owned command runtime; this foundation cannot arm it.
public enum CpStoreEdit: Sendable {
    case location(CpLocation?)
    case locationName(String)
    case signOut
    case pause
    case alert(CpAlertPreference, Bool)
    /// When Auto accepts an offer ("Accept offers").
    case acceptMode(CpAcceptMode)
}

/// A one-time import value; the App Group adapter will decode legacy defaults at its boundary.
public struct CpLegacyState: Sendable {
    public let session: CpSession?
    public let location: CpLocation?
    public let runWire: String
    public let alerts: CpAlertPrefs
    public let udid: String?
    public let pendingOperation: CpOperation?

    public init(session: CpSession? = nil, location: CpLocation? = nil, runWire: String = "",
                alerts: CpAlertPrefs = CpAlertPrefs(), udid: String? = nil, pendingOperation: CpOperation? = nil) {
        self.session = session; self.location = location; self.runWire = runWire
        self.alerts = alerts; self.udid = udid
        self.pendingOperation = pendingOperation
    }
}

/// Secret-bearing runtime context. It must not be encoded into a rendered action or proof log.
public struct CpStoreSnapshot: Sendable, Equatable {
    public let session: CpSession
    public let location: CpLocation?
    public let run: CpRun
    public let alerts: CpAlertPrefs
    public let udid: String
    public let context: CpContextStamp
    public let reading: CpStoredReading?
    public let failure: CpStateFailure?
    public let activeRead: CpReadOwner?
    public var renderedOrigin: CpRenderedOrigin? = nil
    public var operation: CpOwnedOperation? = nil
    public var ownershipFeedback: CpFeedback? = nil
    /// The action `.notSent` names.
    public var feedbackAction: CpOwnedAction? = nil
    public var providerActionable: Bool? = nil
    /// The last attempted action (tap or Auto arm), secret-free, for the Diagnostics block.
    public var lastAction: CpActionRecord? = nil
    /// The last step Auto took by itself, secret-free, for the Diagnostics block.
    public var lastAutoAction: CpActionRecord? = nil
    /// The saved site's plug counts from the public map, read while signed out.
    public var publicAvailability: CpPublicAvailability? = nil
    /// The last request ChargePoint answered with 401, secret-free, for the Diagnostics block.
    public var lastUnauthorized: CpUnauthorizedRecord? = nil
    /// When Auto accepts an offer. A record written before the choice existed reads as the default.
    public var acceptMode: CpAcceptMode = .iosDefault

    public var settingsOrigin: CpSettingsOrigin { CpSettingsOrigin(context: context) }

    /// Without a reading, notQueued is only the existing setup projection, not proof of an empty queue.
    /// Display projection below suppresses provider Join/Resume until an owned reading exists.
    /// Shared with Hearth Brain (`cpViewState`).
    public var viewState: CpState {
        get throws {
            cpViewState(reading: reading?.provider, signedIn: session.isSignedIn,
                        hasCredential: session.hasCredential, expired: session.expired,
                        joinExpired: session.joinExpired, location: location, autoOn: run.armed,
                        passSpent: run.snoozeUsed)
        }
    }

    /// The plug counts the signed-out card may show: from this account's own read when only joining
    /// needs a new sign-in (that read is still made), else from the public map. Counts older than
    /// a place in line may be shown (`CP_PLACE_STALE_SECONDS`) or for another site are not shown.
    private func availabilityWhileSignedOut(now: Date) -> (floors: [CpFloor], now: CpNow, observedAt: Date)? {
        guard location != nil else { return nil }
        if session.isSignedIn, session.joinExpired, let reading, let counts = reading.provider.availability,
           now.timeIntervalSince(reading.observedAt) < CP_PLACE_STALE_SECONDS {
            return (reading.provider.floors, counts, reading.observedAt)
        }
        if !session.isSignedIn, let site = publicAvailability, site.selectionRevision == context.selectionRevision,
           now.timeIntervalSince(site.observedAt) < CP_PLACE_STALE_SECONDS {
            return (site.floors, site.now, site.observedAt)
        }
        return nil
    }

    private var showsRun: Bool {
        guard let provider = reading?.provider else { return false }
        if case .inLine = provider.waitlist { return true }
        return provider.charging != nil
    }

    public func displaySnapshot(now: Date = .now) throws -> CpSnapshot {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw CpStateStoreError.invalidClock }
        let state = try viewState
        var display = cpSnapshot(state, email: session.email,
            checkedAt: reading.map { cpClockString($0.observedAt) } ?? "—", now: now)
        if state.signedOut || state.account.needsReauth {
            // Sign-in is the answer. Nothing kept from the last reading — a place in line, an
            // offer, its countdown, a failed check — may speak over it as if it were current. The
            // site's plug counts may: they are public, and only recent ones are shown.
            if let site = availabilityWhileSignedOut(now: now) {
                display.floors = site.floors
                display.plugsFree = "\(site.now.free) of \(site.now.total) free"
                display.checkedAt = cpClockString(site.observedAt)
            }
            if run.armed { display.autoOn = true; display.autoControl = .stop }
            display.origin = renderedOrigin
            return display
        }
        if run.snoozeUsed, case let .inLine(_, phase, _, _, _) = reading?.provider.waitlist,
           phase == "ACCEPT_PENDING" || CP_HELD.contains(phase) {
            // Local completed history can be newer than retained provider allowance evidence.
            display.railNotes = [display.bigAnswer, "Snooze used"]
        }
        // Before the first reading the card still offers Join and Join + Auto, as Android's
        // "Checking…" card does; the runtime refuses them until there is a reading to act on.
        // The reading's own overlays, shared with Hearth Brain (`cpApplyReadingOverlays`).
        display = cpApplyReadingOverlays(display, reading: reading, failure: failure,
            providerActionable: providerActionable, operationPending: operation != nil,
            autoArmed: run.armed, signedIn: session.isSignedIn, now: now)
        if autoSnoozeFailed { display.keys = cpSnoozeNowFirst(display.keys) }
        if let operation {
            display = cpOwnedOperationDisplay(display, action: operation.action, stage: operation.stage)
        } else if let ownershipFeedback {
            display.sub = ownershipFeedback == .notSent ? cpNotSentCaption(feedbackAction?.rawValue) : ownershipFeedback.caption
            display.statusDescription = ownershipFeedback == .notSent ? cpNotSentLine(feedbackAction?.rawValue)
                : ownershipFeedback.message
            display.railNotes = []
            if ownershipFeedback == .offerChanged || ownershipFeedback == .sessionChanged {
                display.deadline = nil; display.goTo = nil; display.stats = []
                display.bigAnswer = "—"; display.unit = ""; display.stale = true
                display.heroKind = CpHeroKind.count.rawValue
            }
        }
        // The run card (in line, charging) draws `statusLine`, never `sub`: a command's outcome goes there too.
        if operation?.stage == .uncertain || (operation == nil && ownershipFeedback != nil), showsRun {
            display.statusLine = display.statusDescription
            display.statusLineShort = (operation == nil ? ownershipFeedback : .noResponse)?.short
        }
        // Chosen local mode stays visible and pausable regardless of provider readiness/content.
        if run.armed {
            display.autoOn = true
            display.autoControl = .stop
        }
        display.origin = renderedOrigin
        return display
    }
}

/// What the pressed key reads while its command runs.
let cpWorkingLabels: [CpOwnedAction: String] = [.join: "Joining…", .accept: "Accepting…", .snooze: "Snoozing…",
    .unsnooze: "Rejoining…", .leave: "Leaving…", .stop: "Stopping…", .still: "Answering…", .done: "Answering…"]

/// The card while the phone's own command runs (`displaySnapshot`): the pressed key says what it is
/// doing and the others wait, dimmed (Android `cpView`); the rail says where it has got to.
public func cpOwnedOperationDisplay(_ drawn: CpSnapshot, action: CpOwnedAction, stage: CpOperationStage) -> CpSnapshot {
    var display = drawn
    display.working = stage != .uncertain
    let label = cpWorkingLabels[action] ?? "Working…"
    if stage == .uncertain {
        display.sub = CpFeedback.noResponse.caption
        display.statusDescription = CpFeedback.noResponse.message
    } else {
        display.keys = display.keys.map { $0.command == action.rawValue ? CpKey(command: $0.command, label: label) : $0 }
        if action == .join, display.actionLabel == "Join" { display.actionLabel = label }
        if stage == .claimed || stage == .preflighted {
            display.sub = "Waiting\nto send"
            display.statusDescription = "Waiting to send \(action.rawValue)."
        } else {
            display.sub = label
            display.statusDescription = display.sub
        }
    }
    display.railNotes = []
    return display
}

public extension CpStoreSnapshot {
    /// Auto's snooze of the hold this reading shows failed (`cpAutoSnoozeFailed`).
    var autoSnoozeFailed: Bool { cpAutoSnoozeFailed(run: run, waitlist: reading?.provider.waitlist) }
}

/// Auto is on and its snooze of this very hold failed (`parkAutomaticFailure`): in a hold, snoozing
/// is the only step Auto takes, so a failure kept for it is the snooze's. The ONE source of "Snooze
/// now" first (`cpSnoozeNowFirst`), for the card and the Live Activity (F-99a) on the phone and the
/// brain alike.
public func cpAutoSnoozeFailed(run: CpRun, waitlist: CpWaitlist?) -> Bool {
    guard run.armed, !run.failedReason.isEmpty,
          case .inLine(_, let phase, _, let offer?, _) = waitlist,
          CP_HELD.contains(phase), run.failedState == phase, run.failedUntil == offer.untilMs else { return false }
    return true
}

/// After Auto's snooze failed, Snooze comes first and says to do it now (Android `cpBeaconView`):
/// "Snooze now", then Open app, then the rest. Keys without a Snooze are left as they are.
public func cpSnoozeNowFirst(_ keys: [CpKey]) -> [CpKey] {
    guard keys.contains(where: { $0.command == "snooze" }) else { return keys }
    func rank(_ key: CpKey) -> Int { key.command == "snooze" ? 0 : key.command == "open" ? 1 : 2 }
    return keys.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
        .map { $0.element.command == "snooze" ? CpKey(command: "snooze", label: "Snooze now") : $0.element }
}

/// A place in line older than this is no longer shown as a number: three idle refreshes missed.
public let CP_PLACE_STALE_SECONDS: TimeInterval = 3 * CP_RELOAD_IDLE_SECONDS

public extension CpStoreSnapshot {
    /// The kept reading's place in line and when it was read, once it is too old to repeat.
    internal func agedPlace(now: Date) -> (place: Int, checked: Date)? {
        cpAgedPlace(reading, now: now)
    }

    /// The later moments at which this same stored state reads differently with no new check: an
    /// offer or hold running out, and a place in line growing too old. The widget draws an entry
    /// for each, so it corrects itself even when iOS does not grant it a refresh in time.
    func displayChangeDates(after now: Date) -> [Date] {
        guard session.isSignedIn, let reading, reading.provider.charging == nil,
              case .inLine(let place, _, _, let offer, _) = reading.provider.waitlist else { return [] }
        var dates: [Date] = []
        if let offer, offer.untilMs > 0 {
            dates.append(Date(timeIntervalSince1970: Double(offer.untilMs) / 1000))
        }
        if place != nil { dates.append(reading.observedAt.addingTimeInterval(CP_PLACE_STALE_SECONDS)) }
        return dates.filter { $0 > now }.sorted()
    }

    /// The changes above plus a step of the countdown while one is showing. Used only in the
    /// Simulator, which does not tick a widget's timer text; an iPhone does.
    func timelineEntryDates(after now: Date) throws -> [Date] {
        var dates = Set(displayChangeDates(after: now))
        if let deadline = try displaySnapshot(now: now).deadline {
            dates.formUnion(cpCountdownStepDates(until: deadline, after: now))
        }
        return dates.sorted()
    }
}

public enum CpStateStoreError: Error, Equatable {
    case invalidClock
    case corrupt
    case unsupportedVersion
    case missingAuthoritativeState
    case ownershipUnavailable
}
