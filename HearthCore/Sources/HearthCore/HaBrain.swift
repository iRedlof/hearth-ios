import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What `GET /api/hearth_brain/snapshot` says about the Hearth Brain integration (spec §5.4).
/// Only an answer Home Assistant itself delivered says anything about a brain; no answer is
/// `.noAnswer`, so a LAN-only Home Assistant off-network never looks like brain mode.
public enum HaBrainProbe: Sendable, Equatable {
    /// 200: the integration is installed, this user is allowlisted and the brain answered.
    case present
    /// 404: Home Assistant has no Hearth Brain integration.
    case notInstalled
    /// 403: installed, but this Home Assistant user is not on its allowlist.
    case notAllowed
    /// 503 or 502 from the integration: brain mode, but the brain is not answering.
    case unreachable
    /// Home Assistant refused the sign-in (a 401, or the token renewal was refused): the existing
    /// Home Assistant sign-in prompt, never a ChargePoint one.
    case signedOut
    /// Nothing usable came back (a network failure, a timeout, a cancelled call, or a status the
    /// integration never sends): nothing is known, so the caller keeps what it knew before.
    case noAnswer
}

/// The brain's answer to `POST /api/hearth_brain/command`.
public enum HaBrainCommandReply: Sendable, Equatable {
    /// 202: queued under this (lowercase) request id; its outcome appears in the snapshot.
    case accepted(requestId: String)
    /// 409 `watch-only`: the brain will not act on the account yet.
    case watchOnly
    /// 409 `no-location`: the owner has not chosen a location on the Hearth Brain page.
    case noLocation
    /// 429: too many commands waiting.
    case tooMany
    /// 400, 413 or another 409: the brain's own reason (`HaBrainText.commandRefused` without one).
    case refused(String)
}

/// Where on the phone the owner sent a brain command (`via`, brain 0.3.2): the brain's request row
/// says "Received from iPhone (Settings)". The brain keeps only this fixed set and drops anything
/// else, so a word it does not know never fails a command.
public enum HaBrainCommandVia: String, Sendable, Equatable, CaseIterable {
    /// Settings › ChargePoint (Auto-waitlist, watch-only).
    case settings
    /// The app's own ChargePoint card: Home's pull to refresh, and opening the app (their plug
    /// check). The app's confirm sheets open from widget keys, so their answers say `widget`.
    case card
    /// The ChargePoint widget on the Home or Lock Screen: its keys, and the confirm sheet a key opens.
    case widget
    /// The ChargePoint Live Activity (Lock Screen or Dynamic Island).
    case liveActivity
    /// The commute's charge-now step.
    case commute
    /// A Shortcut or Siri (an App Intent run outside the widget and the Live Activity).
    case intent
}

