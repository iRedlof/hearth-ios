import CryptoKit
import Foundation

// Hearth Brain pushes, the phone's registration (Phase 3b, I2–I4). The app collects its tokens
// (alerts, push-to-start, one per Live Activity) and tells the brain, through Home Assistant,
// where to push. Pure rules here; the app's `CpPushCenter` wires ActivityKit, UIKit and HaClient.
// Tokens are secrets: none is ever logged, and none is kept outside this process's memory.

/// An APNs token as the brain keeps it: hex, lowercase.
public func cpPushTokenHex(_ token: Data) -> String {
    token.map { String(format: "%02x", $0) }.joined()
}

/// This install's id: a random lowercase UUID, kept in the App Group (it survives updates), never
/// derived from the hardware. Every brain command names it (`deviceId`), so a run is pushed only
/// to the phone that started it.
public enum CpPushInstallId {
    /// The App Group record's name (`CpBrainModeFileStorage`).
    public static let recordName = "cp-push-install-id"

    /// The kept id; when there is none, or it is damaged, a new one is made and kept. Under the
    /// storage's cross-process lock, so the app and the widget extension never make two.
    public static func resolve(_ storage: any CpBrainModeStorage, make: () -> UUID = UUID.init) throws -> String {
        var id = ""
        try storage.update { data in
            if let kept = valid(data) {
                id = kept
                return nil
            }
            id = make().uuidString.lowercased()
            return Data(id.utf8)
        }
        return id
    }

    static func valid(_ data: Data?) -> String? {
        guard let data, let text = String(data: data, encoding: .utf8),
              let uuid = UUID(uuidString: text), uuid.uuidString.lowercased() == text else { return nil }
        return text
    }
}

/// Which APNs gateway this build's tokens belong to, from how it is signed: an Xcode install embeds
/// its development profile (sandbox); TestFlight and the App Store embed none (production).
public enum CpPushEnvironmentRule {
    static let key = "<key>aps-environment</key>"

    public static func environment(embeddedProfile: Data?, simulator: Bool) -> CpPushEnvironment {
        if simulator { return .sandbox }
        guard let embeddedProfile else { return .production }
        // The profile is a signed envelope around a plain XML plist; only the key's string is read.
        let text = String(decoding: embeddedProfile, as: UTF8.self)
        guard let key = text.range(of: key),
              let open = text.range(of: "<string>", range: key.upperBound..<text.endIndex),
              let close = text.range(of: "</string>", range: open.upperBound..<text.endIndex) else { return .sandbox }
        let value = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value == "production" ? .production : .sandbox
    }
}

/// What a registration needs from the app at the moment it is sent.
public struct CpPushContext: Sendable, Equatable {
    /// Hearth Brain runs ChargePoint for this home (`CpBrainVerdict.runsChargePoint`).
    public let brainMode: Bool
    public let deviceId: String
    public let environment: CpPushEnvironment
    /// The signed-in Home Assistant account (`HaConfigStore.requestScope()`).
    public let scope: String

    public init(brainMode: Bool, deviceId: String, environment: CpPushEnvironment, scope: String) {
        self.brainMode = brainMode; self.deviceId = deviceId; self.environment = environment; self.scope = scope
    }
}

/// What one registration came to.
public enum CpPushSendOutcome: Sendable, Equatable {
    case registered
    /// The owner's line (no HTTP code, no token).
    case failed(String)
    /// Home Assistant has no push route (a Hearth Brain from before pushes, or none at all): it
    /// holds nothing of this phone.
    case notSupported

    /// The Settings row's line for a send that did not register.
    public var line: String? {
        switch self {
        case .registered: nil
        case .failed(let line): line
        case .notSupported: HaBrainText.pushNeedsUpdate
        }
    }

    /// The outcome of one `HaClient.brainRegisterPush` call. The brain's own rule for a refusal is
    /// not the owner's to read; the plain line stands for it.
    public static func of(_ call: () async throws -> HaBrainPushReply) async -> CpPushSendOutcome {
        do {
            switch try await call() {
            case .registered: return .registered
            case .refused: return .failed(HaBrainText.pushRefused)
            }
        } catch let error as HaError where error.code == 404 {
            return .notSupported
        } catch {
            return .failed(friendlyError(error))
        }
    }
}

