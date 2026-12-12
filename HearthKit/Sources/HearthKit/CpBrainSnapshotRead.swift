import Foundation

/// The brain's own ChargePoint sign-in, as its snapshot's `health` says it (brain `SignInHealth`).
public enum CpBrainSignIn: String, Sendable, Equatable, CaseIterable {
    case signedIn, signingIn, retrying, rejected, blocked, capped, noCredentials
}

/// What Hearth knows of the brain's ChargePoint sign-in.
public enum CpBrainSignInRead: Sendable, Equatable {
    /// The snapshot was not read (or not understood): nothing is claimed about the sign-in.
    case unread
    /// The brain answered but has not booted its sign-in yet (`health: null`).
    case startingUp
    case health(CpBrainSignIn)
}

/// The parts of `GET /api/hearth_brain/snapshot` Settings shows beyond Task 3's phone view: the
/// brain's own sign-in health, and whether the phone view is a version this Hearth cannot read
/// (decided by `CpBrainViewDecoder`, the one decoder of the phone view).
public struct CpBrainSnapshotRead: Sendable, Equatable {
    /// The brain's sign-in health; `.unread` when missing or a state this Hearth does not know.
    public let signIn: CpBrainSignInRead
    /// The snapshot's `phone` view is of another version: this Hearth must be updated.
    public let phoneUnsupported: Bool
    /// The account's settings, for Settings' account rows; nil from a brain without them.
    public let account: CpBrainAccountSettings?

    public init(json: Data) {
        if case .unsupportedVersion = CpBrainViewDecoder.decode(json) {
            phoneUnsupported = true
        } else {
            phoneUnsupported = false
        }
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            signIn = .unread; account = nil; return
        }
        account = CpBrainAccountSettings(snapshot: object)
        switch object["health"] {
        case is NSNull: signIn = .startingUp
        case let raw as String: signIn = CpBrainSignIn(rawValue: raw).map(CpBrainSignInRead.health) ?? .unread
        default: signIn = .unread
        }
    }
}

/// The account's settings as the snapshot shows them (`settings`, `run`, `account`): what
/// Settings' account rows draw and change. Read strictly where a wrong value would mislead (the
/// watch-only flag and the accept mode); a part that is missing reads as off.
public struct CpBrainAccountSettings: Sendable, Equatable {
    /// The saved site: its id (for the brain) and its name (for the row).
    public struct Place: Sendable, Equatable {
        public let id: String
        public let name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }

    public let watchOnly: Bool
    public let acceptMode: CpAcceptMode
    public let alerts: [String: Bool]
    public let place: Place?
    /// Auto is armed for the run.
    public let autoOn: Bool
    /// A run is active (the account is in line).
    public let inLine: Bool
    /// The saved email, masked by the brain (`r•••@g•••.com`); nil with none saved.
    public let signInHint: String?
    /// The account is paused on the Brain page (`account.paused`, the admin's pause); nil when the
    /// snapshot does not say (a brain before the flag), so only a 423 tells.
    public let paused: Bool?
    /// The brain makes no background calls for this account until its phone calls again
    /// (`account.idle`, the 7-day rule). Settings shows nothing for it: this phone's own call wakes
    /// it. Nil when the snapshot does not say.
    public let idle: Bool?
    /// The saved site's chargers a join leaves out (`settings.excludedChargers`, brain 0.3.6); nil
    /// from a brain without them (Settings shows no Excluded chargers row) or a list it can't read.
    public let excludedChargers: [Int64]?
    /// While in line: what ChargePoint's waitlist names (the snapshot's `stations`, 0.3.6).
    public let queuedStations: CpBrainQueuedStations?
    /// "Avoid shared chargers" (`settings.avoidShared`, brain 0.3.9); nil from an older brain (no
    /// switch row) or a value that is not a JSON bool.
    public let avoidShared: Bool?
    /// The shared chargers the owner switched back on (`settings.includeShared`); [] when not sent.
    public let includeShared: [Int64]
    /// "Full speed only" under Accept offers (`settings.fullSpeedOnly`, brain 0.3.9); nil from an
    /// older brain (no switch).
    public let fullSpeedOnly: Bool?
    /// The shared chargers Avoid shared leaves out now (`settings.sharedExcluded`); [] when not sent.
    public let sharedExcluded: [Int64]
    /// The newest station-detail answer for the site's chargers (`settings.sharedCheckedAt`).
    public let sharedCheckedAt: Date?
    /// Every charger at the saved site is effectively excluded (`settings.zeroIncluded`).
    public let zeroIncluded: Bool