/// User-facing lines for the brain calls. No HTTP code, no id; none reads as a sign-in prompt
/// (`beaconNeedsSignIn`), which stays reserved for Home Assistant's own 401.
public enum HaBrainText {
    public static let notAllowed = "Your Home Assistant user isn’t allowed to use Hearth Brain"
    public static let notInstalled = "Hearth Brain isn’t installed in Home Assistant"
    public static let unreachable = "Hearth Brain isn’t answering — open the ChargePoint app"
    public static let brainError = "Hearth Brain couldn’t answer — try again in a moment"
    public static let commandRefused = "Hearth Brain couldn’t take that request"
    public static let badRequestId = "Couldn’t send that to Hearth Brain"
    /// The push route is missing: a Hearth Brain from before pushes (0.2.5).
    public static let pushNeedsUpdate = "Update Hearth Brain to get pushes on this iPhone"
    /// The brain refused the registration without saying why.
    public static let pushRefused = "Hearth Brain couldn’t take this iPhone’s pushes"
    /// 409 `not-bound`: this iPhone has no Hearth Brain account yet.
    public static let notBound = "Set up ChargePoint on Hearth Brain in Settings"
    /// 423 `paused`: the account is paused on the Hearth Brain page.
    public static let paused = "Paused on the Brain page"
    /// 501 `brain-too-old`: the brain predates the phone routes (0.2).
    public static let brainTooOld = "Update Hearth Brain to change this from iPhone"
    /// This install has no id to name itself with (the App Group is unavailable).
    public static let noInstall = "Couldn’t name this iPhone to Hearth Brain — try again"
    /// 409 `account-bound`: re-linking a bound account needs an Unlink first (ruling M1).
    public static let accountBound = "That account is linked to another iPhone — unlink it on the Brain page first"
    /// 409 `accounts-full`.
    public static let accountsFull = "Hearth Brain has no room for another account"
    /// 409 `account-in-other-instance` (ruling M2).
    public static let accountInOtherInstance = "That ChargePoint account is already on the other Hearth Brain"
    /// 404 `unknown-account`: the account was removed on the Brain page meanwhile.
    public static let accountGone = "That account isn’t on Hearth Brain any more — check the Brain page"
    /// 409 `duplicate-email`: another account on this brain already has that sign-in.
    public static let duplicateEmail = "That ChargePoint account is already on Hearth Brain"
    /// 409 `unknown-location`: the place was not one the brain offered (or it forgot it).
    public static let unknownLocation = "That place isn’t offered any more — search again"
    /// 409 `run-active`: the place can’t change during a run.
    public static let runActive = "Can’t change the place while Hearth Brain is running a charge"
    /// 502 `chargepoint unavailable` on a location search.
    public static let chargePointUnavailable = "ChargePoint isn’t answering — try again in a moment"
    /// 409 `unknown-charger`: an excluded charger is no longer the saved site's (brain 0.3.6).
    public static let unknownCharger = "That charger list is out of date — reload it and try again"
    /// More excluded chargers than the brain keeps (`CpBrainSettingsPatch.maxExcludedChargers`).
    public static let tooManyExcluded = "Exclude at most \(CpBrainSettingsPatch.maxExcludedChargers) chargers"
    /// A plain Home Assistant 404 on an account call: the integration has no such route yet.
    public static let integrationTooOld = "Update the Hearth Brain integration in Home Assistant to change this from iPhone"
    /// The integration's 501 `brain-too-old` on an account call: the add-on has no such route yet.
    public static let addOnTooOld = "Update the Hearth Brain add-on to change this from iPhone"
    /// 409 `no-location` on the charger list: no site is saved to list.
    public static let noStationsLocation = "Choose a place first — its chargers come from Hearth Brain’s read of it"
}

// MARK: - Instance

/// Which Hearth Brain add-on this build talks to (spec §3, §7): a Release build on an iPhone only
/// production; a Debug build the sandbox unless its Info.plist says exactly `production`; every
/// Simulator build the sandbox. There is no switch in the app.
public enum HaBrainInstance: String, Sendable, Equatable, CaseIterable {
    case production, sandbox

    /// The Info.plist key project.yml sets per configuration.
    public static let infoPlistKey = "HearthBrainInstance"

    /// The rule, apart from the build: the Simulator always the sandbox; Release always
    /// production; Debug its Info.plist's exact `production`, anything else the sandbox.
    public static func resolve(infoPlist value: Any?, debug: Bool, simulator: Bool) -> HaBrainInstance {
        if simulator { return .sandbox }
        guard debug else { return .production }
        return value as? String == production.rawValue ? .production : .sandbox
    }

    /// This build's instance (app or widget extension: each reads its own Info.plist).
    public static var bundled: HaBrainInstance {
        resolve(infoPlist: Bundle.main.object(forInfoDictionaryKey: infoPlistKey), debug: buildIsDebug,
                simulator: buildIsSimulator)
    }

    static var buildIsDebug: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static var buildIsSimulator: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// Only production has today's unprefixed routes to fall back to: the sandbox never does, so
    /// a Debug build can never reach production by falling back.
    var hasLegacyRoutes: Bool { self == .production }
}

