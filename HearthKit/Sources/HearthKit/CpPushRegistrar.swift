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

/// Where a registration goes: the brain instance and the account this install is linked to (nil
/// before a link, or on a 0.2 brain). A body one brain or account took says nothing about another:
/// brain 0.3's migration deletes the 0.2 push tokens.
public struct CpPushDestination: Sendable, Equatable {
    public let instance: HaBrainInstance
    public let account: String?

    public init(instance: HaBrainInstance, account: String?) { self.instance = instance; self.account = account }
}

/// What a registration needs from the app at the moment it is sent.
public struct CpPushContext: Sendable, Equatable {
    /// Hearth Brain runs ChargePoint for this home (`CpBrainVerdict.runsChargePoint`).
    public let brainMode: Bool
    public let deviceId: String
    public let environment: CpPushEnvironment
    /// The signed-in Home Assistant account (`HaConfigStore.requestScope()`).
    public let scope: String
    public let destination: CpPushDestination
    /// The brain takes the activities' start time (`CpPushRegistration.activityStartedAt`, brain
    /// 0.3.2, known by its answers' `phone.updatedAt`). An older brain refuses the key.
    public let sendsActivityStart: Bool
    /// The brain's snapshot says it takes a widget push token (`capabilities.widgetPush`, 0.3.2).
    public let takesWidgetToken: Bool
    /// This iPhone can be pushed to start a Live Activity (iOS 17.2, Live Activities on), so a
    /// launch's first registration waits a little for that token (`CpPushRegistrar.pushToStartWait`).
    public let awaitsPushToStart: Bool