/// What the brain last took (a 204 for a registration with tokens), kept by the app across
/// launches: a digest of the body and when, never a token. nil: the brain holds nothing of this
/// phone (never registered, or forgotten).
public struct CpPushSentRecord: Codable, Sendable, Equatable {
    public let digest: String
    public let at: Date

    public init(digest: String, at: Date) { self.digest = digest; self.at = at }

    public init(_ registration: CpPushRegistration, at: Date) {
        self.init(digest: Self.digest(registration), at: at)
    }

    /// SHA-256 of the body, in hex. A body that cannot be encoded matches nothing.
    static func digest(_ registration: CpPushRegistration) -> String {
        guard let body = try? registration.body() else { return "" }
        return SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    }

    func covers(_ registration: CpPushRegistration, now: Date) -> Bool {
        digest == Self.digest(registration) && now.timeIntervalSince(at) < CpPushRegistrar.refreshAfter
    }
}

/// Keeps the phone's tokens and registers them with Hearth Brain:
/// - on any token change, a move into or out of brain mode, and each return to the foreground
///   (`nudge`), after `debounce` without another change;
/// - only when the body differs from the last one the brain took (`CpPushSentRecord`, across
///   launches), or that was a day ago, so a brain that lost its file hears from the phone again;
/// - outside brain mode only once, the empty registration, when the brain may still hold this
///   phone. Otherwise nothing is ever sent.
public actor CpPushRegistrar {
    public typealias Sleep = @Sendable (TimeInterval) async -> Void
    public static let debounce: TimeInterval = 2
    /// The same body is sent again after this long.
    public static let refreshAfter: TimeInterval = 24 * 60 * 60

    private let context: @Sendable () -> CpPushContext?
    private let send: @Sendable (CpPushRegistration) async -> CpPushSendOutcome
    private let rememberSent: @Sendable (CpPushSentRecord?) -> Void
    private let outcomeChanged: @Sendable (CpPushSendOutcome?) -> Void
    private let now: @Sendable () -> Date
    private let sleep: Sleep

    private var alertToken: String?
    private var pushToStartToken: String?
    /// Activity id → its update token.
    private var activityTokens: [String: String] = [:]
    private var sent: CpPushSentRecord?
    private var generation = 0
    private var pending: Task<Void, Never>?
    private var flushing = false
    private var flushAgain = false
    /// The last registration's outcome, for the Settings row; nil before the first. Each change is
    /// announced (`outcomeChanged`), so the row follows it.
    public private(set) var lastOutcome: CpPushSendOutcome? {
        didSet { if lastOutcome != oldValue { outcomeChanged(lastOutcome) } }
    }

    public init(context: @escaping @Sendable () -> CpPushContext?,
                send: @escaping @Sendable (CpPushRegistration) async -> CpPushSendOutcome,
                sent: CpPushSentRecord?, rememberSent: @escaping @Sendable (CpPushSentRecord?) -> Void,
                outcomeChanged: @escaping @Sendable (CpPushSendOutcome?) -> Void = { _ in },
                now: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping Sleep = CpBrainCommandRun.realSleep) {
        self.context = context; self.send = send; self.sent = sent
        self.rememberSent = rememberSent; self.outcomeChanged = outcomeChanged; self.now = now; self.sleep = sleep
    }

    public func setAlertToken(_ token: String?) {
        guard token != alertToken else { return }
        alertToken = token
        schedule()
    }

    public func setPushToStartToken(_ token: String?) {
        guard token != pushToStartToken else { return }
        pushToStartToken = token
        schedule()
    }

    /// nil: the activity ended, so its token leaves the registration.
    public func setActivityToken(_ token: String?, for activityId: String) {
        guard activityTokens[activityId] != token else { return }
        activityTokens[activityId] = token
        schedule()
    }

    /// The ids of the activities whose tokens are kept.
    public var trackedActivities: Set<String> { Set(activityTokens.keys) }

    /// The foreground, or a move into or out of brain mode: registers if anything changed.
    public func nudge() { schedule() }

    /// Waits for the registration a change scheduled (tests, and the Settings row's first read).
    public func idle() async {
        while let task = pending {
            await task.value
            if pending == task { break }
        }
    }

    private func schedule() {
        generation += 1
        let turn = generation
        let wait = sleep
        pending = Task { [weak self] in
            await wait(Self.debounce)
            await self?.fire(turn)
        }
    }

    private func fire(_ turn: Int) async {
        guard turn == generation else { return }
        if flushing {
            flushAgain = true
            return
        }
        flushing = true
        defer { flushing = false }
        repeat {
            flushAgain = false
            await flushOnce()
        } while flushAgain
    }

    private func flushOnce() async {
        guard let context = context() else { return }
        // Outside brain mode the only thing ever said is "forget this phone".
        let body = context.brainMode ? registration(context) : registration(context).forgetting()
        if body.forgetsDevice {
            guard sent != nil else { return }   // the brain holds nothing of this phone
        } else if sent?.covers(body, now: now()) == true {
            // The brain took this very body (this launch or an earlier one): pushes are on.
            lastOutcome = .registered
            return
        }
        let outcome = await send(body)
        lastOutcome = outcome
        switch outcome {
        case .registered:
            sent = body.forgetsDevice ? nil : CpPushSentRecord(body, at: now())
        case .notSupported where body.forgetsDevice:
            // No push route: nothing there to forget, so the forget is not tried again.
            sent = nil
        case .notSupported, .failed:
            return
        }
        rememberSent(sent)
    }

    /// The whole push state; activity tokens in their activities' order, so one state is one body.
    func registration(_ context: CpPushContext) -> CpPushRegistration {
        CpPushRegistration(deviceId: context.deviceId, environment: context.environment, scope: context.scope,
                           alertToken: alertToken, pushToStartToken: pushToStartToken,
                           activityTokens: activityTokens.sorted { $0.key < $1.key }.map(\.value))
    }
}