    init?(snapshot object: [String: Any]) {
        guard let settings = object["settings"] as? [String: Any],
              let watchOnly = Self.bool(settings["watchOnly"]),
              let mode = (settings["acceptMode"] as? String).flatMap(CpAcceptMode.init(rawValue:)) else { return nil }
        self.watchOnly = watchOnly
        acceptMode = mode
        let rawAlerts = settings["alerts"] as? [String: Any] ?? [:]
        alerts = rawAlerts.compactMapValues(Self.bool)
        if let site = settings["location"] as? [String: Any], let id = site["id"] as? String,
           let name = site["name"] as? String {
            place = Place(id: id, name: name)
        } else {
            place = nil
        }
        let run = object["run"] as? [String: Any]
        inLine = Self.bool(run?["active"]) ?? false
        autoOn = inLine && Self.bool(run?["auto"]) == true
        let accountObject = object["account"] as? [String: Any]
        paused = Self.bool(accountObject?["paused"])
        idle = Self.bool(accountObject?["idle"])
        let hint = (accountObject?["hint"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        signInHint = hint?.isEmpty == false ? hint : nil
        excludedChargers = Self.deviceIds(settings["excludedChargers"])
        queuedStations = (object["stations"] as? [String: Any]).flatMap(CpBrainQueuedStations.init)
        avoidShared = Self.bool(settings["avoidShared"])
        includeShared = Self.deviceIds(settings["includeShared"]) ?? []
        fullSpeedOnly = Self.bool(settings["fullSpeedOnly"])
        sharedExcluded = Self.deviceIds(settings["sharedExcluded"]) ?? []
        sharedCheckedAt = (settings["sharedCheckedAt"] as? String).flatMap { try? Date.ISO8601FormatStyle().parse($0) }
        zeroIncluded = Self.bool(settings["zeroIncluded"]) ?? false
    }

    /// What a join leaves out: the manual list and the shared chargers Avoid shared leaves out
    /// (brain 0.3.9), sorted; nil with no manual list (a brain before excluded chargers).
    public var effectiveExcluded: [Int64]? {
        excludedChargers.map { Set($0).union(sharedExcluded).sorted() }
    }


    /// A list of positive whole device ids, else nil (a list read in part would mislead).
    private static func deviceIds(_ value: Any?) -> [Int64]? {
        guard let list = value as? [Any] else { return nil }
        let ids = list.compactMap { item -> Int64? in
            guard let number = item as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  number.doubleValue.rounded() == number.doubleValue, number.int64Value > 0 else { return nil }
            return number.int64Value
        }
        return ids.count == list.count ? ids : nil
    }

    /// One alert's switch; one the brain did not send reads as off.
    public func alert(_ name: String) -> Bool { alerts[name] ?? false }

    /// Settings' Auto-waitlist row: a switch while in line or armed, else words only.
    public var autoRow: CpSettingsAutoRow { CpSettingsAutoRow(autoOn: autoOn, inLine: inLine) }

    /// The Auto switch as brain commands: on while in line arms Auto (`autoOn`), off disarms it
    /// (`autoOff`). Never a join: on while not in line is nothing (`CpSettingsAutoRow`); Join &
    /// auto-run is the card's, behind its confirm sheet.
    public func autoSteps(on: Bool) -> [CpBrainCommandRequest] {
        guard let desired = CpSettingsAutoRow.desired(on: on, inLine: inLine) else { return [] }
        return CpBrainCommandRequest.autoSteps(desired.rawValue) ?? []
    }

    private static func bool(_ value: Any?) -> Bool? {
        // A JSON true/false, never a number (HearthKit is Apple-only: CoreFoundation's own check).
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

/// Accept offers' Save: the mode (as before), and "Full speed only" only when this brain has it
/// (`opened` non-nil) and the owner changed it from what the sheet `opened` with. A read that lands
/// while the sheet is open never decides it.
public func cpAcceptOffersPatch(mode: CpAcceptMode, fullSpeedOnly: Bool?, opened: Bool?) -> CpBrainSettingsPatch {
    guard opened != nil, let fullSpeedOnly, fullSpeedOnly != opened else { return CpBrainSettingsPatch(acceptMode: mode) }
    return CpBrainSettingsPatch(acceptMode: mode, fullSpeedOnly: fullSpeedOnly)
}

/// What ChargePoint queued while in line (the snapshot's `stations`, brain 0.3.6): how many
/// chargers its waitlist names, and how many of those are excluded (0 when the list was honoured).
public struct CpBrainQueuedStations: Sendable, Equatable {
    public let queued: Int
    public let excludedQueued: Int

    public init(queued: Int, excludedQueued: Int) { self.queued = queued; self.excludedQueued = excludedQueued }

    init?(_ object: [String: Any]) {
        guard let queued = object["queued"] as? NSNumber, let excluded = object["excludedQueued"] as? NSNumber,
              CFGetTypeID(queued) != CFBooleanGetTypeID(), CFGetTypeID(excluded) != CFBooleanGetTypeID(),
              queued.intValue >= 0, excluded.intValue >= 0 else { return nil }
        self.init(queued: queued.intValue, excludedQueued: excluded.intValue)
    }
}

/// Settings' words for the account rows (brain mode). No line carries an id, an HTTP code or an
/// ellipsis.
public enum CpBrainAccountText {
    public static let setUpTitle = "Set up ChargePoint on Hearth Brain"
    public static let setUpSubtitle = "Hearth Brain runs ChargePoint for this iPhone’s account"
    public static let mainNickname = "Main"
    public static let pickTitle = "Use an account on Hearth Brain"
    public static let tooOldSubtitle = "Update Hearth Brain to set up its account from here"

    public static let signedIn = "Signed in"
    public static let notSetUp = "Not set up · Add your ChargePoint sign-in"
    public static let rejected = "Rejected · Update the password"
    public static let blocked = "ChargePoint is limiting sign-ins · Hearth Brain tries again later"
    public static let signingIn = "Signing in"
    public static let unknown = "Hearth Brain hasn’t said yet"

    public static let watchOnlyTitle = "Watch-only"
    public static let watchOnlyOnSubtitle = "Hearth Brain reads ChargePoint but won’t act on your account"
    public static let watchOnlyOffSubtitle = "Hearth Brain acts on your account"
    public static let watchOnlyOffTitle = "Let Hearth Brain act on your account?"
    public static let watchOnlyOffMessage = "Hearth Brain will join, accept and snooze on your ChargePoint account. You can turn watch-only back on at any time."
    public static let watchOnlyOffConfirm = "Turn off watch-only"

    public static let autoSubtitle = "Hearth Brain takes the plug, snoozes once, then tells you to drive"

    /// The sign-in row's subtitle from the brain's health and its masked email.
    public static func signInSubtitle(_ read: CpBrainSignInRead, hint: String?) -> String {
        switch read {
        case .health(.signedIn): hint.map { "Signed in as \($0)" } ?? signedIn
        case .health(.noCredentials): notSetUp
        case .health(.rejected): rejected
        case .health(.blocked), .health(.capped): blocked
        case .health(.signingIn), .health(.retrying): signingIn
        case .startingUp, .unread: unknown
        }
    }

    /// The owner has something to fix.
    public static func signInWarn(_ read: CpBrainSignInRead) -> Bool {
        switch read {
        case .health(.noCredentials), .health(.rejected), .health(.blocked), .health(.capped): true
        default: false
        }
    }
}