    public init(brainMode: Bool, deviceId: String, environment: CpPushEnvironment, scope: String,
                instance: HaBrainInstance = .production, account: String? = nil, sendsActivityStart: Bool = false,
                takesWidgetToken: Bool = false, awaitsPushToStart: Bool = false) {
        self.brainMode = brainMode; self.deviceId = deviceId; self.environment = environment; self.scope = scope
        destination = CpPushDestination(instance: instance, account: account)
        self.sendsActivityStart = sendsActivityStart
        self.takesWidgetToken = takesWidgetToken
        self.awaitsPushToStart = awaitsPushToStart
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
        } catch let error as HaError where error.code == 404 && error.message == HaBrainText.pushNeedsUpdate {
            // Home Assistant's own 404: no push route. A 0.3 brain's 404 has its own line.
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

    public init(_ registration: CpPushRegistration, destination: CpPushDestination, at: Date) {
        self.init(digest: Self.digest(registration, destination), at: at)
    }

    /// SHA-256 of the body, the instance and the linked account, in hex (a record from before
    /// they were named matches nothing, so it is sent once more). A body that cannot be encoded
    /// matches nothing.
    static func digest(_ registration: CpPushRegistration, _ destination: CpPushDestination) -> String {
        guard var data = try? registration.body() else { return "" }
        data.append(Data("\n\(destination.instance.rawValue)\n\(destination.account ?? "-")".utf8))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func covers(_ registration: CpPushRegistration, destination: CpPushDestination, now: Date) -> Bool {
        digest == Self.digest(registration, destination) && now.timeIntervalSince(at) < CpPushRegistrar.refreshAfter
    }
}

/// Keeps the phone's tokens and registers them with Hearth Brain:
/// - on any token change, a move into or out of brain mode, and each return to the foreground
///   (`nudge`), after `debounce` without another change;
/// - only when the body differs from the last one the brain took (`CpPushSentRecord`, across
///   launches), or that was a day ago, so a brain that lost its file hears from the phone again;
/// - outside brain mode only once, the empty registration, when the brain may still hold this
///   phone. Otherwise nothing is ever sent.
/// Why a launch has no push-to-start token (QA-47, QA-53), for the phone's diagnostics.
public enum CpPushToStartMissing: String, Equatable, Sendable {
    /// Live Activities on, and still none after the launch's wait.
    case afterWait
    /// Live Activities off for Hearth (or before iOS 17.2): none can come, so there was no wait.
    case activitiesOff
}

/// QA-53 (a): Live Activity authorization at a launch or foreground, as one phone diagnostic
/// (`liveActivity authorization`): the two switches and whether a push-to-start token is held,
/// never the token.
public struct CpLiveAuthorizationNote: Equatable, Sendable {
    public let name = "authorization"
    /// `areActivitiesEnabled`: "on" / "off".
    public let state: String
    /// `frequentPushesEnabled`: "frequentOn" / "frequentOff".
    public let reason: String
    public let hasToken: Bool

    public init(activitiesEnabled: Bool, frequentPushesEnabled: Bool, pushToStartPresent: Bool) {
        state = activitiesEnabled ? "on" : "off"
        reason = frequentPushesEnabled ? "frequentOn" : "frequentOff"
        hasToken = pushToStartPresent
    }
}

public actor CpPushRegistrar {
    public typealias Sleep = @Sendable (TimeInterval) async -> Void
    /// Holds the process's background time (UIKit's background task) and returns its release.
    public typealias HoldRuntime = @Sendable () async -> (@Sendable () async -> Void)
    public static let debounce: TimeInterval = 2
    /// The same body is sent again after this long.
    public static let refreshAfter: TimeInterval = 24 * 60 * 60
    /// How long a launch's first registration waits for the push-to-start token (QA-02): the brain
    /// replaces the phone's whole record, so a body sent without it loses the token there.
    public static let pushToStartWait: TimeInterval = 5

    private let context: @Sendable () -> CpPushContext?
    private let send: @Sendable (CpPushRegistration) async -> CpPushSendOutcome
    private let rememberSent: @Sendable (CpPushSentRecord?) -> Void
    private let outcomeChanged: @Sendable (CpPushSendOutcome?) -> Void
    /// ActivityKit's current push-to-start token (`Activity.pushToStartToken`), read at every send:
    /// `pushToStartTokenUpdates` need not yield on a launch (QA-02), and this copy is kept by iOS.
    private let systemPushToStartToken: @Sendable () -> String?
    private let now: @Sendable () -> Date
    private let sleep: Sleep
    private let holdRuntime: HoldRuntime
    /// iOS had no push-to-start token for this launch's first registration (QA-47), and why
    /// (QA-53): the phone's diagnostics record it (never a token), once per launch.
    private let pushToStartMissing: @Sendable (CpPushToStartMissing) -> Void

    private var alertToken: String?
    private var pushToStartToken: String?
    /// Activity id → its update token.
    private var activityTokens: [String: String] = [:]
    /// Activity id → when this phone started it (its own `Activity.request`), by the phone's clock.
    private var activityStarts: [String: Date] = [:]
    /// The WidgetKit push token (iOS 26), sent only to a brain that takes it.
    private var widgetToken: String?
    /// The brain refused a body with the widget token (a 400): it goes without it until the
    /// link or the token changes, so a brain that says it takes one but doesn't never costs pushes.
    private var widgetRefused = false
    /// This launch has already waited once for the push-to-start token.
    private var waitedForPushToStart = false
    /// QA-53: no push-to-start token this launch, so the next registration goes past the 24 h
    /// dedup, once: a phone whose token-less body never changes still reaches the brain each launch.
    private var sendsPastDedup = false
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
                systemPushToStartToken: @escaping @Sendable () -> String? = { nil },
                now: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping Sleep = CpBrainCommandRun.realSleep,
                holdRuntime: @escaping HoldRuntime = { { } },
                pushToStartMissing: @escaping @Sendable (CpPushToStartMissing) -> Void = { _ in }) {
        self.context = context; self.send = send; self.sent = sent
        self.rememberSent = rememberSent; self.outcomeChanged = outcomeChanged
        self.systemPushToStartToken = systemPushToStartToken; self.now = now; self.sleep = sleep
        self.holdRuntime = holdRuntime; self.pushToStartMissing = pushToStartMissing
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

    /// The widget extension's WidgetKit push token (`WidgetPushHandler`), nil when there is none.
    public func setWidgetToken(_ token: String?) {
        guard token != widgetToken else { return }
        widgetToken = token
        widgetRefused = false
        schedule()
    }

    /// nil: the activity ended, so its token leaves the registration. `startedAt`: when this
    /// phone started it (nil: started by the brain's push, or not known).
    public func setActivityToken(_ token: String?, for activityId: String, startedAt: Date? = nil) {
        let start = token == nil ? nil : startedAt ?? activityStarts[activityId]
        guard activityTokens[activityId] != token || activityStarts[activityId] != start else { return }
        activityTokens[activityId] = token
        activityStarts[activityId] = start
        schedule()
    }

    /// The ids of the activities whose tokens are kept.
    public var trackedActivities: Set<String> { Set(activityTokens.keys) }

    /// The foreground, or a move into or out of brain mode: registers if anything changed.
    public func nudge() { schedule() }

    /// This install was linked to an account (or its link changed): whatever an earlier brain or
    /// account took is forgotten, and the registration goes out to the new one.
    public func linkChanged() {
        sent = nil
        widgetRefused = false
        rememberSent(nil)
        schedule()
    }

    /// This install is no longer linked: what the old account's brain took is forgotten here (the
    /// brain forgets the phone itself when it leaves the account), so a later link to any account
    /// is sent in full. Nothing is sent now: no account would take it.
    public func unlinked() {
        sent = nil
        widgetRefused = false
        rememberSent(nil)
    }

    /// Waits for the registration a change scheduled (tests, and the Settings row's first read).
    public func idle() async {
        repeat {
            while let task = pending {
                await task.value
                if pending == task { break }
            }
            // A change made while a send waited is flushed by that send's own loop.
            if flushing { await Task.yield() }
        } while flushing
    }

    private func schedule() {
        // No context (outside brain mode, nothing ever registered): no send can happen, so no
        // background time is held and nothing is debounced; the next change with one sends all
        // that is held (QA-53 review: iOS now gives the alert token at every launch).
        guard context() != nil else { return }
        generation += 1
        let turn = generation
        let wait = sleep, hold = holdRuntime
        pending = Task { [weak self] in
            // Held from the change, across the debounce and any token wait, until the send is done:
            // a background wake is suspended within seconds (QA-03).
            let release = await hold()
            await wait(Self.debounce)
            await self?.fire(turn)
            await release()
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
        guard var context = context() else { return }
        if context.brainMode { await awaitPushToStart(context) }
        context = self.context() ?? context
        // Outside brain mode the only thing ever said is "forget this phone".
        let body = context.brainMode ? registration(context) : registration(context).forgetting()
        if body.forgetsDevice {
            guard sent != nil else { return }   // the brain holds nothing of this phone
        } else if !sendsPastDedup, sent?.covers(body, destination: context.destination, now: now()) == true {
            // The brain took this very body (this launch or an earlier one): pushes are on.
            lastOutcome = .registered
            return
        }
        if !body.forgetsDevice { sendsPastDedup = false }
        var outcome = await send(body)
        // A 400 for a body with the widget token: tried once more without it (a brain whose
        // snapshot said it takes one, but does not), and left out from now on.
        if body.widgetToken != nil, outcome == .failed(HaBrainText.pushRefused) {
            widgetRefused = true
            let without = registration(context)
            outcome = await send(without)
            lastOutcome = outcome
            if outcome == .registered {
                sent = CpPushSentRecord(without, destination: context.destination, at: now())
                rememberSent(sent)
            }
            return
        }
        lastOutcome = outcome
        switch outcome {
        case .registered:
            sent = body.forgetsDevice ? nil : CpPushSentRecord(body, destination: context.destination, at: now())
        case .notSupported where body.forgetsDevice:
            // No push route: nothing there to forget, so the forget is not tried again.
            sent = nil
        case .notSupported, .failed:
            return
        }
        rememberSent(sent)
    }

    /// Takes ActivityKit's own push-to-start token; when there is none yet, this launch's first
    /// registration waits once, `pushToStartWait`, for the stream or ActivityKit to have it. With
    /// Live Activities off (`awaitsPushToStart` false) none can come, so there is no wait. Either
    /// way a launch still without one says so at once and registers once past the dedup (QA-53).
    private func awaitPushToStart(_ context: CpPushContext) async {
        pushToStartToken = systemPushToStartToken() ?? pushToStartToken
        guard pushToStartToken == nil, !waitedForPushToStart else { return }
        waitedForPushToStart = true
        if context.awaitsPushToStart {
            await sleep(Self.pushToStartWait)
            pushToStartToken = systemPushToStartToken() ?? pushToStartToken
            guard pushToStartToken == nil else { return }
        }
        pushToStartMissing(context.awaitsPushToStart ? .afterWait : .activitiesOff)
        sendsPastDedup = true
    }

    /// The whole push state; activity tokens in their activities' order, so one state is one body.
    func registration(_ context: CpPushContext) -> CpPushRegistration {
        let started = activityTokens.keys.compactMap { activityStarts[$0] }.max()
        return CpPushRegistration(deviceId: context.deviceId, environment: context.environment, scope: context.scope,
                                  alertToken: alertToken, pushToStartToken: pushToStartToken,
                                  activityTokens: activityTokens.sorted { $0.key < $1.key }.map(\.value),
                                  activityStartedAt: context.sendsActivityStart ? started : nil,
                                  widgetToken: context.takesWidgetToken && !widgetRefused ? widgetToken : nil)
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