/// The brain calls a phone makes, and the phone route of each (`/api/hearth_brain/{instance}/phone/…`).
/// Only snapshot, command and push have a legacy route; account control needs a 0.3 brain.
enum HaBrainEndpoint: String, Sendable {
    case snapshot, command, push, link, credentials, settings, locations
    /// The saved site's chargers (brain 0.3.6).
    case stations = "location/stations"
    /// The phone's own diagnostics upload (brain 0.3.26).
    case diagnostics

    var phonePath: String {
        self == .snapshot ? "snapshot?client=\(HaBrainPath.source)" : rawValue
    }

    /// Only reads take the legacy memo. A command or a push always tries the phone route first:
    /// after a promotion the legacy routes act on the first-bound account, which may be another
    /// phone's, so an act or a registration never goes there on an old guess.
    var takesLegacyMemo: Bool { self == .snapshot }

    var legacyPath: String? {
        switch self {
        case .snapshot: HaBrainPath.snapshot
        case .command: HaBrainPath.command
        case .push: HaBrainPath.push
        case .link, .credentials, .settings, .locations, .stations, .diagnostics: nil
        }
    }
}

/// Production calls that found no phone route (a 0.2 brain, or an integration from before them)
/// go straight to the legacy route for `lifetime`, so each call is not made twice; then the phone
/// route is asked again, so a promoted brain is found within minutes. Per Home Assistant, in
/// memory only.
final class HaBrainLegacyMemo: @unchecked Sendable {
    static let shared = HaBrainLegacyMemo()
    static let lifetime: TimeInterval = 600

    private let lock = NSLock()
    private var until: [String: Date] = [:]

    func prefersLegacy(_ baseUrl: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let end = until[baseUrl.trimmedTrailingSlash] else { return false }
        return now < end
    }

    func remember(_ baseUrl: String, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        until[baseUrl.trimmedTrailingSlash] = now.addingTimeInterval(Self.lifetime)
    }

    /// A 0.3 brain answered on the phone route: the legacy route is no longer wanted.
    func forget(_ baseUrl: String) {
        lock.lock(); defer { lock.unlock() }
        until[baseUrl.trimmedTrailingSlash] = nil
    }
}

enum HaBrainPath {
    static let root = "/api/hearth_brain"
    /// The header naming this install (`CpPushIdentity.installId`), which the brain binds to one
    /// account (ruling M1). The integration strips any other `X-Hearth-*` header.
    static let installHeader = "X-Hearth-Install"
    static let tooOldReason = "brain-too-old"
    /// The probe and every read name the iPhone, so the brain keeps `clients.iphone.lastReadAt`.
    static let snapshot = "/api/hearth_brain/snapshot?client=iphone"
    static let command = "/api/hearth_brain/command"
    static let push = "/api/hearth_brain/push"
    /// Every command Hearth on iPhone sends says it came from the iPhone.
    static let source = "iphone"
    /// The longest brain reason passed on in `.refused` (the brain's are one short sentence).
    static let maxReasonLength = 200
    /// `HaError` codes that mean Home Assistant refused the sign-in (see `isSignInRefusal`).
    static let signInRefusalCodes: Set<Int> = [400, 401, 403]

    static func phone(_ instance: HaBrainInstance, _ endpoint: HaBrainEndpoint) -> String {
        "\(root)/\(instance.rawValue)/phone/\(endpoint.phonePath)"
    }

    /// The install id as the header carries it: a UUID, lowercase; nil for anything else.
    static func install(_ raw: String?) -> String? {
        guard let raw, UUID(uuidString: raw) != nil else { return nil }
        return raw.lowercased()
    }
}

extension HaClient {
    /// Whether this Home Assistant has a Hearth Brain this user may use (`HaBrainProbe`), asked on
    /// this install's phone route. Never throws. Not linked yet (409 `not-bound`) or paused (423)
    /// is still brain mode: the brain owns ChargePoint, so the phone never runs it itself.
    public func brainProbe(_ instance: HaBrainInstance, install: String?) async -> HaBrainProbe {
        let data: Data, code: Int
        do {
            (data, code) = try await brainSend("GET", .snapshot, body: nil, instance: instance, install: install)
        } catch {
            return Self.isSignInRefusal(error) ? .signedOut : .noAnswer
        }
        switch code {
        case 200..<300:
            HaContactStore.recordContact(Date())
            return .present
        case 409 where Self.brainReason(data) == HaBrainReason.notBound: return .present
        case 423: return .present
        case 403: return .notAllowed
        case 404: return .notInstalled
        case 501 where Self.brainReason(data) == HaBrainPath.tooOldReason: return .unreachable
        case 502, 503: return .unreachable
        default: return .noAnswer
        }
    }

