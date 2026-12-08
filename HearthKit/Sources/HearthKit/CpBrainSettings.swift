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

/// The part of `GET /api/hearth_brain/snapshot` that Settings shows: the brain's sign-in health.
/// Anything unreadable, or a state this Hearth does not know, reads as `.unread`.
public struct CpBrainSnapshotRead: Sendable, Equatable {
    public let signIn: CpBrainSignInRead

    public init(json: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
            signIn = .unread; return
        }
        switch object["health"] {
        case is NSNull: signIn = .startingUp
        case let raw as String: signIn = CpBrainSignIn(rawValue: raw).map(CpBrainSignInRead.health) ?? .unread
        default: signIn = .unread
        }
    }
}

/// Settings' and Home's words while Hearth Brain runs ChargePoint (spec §5.5): the "Runs on" row
/// with the brain's health, the last sync and the Hearth Brain page. Nil outside brain mode, so
/// the existing ChargePoint rows stay exactly as they are. No line carries an id, an HTTP code or
/// an ellipsis; every one wraps rather than truncates.
public struct CpBrainStatus: Sendable, Equatable {
    static let brainPagePath = "/dashboard/brain"

    public let verdict: CpBrainVerdict
    public let signIn: CpBrainSignInRead
    /// When Hearth last read the brain; nil when it never has.
    public let lastSync: Date?
    public let brainPage: URL?

    public init?(verdict: CpBrainVerdict?, signIn: CpBrainSignInRead, lastSync: Date?, haBaseUrl: String) {
        guard let verdict, verdict.runsChargePoint else { return nil }
        self.verdict = verdict
        self.signIn = signIn
        self.lastSync = lastSync
        brainPage = Self.brainPage(haBaseUrl: haBaseUrl)
    }

    public var runsOnTitle: String { CpBrainSettingsText.runsOn }
    public var brainPageTitle: String { CpBrainSettingsText.brainPageTitle }
    public var brainPageSubtitle: String { CpBrainSettingsText.brainPageSubtitle }

    /// The health line under "Runs on".
    public var health: String { state.line }
    /// True when the owner has something to fix: the line shows in the warning colour.
    public var healthWarn: Bool { state.tone == .warn }
    /// The Home Connections row's pill.
    public var pill: String { state.pill }
    public var pillTone: StatusTone { state.tone }
    /// The Home Connections row's subtitle: where ChargePoint runs, or what is wrong.
    public var homeSubtitle: String { state.tone == .warn ? state.line : CpBrainSettingsText.homeRunsOn }

    /// "5 min ago", "just now", or "Not yet" before the first read.
    public func lastSyncText(now: Date) -> String {
        lastSync.map { homeAgoText(since: $0, now: now) } ?? CpBrainSettingsText.notYet
    }

    private struct State {
        let line: String
        let pill: String
        let tone: StatusTone
    }

    private var state: State {
        typealias T = CpBrainSettingsText
        if verdict.haSignInNeeded { return State(line: T.haSignIn, pill: T.pillNeedsSignIn, tone: .warn) }
        switch verdict.mode {
        case .off, .on: break
        case .notAllowed: return State(line: HaBrainText.notAllowed, pill: T.pillNotAllowed, tone: .warn)
        case .unreachable: return State(line: T.unreachable, pill: T.pillNotAnswering, tone: .warn)
        }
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
        case .rejected: return State(line: T.rejected, pill: T.pillNeedsSignIn, tone: .warn)
        case .blocked: return State(line: T.blocked, pill: T.pillBlocked, tone: .warn)
        case .capped: return State(line: T.capped, pill: T.pillNeedsAttention, tone: .warn)
        case .noCredentials: return State(line: T.noCredentials, pill: T.pillNeedsSignIn, tone: .warn)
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
    static let unreachable = "Hearth Brain isn’t answering"
    static let haSignIn = "Sign in to Home Assistant again"
    static let pillNeedsSignIn = "Needs sign-in"
    static let pillNotAllowed = "Not allowed"
    static let pillNotAnswering = "Not answering"
    static let pillBlocked = "Blocked"
    static let pillNeedsAttention = "Needs attention"
}
