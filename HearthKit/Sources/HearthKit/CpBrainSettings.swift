import Foundation

/// Settings' and Home's words while Hearth Brain runs ChargePoint (spec §5.5): the "Runs on" row
/// with the brain's health, the last sync and the Hearth Brain page. Nil outside brain mode, so
/// the existing ChargePoint rows stay exactly as they are. No line carries an id, an HTTP code or
/// an ellipsis; every one wraps rather than truncates.
public struct CpBrainStatus: Sendable, Equatable {
    static let brainPagePath = "/dashboard/brain"

    public let verdict: CpBrainVerdict
    public let signIn: CpBrainSignInRead
    /// The brain's `phone` view is a version this Hearth cannot read.
    public let phoneUnsupported: Bool
    /// When Hearth last heard from the brain (`CpBrainHeard`), in any mode; nil when it never has.
    public let lastSync: Date?
    public let brainPage: URL?

    public init?(verdict: CpBrainVerdict?, signIn: CpBrainSignInRead, phoneUnsupported: Bool = false,
                 lastSync: Date?, haBaseUrl: String) {
        guard let verdict, verdict.runsChargePoint else { return nil }
        self.verdict = verdict
        self.signIn = signIn
        self.phoneUnsupported = phoneUnsupported
        self.lastSync = lastSync
        brainPage = Self.brainPage(haBaseUrl: haBaseUrl)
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
        if phoneUnsupported { return State(line: T.updateHearth, pill: T.pillUpdate, tone: .warn) }
        switch signIn {
        case .unread: return State(line: T.connected, pill: T.connected, tone: .ok)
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

    /// `<Home Assistant address>/dashboard/brain`; nil without an http(s) address with a host.
    static func brainPage(haBaseUrl: String) -> URL? {
        var base = haBaseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + brainPagePath),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false else { return nil }
        return url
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
    static let updateHearth = "Update Hearth to use this Hearth Brain"
    static let haSignIn = "Sign in to Home Assistant again"
    static let pillSignInIssue = "Sign-in issue"
    static let pillNotAllowed = "Not allowed"
    static let pillNotAnswering = "No answer"
    static let pillBlocked = "Blocked"
    static let pillNeedsAttention = "Needs attention"
    static let pillUpdate = "Update"
}