    /// Today's probe on the legacy route (production, no install id).
    func brainProbe() async -> HaBrainProbe { await brainProbe(.production, install: nil) }

    /// A refused Home Assistant sign-in: `send`'s 401, or `HaAuth` renewal refused by the token
    /// endpoint (400 revoked refresh token, 401/403 rejected or inactive user). A token endpoint
    /// that is down (5xx) or unreachable is no answer, not a sign-out.
    static func isSignInRefusal(_ error: Error) -> Bool {
        guard let ha = error as? HaError else { return false }
        return HaBrainPath.signInRefusalCodes.contains(ha.code)
    }

    /// What a `brainSnapshotJson()` failure says about the brain, exactly as `brainProbe()` would
    /// have read the same answer, so a fetch can update the brain-mode verdict without a second
    /// call. The brain's own statuses are told from a refused Home Assistant sign-in by their line
    /// (both can carry 400 or 403).
    public static func brainProbe(for error: Error) -> HaBrainProbe {
        if let ha = error as? HaError, ha == notBoundFailure || ha == pausedFailure { return .present }
        if let ha = error as? HaError, ha == tooOldFailure { return .unreachable }
        if let ha = error as? HaError, brainFailure(ha.code) == ha {
            switch ha.code {
            case 403: return .notAllowed
            case 404: return .notInstalled
            case 502, 503: return .unreachable
            default: return .noAnswer
            }
        }
        return isSignInRefusal(error) ? .signedOut : .noAnswer
    }

    /// The brain's snapshot JSON (the dashboard's `BrainSnapshot`, with the iPhone's `phone` view),
    /// undecoded, for this install's account. Throws `HaBrainText` lines for 403/404/409/423/503/5xx
    /// and the Home Assistant sign-in prompt for a 401 or a failed token renewal.
    public func brainSnapshotJson(_ instance: HaBrainInstance, install: String?) async throws -> Data {
        let (data, code) = try await brainSend("GET", .snapshot, body: nil, instance: instance, install: install)
        guard (200..<300).contains(code) else { throw Self.brainFailure(code, data) }
        HaContactStore.recordContact(Date())
        return data
    }

    /// Today's snapshot read on the legacy route (production, no install id).
    func brainSnapshotJson() async throws -> Data { try await brainSnapshotJson(.production, install: nil) }

    /// Sends one brain command word (`join`, `snooze`, `autoOn`, …) with `source: "iphone"`.
    /// `requestId` must be a UUID; it goes out lowercase and the 202 must echo it. `target` is the
    /// offer the owner was shown (`HaBrainTarget`, copied exactly from the snapshot); nil sends none.
    /// Refusals the brain explains are a reply; no brain to ask (403/404/503/5xx) throws.
    /// `install` is this install's id (`CpPushInstallId`): the header that picks the account, and
    /// the body's `deviceId`, so a run knows the phone that started it and pushes only to it (Phase
    /// 3b); one that is not a UUID is left out, never sent. `confirmed` is only for `watchOnlyOff`
    /// (ruling M7), after the owner confirmed it.
    public func brainCommand(_ command: String, requestId: String, minutes: Int?,
                             target: HaBrainTarget? = nil, stopTarget: HaBrainStopTarget? = nil,
                             confirmed: Bool = false, via: HaBrainCommandVia? = nil, instance: HaBrainInstance,
                             install: String?,
                             isAuthorized: (@Sendable () -> Bool)? = nil) async throws -> HaBrainCommandReply {
        let (id, body) = try Self.commandBody(command, requestId: requestId, minutes: minutes, target: target,
                                              stopTarget: stopTarget, deviceId: install, confirmed: confirmed,
                                              via: via)
        let (data, code) = try await brainSend("POST", .command, body: body, instance: instance, install: install,
                                               isAuthorized: isAuthorized)
        return try Self.commandReply(code: code, data: data, requestId: id)
    }