// MARK: - The Settings row (I7)

/// The Hearth Brain group's push row.
public struct CpPushRow: Sendable, Equatable {
    public let title: String
    public let subtitle: String
    public let warn: Bool
    /// The fix is a switch on this iPhone (notifications, Live Activities): a tap opens Hearth's
    /// Settings.
    public let opensSettings: Bool

    public init(title: String, subtitle: String, warn: Bool, opensSettings: Bool = false) {
        self.title = title; self.subtitle = subtitle; self.warn = warn; self.opensSettings = opensSettings
    }

    /// "Pushes: on", or "Pushes: off" with what to change first: the phone's own switches, then
    /// what the brain said.
    public static func make(notificationsAllowed: Bool, activitiesEnabled: Bool,
                            outcome: CpPushSendOutcome?) -> CpPushRow {
        let reasons = [notificationsAllowed ? nil : CpPushText.allowNotifications,
                       activitiesEnabled ? nil : CpPushText.activitiesOff].compactMap { $0 }
        if !reasons.isEmpty {
            return CpPushRow(title: CpPushText.off, subtitle: reasons.joined(separator: " · "), warn: true,
                             opensSettings: true)
        }
        switch outcome {
        case .registered?: return CpPushRow(title: CpPushText.on, subtitle: CpPushText.onSubtitle, warn: false)
        case let failed?: return CpPushRow(title: CpPushText.off, subtitle: failed.line ?? "", warn: true)
        case nil: return CpPushRow(title: CpPushText.off, subtitle: CpPushText.registering, warn: false)
        }
    }
}

public enum CpPushText {
    public static let on = "Pushes: on"
    public static let off = "Pushes: off"
    public static let onSubtitle = "Lock Screen and alerts from Hearth Brain, with Hearth closed"
    public static let registering = "Telling Hearth Brain where to send them"
    public static let allowNotifications = "Allow notifications"
    public static let activitiesOff = "Live Activities off"
}
