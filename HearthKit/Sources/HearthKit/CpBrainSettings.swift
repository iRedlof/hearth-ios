import Foundation

/// Settings' and Home's words while Hearth Brain runs ChargePoint (spec §5.5): the "Runs on" row
/// with the brain's health, the last sync and the Hearth Brain page. Nil outside brain mode, so
/// the existing ChargePoint rows stay exactly as they are. No line carries an id, an HTTP code or
/// an ellipsis; every one wraps rather than truncates.
public struct CpBrainStatus: Sendable, Equatable {
    public let verdict: CpBrainVerdict
    public let signIn: CpBrainSignInRead
    /// The brain's `phone` view is a version this Hearth cannot read.
    public let phoneUnsupported: Bool
    /// The last brain read failed after the answer shown (`CpBrainViewRecord.failedAt`).
    public let lastReadFailed: Bool
    /// The brain's own `now` on its last answer in this brain-mode stint (`CpBrainViewRecord`,
    /// kept through failed reads), in any mode; nil when Hearth has not heard from it yet.
    public let lastSync: Date?
    public let brainPage: URL?

    public init?(verdict: CpBrainVerdict?, signIn: CpBrainSignInRead, phoneUnsupported: Bool = false,
                 lastReadFailed: Bool = false, lastSync: Date?, haBaseUrl: String) {
        guard let verdict, verdict.runsChargePoint else { return nil }
        self.verdict = verdict
        self.signIn = signIn
        self.phoneUnsupported = phoneUnsupported
        self.lastReadFailed = lastReadFailed
        self.lastSync = lastSync
        brainPage = cpBrainPageURL(baseUrl: haBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The status from what the App Group keeps: the verdict, this stint's last brain answer
    /// (Task 3's view record: last sync and a failed read since) and the health stored with that
    /// answer. Health from an older answer or another account is not shown.
    public static func make(verdict: CpBrainVerdict?, view: CpBrainViewRecord?, health: CpBrainHealthRecord?,
                            haBaseUrl: String) -> CpBrainStatus? {
        let current = view.flatMap { view in
            health.flatMap { $0.scope == view.scope && $0.brainNow >= view.brainNow ? $0 : nil }
        }
        return CpBrainStatus(verdict: verdict, signIn: current?.signIn ?? .unread,
                             phoneUnsupported: current?.phoneUnsupported ?? false,
                             lastReadFailed: view?.failedAt != nil, lastSync: view?.brainNow, haBaseUrl: haBaseUrl)
    }

    public var runsOnTitle: String { CpBrainSettingsText.runsOn }
    public var brainPageTitle: String { CpBrainSettingsText.brainPageTitle }
    public var brainPageSubtitle: String { CpBrainSettingsText.brainPageSubtitle }

    /// The health line under "Runs on" (short: the action rows sit right below it).
    public var health: String { state.line }
    /// True when the owner has something to fix: the line shows in the warning colour.
    public var healthWarn: Bool { state.tone == .warn }
    /// The Home Connections row's pill, and the ChargePoint page hero's word.
    public var pill: String { state.pill }
    public var pillTone: StatusTone { state.tone }
    /// The hero's note: the full owner line when something is wrong, what the brain does otherwise.
    public var heroNote: String { state.tone == .warn ? state.fullLine : CpBrainSettingsText.heroNote }
    /// A sign-in the owner must fix (Home Assistant's, or the brain's ChargePoint sign-in): the
    /// Home tile shows it as needing sign-in.
    public var signInIssue: Bool { state.pill == CpBrainSettingsText.pillSignInIssue }
    /// The Home Connections row's subtitle: where ChargePoint runs, or what is wrong.
    public var homeSubtitle: String { state.tone == .warn ? state.fullLine : CpBrainSettingsText.homeRunsOn }

    /// "5 min ago", "just now", or "Not yet" before Hearth first heard from the brain.
    public func lastSyncText(now: Date) -> String {
        lastSync.map { homeAgoText(since: $0, now: now) } ?? CpBrainSettingsText.notYet
    }

    private struct State {
        let line: String
        let pill: String
        let tone: StatusTone
        /// Where `line` is shortened beside its action row, the binding owner copy.
        var full: String?
        var fullLine: String { full ?? line }
    }

    private var state: State {
        typealias T = CpBrainSettingsText
        if verdict.haSignInNeeded { return State(line: T.haSignIn, pill: T.pillSignInIssue, tone: .warn) }
        switch verdict.mode {
        case .off, .on: break
        case .notAllowed: return State(line: HaBrainText.notAllowed, pill: T.pillNotAllowed, tone: .warn)
        case .unreachable:
            return State(line: T.unreachableShort, pill: T.pillNotAnswering, tone: .warn, full: HaBrainText.unreachable)
        }
        if lastReadFailed { return State(line: T.lastReadFailed, pill: T.pillNotChecked, tone: .neutral) }
        if phoneUnsupported { return State(line: T.updateHearth, pill: T.pillUpdate, tone: .warn) }
        switch signIn {
        // The brain answered the probe, but its health is unknown: never the ok tone.
        case .unread: return State(line: T.connected, pill: T.connected, tone: .neutral)
        case .startingUp: return State(line: T.startingUp, pill: T.startingUp, tone: .neutral)
        case .health(let health): return Self.state(health)
        }
    }

    private static func state(_ health: CpBrainSignIn) -> State {
        typealias T = CpBrainSettingsText
        switch health {
        case .signedIn: return State(line: T.signedIn, pill: T.connected, tone: .ok)
        case .signingIn: return State(line: T.signingIn, pill: T.signingIn, tone: .neutral)
        case .retrying: return State(line: T.retrying, pill: T.signingIn, tone: .neutral)
        case .rejected: return State(line: T.rejected, pill: T.pillSignInIssue, tone: .warn)
        case .blocked: return State(line: T.blocked, pill: T.pillBlocked, tone: .warn)
        case .capped: return State(line: T.capped, pill: T.pillNeedsAttention, tone: .warn)
        case .noCredentials: return State(line: T.noCredentials, pill: T.pillSignInIssue, tone: .warn)
        }
    }
}

/// The brain-mode Settings and Home copy, in one place.
public enum CpBrainSettingsText {
    public static let runsOn = "Runs on: Home Assistant (Hearth Brain)"
    public static let lastSyncTitle = "Last sync"
    public static let brainPageTitle = "Hearth Brain page"
    public static let brainPageSubtitle = "Sign-in, place and request log, in Home Assistant"
    public static let heroNote = "Hearth Brain in Home Assistant signs in and runs the waitlist."
    public static let openChargePoint = "Open the ChargePoint app"
    public static let openChargePointSubtitle = "Join or leave there until Hearth Brain answers"
    public static let checkingTitle = "Checking"
    public static let checkingSubtitle = "Whether Hearth Brain runs ChargePoint for this home"
    public static let waitlistFootnote = "Auto-waitlist, accept mode and alerts are set on the Hearth Brain page."
    static let homeRunsOn = "Runs on Hearth Brain"
    static let notYet = "Not yet"
    static let connected = "Connected"
    static let signedIn = "Signed in"
    static let signingIn = "Signing in"
    static let retrying = "Retrying sign-in"
    static let startingUp = "Starting up"
    static let rejected = "Sign-in rejected — update it on the Hearth Brain page"
    static let blocked = "Blocked by ChargePoint — see the Hearth Brain page"
    static let capped = "Sign-in limit reached — see the Hearth Brain page"
    static let noCredentials = "Not signed in — add it on the Hearth Brain page"
    /// The Runs-on row's short form of `HaBrainText.unreachable`; "Open the ChargePoint app" is
    /// the row right below it.
    static let unreachableShort = "Hearth Brain isn’t answering"
    static let updateHearth = CpBrainText.updateHearth
    static let haSignIn = "Sign in to Home Assistant again"
    static let pillSignInIssue = "Sign-in issue"
    static let pillNotAllowed = "Not allowed"
    static let pillNotAnswering = "No answer"
    static let pillBlocked = "Blocked"
    static let pillNeedsAttention = "Needs attention"
    static let pillUpdate = "Update"
    static let lastReadFailed = "Hearth Brain didn’t answer the last check"
    static let pillNotChecked = "Not checked"
}

/// The brain's own sign-in health and phone view version from one snapshot, kept in the App Group
/// beside Task 3's view record (which keeps neither), so Home and Settings show the last read's
/// health. Stamped with the brain's `now`; newer wins.
public struct CpBrainHealthRecord: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    public static let recordName = "cp-brain-health"

    public let version: Int
    public let scope: String
    public let brainNow: Date
    /// nil: unread or not known to this Hearth; `startingUp` is stored as `startingUp`.
    private let health: String?
    public let phoneUnsupported: Bool

    private static let startingUp = "startingUp"

    /// Nil when the body has no brain `now` (not a snapshot).
    public init?(scope: String, json: Data) {
        let decoded = CpBrainViewDecoder.decode(json)
        let now: Date
        switch decoded {
        case .view(let at, _), .notReadYet(let at), .unsupportedVersion(let at), .brainTooOld(let at): now = at
        case .malformed: return nil
        }
        let read = CpBrainSnapshotRead(json: json)
        version = Self.currentVersion
        self.scope = scope; brainNow = now; phoneUnsupported = read.phoneUnsupported
        switch read.signIn {
        case .unread: health = nil
        case .startingUp: health = Self.startingUp
        case .health(let value): health = value.rawValue
        }
    }

    public var signIn: CpBrainSignInRead {
        guard let health else { return .unread }
        if health == Self.startingUp { return .startingUp }
        return CpBrainSignIn(rawValue: health).map(CpBrainSignInRead.health) ?? .unread
    }

    /// The record to store: `incoming` when it is newer or another account's; nil keeps `stored`.
    public static func newer(stored: CpBrainHealthRecord?, incoming: CpBrainHealthRecord) -> CpBrainHealthRecord? {
        guard let stored, stored.scope == incoming.scope else { return incoming }
        return incoming.brainNow > stored.brainNow ? incoming : nil
    }

    public static func decode(_ data: Data?) -> CpBrainHealthRecord? {
        guard let data, let record = try? JSONDecoder().decode(CpBrainHealthRecord.self, from: data),
              record.version == currentVersion else { return nil }
        return record
    }
}

/// Home's ChargePoint widget counts as set up while Hearth Brain runs ChargePoint (the phone is
/// signed out of ChargePoint then); outside brain mode it follows the phone's sign-in.
public func cpHomeChargePointSignedIn(phoneSignedIn: Bool, brain: CpBrainStatus?) -> Bool {
    brain != nil || phoneSignedIn
}

/// Home's ChargePoint tile needs sign-in: in brain mode only for a sign-in the owner must fix
/// (`CpBrainStatus.signInIssue`), never for the phone's own ChargePoint sign-in.
public func cpHomeNeedsSignIn(phone: CpConnectionStatus, brain: CpBrainStatus?) -> Bool {
    brain.map(\.signInIssue) ?? (phone == .needsSignIn)
}