    /// Today's command on the legacy route: production, with `deviceId` in the body only.
    func brainCommand(_ command: String, requestId: String, minutes: Int?, target: HaBrainTarget? = nil,
                      stopTarget: HaBrainStopTarget? = nil, deviceId: String?) async throws -> HaBrainCommandReply {
        let (id, body) = try Self.commandBody(command, requestId: requestId, minutes: minutes, target: target,
                                              stopTarget: stopTarget, deviceId: deviceId, confirmed: false)
        let (data, code) = try await send("POST", HaBrainPath.command, body)
        return try Self.commandReply(code: code, data: data, requestId: id)
    }

    /// The command body, keys sorted, and its lowercase request id. `via` names where on the phone
    /// the owner sent it (the brain's request row: "Received from iPhone (Widget)"); nil sends none.
    static func commandBody(_ command: String, requestId: String, minutes: Int?, target: HaBrainTarget?,
                            stopTarget: HaBrainStopTarget?, deviceId: String?,
                            confirmed: Bool, via: HaBrainCommandVia? = nil) throws -> (id: String, body: Data) {
        guard UUID(uuidString: requestId) != nil else { throw HaError(HaBrainText.badRequestId) }
        let id = requestId.lowercased()
        var payload: [String: Any] = ["command": command, "source": HaBrainPath.source, "requestId": id]
        if let minutes { payload["minutes"] = minutes }
        if let target { payload["target"] = target.jsonObject }
        // Stop names its session, never an offer (`HaBrainStopTarget`).
        if let stopTarget { payload["target"] = stopTarget.jsonObject }
        if let deviceId = HaBrainPath.install(deviceId) { payload["deviceId"] = deviceId }
        if confirmed { payload["confirmed"] = true }
        if let via { payload["via"] = via.rawValue }
        return (id, try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))
    }

    // MARK: - Routing

    /// One brain call for this install. The phone route carries `X-Hearth-Install`. Production
    /// only: with no usable install id, or while the phone route is known missing, the legacy
    /// route is used; a phone route that is missing (a 0.2 brain's 501 `brain-too-old`, or an older
    /// integration's 404) is asked again on the legacy route. Account calls have no legacy route.
    func brainSend(_ method: String, _ endpoint: HaBrainEndpoint, query: String = "", body: Data?,
                   instance: HaBrainInstance, install: String?,
                   isAuthorized: (@Sendable () -> Bool)? = nil) async throws -> (Data, Int) {
        let legacy = instance.hasLegacyRoutes ? endpoint.legacyPath : nil
        let installId = HaBrainPath.install(install)
        let memo = HaBrainLegacyMemo.shared
        if let legacy, installId == nil || (endpoint.takesLegacyMemo && memo.prefersLegacy(config.baseUrl)) {
            return try await send(method, legacy, body, isAuthorized: isAuthorized)
        }
        guard let installId else { throw HaError(HaBrainText.noInstall) }
        let path = HaBrainPath.phone(instance, endpoint) + query
        let (data, code) = try await send(method, path, body, headers: [HaBrainPath.installHeader: installId],
                                          isAuthorized: isAuthorized)
        if Self.isPhoneRouteAnswer(code, data) { memo.forget(config.baseUrl) }
        guard let legacy, Self.isPhoneRouteMissing(code, data) else { return (data, code) }
        let fallback = try await send(method, legacy, body, isAuthorized: isAuthorized)
        // A 404 may be Home Assistant restarting: remembered only once the legacy route answers.
        if code == 501 || (200..<300).contains(fallback.1) { HaBrainLegacyMemo.shared.remember(config.baseUrl) }
        return fallback
    }

    /// The phone route is not there: the integration's 501 `brain-too-old` (a 0.2 brain), or Home
    /// Assistant's own 404 (an integration from before the routes, or none at all), which is plain
    /// text. A 404 that carries a brain reason (`unknown-account`) is a 0.3 brain's answer, never
    /// a missing route.
    /// A 0.3 brain answered on the phone route: a success, or a reply with its own reason (a 0.2
    /// brain can give neither there; `brain-too-old` is the integration speaking for one).
    static func isPhoneRouteAnswer(_ code: Int, _ data: Data) -> Bool {
        !isPhoneRouteMissing(code, data) && ((200..<300).contains(code) || brainReason(data) != nil)
    }

    static func isPhoneRouteMissing(_ code: Int, _ data: Data) -> Bool {
        (code == 404 && brainReason(data) == nil) || (code == 501 && brainReason(data) == HaBrainPath.tooOldReason)
    }

    static func commandReply(code: Int, data: Data, requestId: String) throws -> HaBrainCommandReply {
        let reason = brainReason(data)
        switch code {
        case 200..<300:
            guard let echoed = brainField(data, "requestId"), echoed.lowercased() == requestId else {
                throw HaError(HaBrainText.brainError, code: code)
            }
            HaContactStore.recordContact(Date())
            return .accepted(requestId: requestId)
        case 409 where reason == "watch-only": return .watchOnly
        case 409 where reason == "no-location": return .noLocation
        case 429: return .tooMany
        case 423: return .refused(HaBrainReason.paused)
        case 400, 409, 413: return .refused(reason ?? HaBrainText.commandRefused)
        default: throw brainFailure(code, data)
        }
    }

    static let notBoundFailure = HaError(HaBrainText.notBound, code: 409)
    static let pausedFailure = HaError(HaBrainText.paused, code: 423)
    static let tooOldFailure = HaError(HaBrainText.brainTooOld, code: 501)

    /// `brainFailure(code)`, with the brain's own words where it gives them: not linked yet,
    /// paused, or a brain from before the phone routes.
    static func brainFailure(_ code: Int, _ data: Data) -> HaError {
        switch (code, brainReason(data)) {
        case (409, HaBrainReason.notBound?): notBoundFailure
        case (423, _): pausedFailure
        case (501, HaBrainPath.tooOldReason?): tooOldFailure
        default: brainFailure(code)
        }
    }

    static func brainFailure(_ code: Int) -> HaError {
        switch code {
        case 403: return HaError(HaBrainText.notAllowed, code: code)
        case 404: return HaError(HaBrainText.notInstalled, code: code)
        case 503: return HaError(HaBrainText.unreachable, code: code)
        default: return HaError(HaBrainText.brainError, code: code)
        }
    }

    /// The brain's `{"error": …}`, trimmed and bounded; nil when absent or empty.
    static func brainReason(_ data: Data) -> String? {
        guard let raw = brainField(data, "error")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return String(raw.prefix(HaBrainPath.maxReasonLength))
    }

    static func brainField(_ data: Data, _ key: String) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return object?[key] as? String
    }
}

/// The brain's 0.3 refusal words (`BrainErrorCode`) the phone acts on.
enum HaBrainReason {
    static let notBound = "not-bound"
    static let paused = "paused"
    static let accountBound = "account-bound"
    static let accountsFull = "accounts-full"
    static let accountInOtherInstance = "account-in-other-instance"
    static let duplicateEmail = "duplicate-email"
    static let unknownAccount = "unknown-account"
    static let unknownLocation = "unknown-location"
    static let runActive = "run-active"
    static let unknownCharger = "unknown-charger"
    static let noLocation = "no-location"
}

/// `joinAuto`'s note when the join finished and Auto then could not go on (brain 0.3.11): the
/// brain's row starts with this, and the phone draws it as its own step ("Joined · Auto didn't
/// start", with Turn Auto on), never as a join that failed. Shared, so the two never drift.
public let CP_JOIN_AUTO_NOT_STARTED = "Joined, but Auto didn't start"

/// The brain's 409 for a request id already used by another command (brain 0.3.11): a phone's Try
/// again re-sends its id, and the same id with a different command is never that request.
public let CP_REQUEST_ID_REUSED = "request-id-reused"
