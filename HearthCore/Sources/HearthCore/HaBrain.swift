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
}

enum HaBrainPath {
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
}

extension HaClient {
    /// Whether this Home Assistant has a Hearth Brain this user may use (`HaBrainProbe`). Never throws.
    public func brainProbe() async -> HaBrainProbe {
        let code: Int
        do {
            code = try await send("GET", HaBrainPath.snapshot, nil).1
        } catch {
            return Self.isSignInRefusal(error) ? .signedOut : .noAnswer
        }
        switch code {
        case 200..<300:
            HaContactStore.recordContact(Date())
            return .present
        case 403: return .notAllowed
        case 404: return .notInstalled
        case 502, 503: return .unreachable
        default: return .noAnswer
        }
    }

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
    /// undecoded. Throws `HaBrainText` lines for 403/404/503/5xx and the Home Assistant sign-in
    /// prompt for a 401 or a failed token renewal.
    public func brainSnapshotJson() async throws -> Data {
        let (data, code) = try await send("GET", HaBrainPath.snapshot, nil)
        guard (200..<300).contains(code) else { throw Self.brainFailure(code) }
        HaContactStore.recordContact(Date())
        return data
    }

    /// Sends one brain command word (`join`, `snooze`, `autoOn`, …) with `source: "iphone"`.
    /// `requestId` must be a UUID; it goes out lowercase and the 202 must echo it. `target` is the
    /// offer the owner was shown (`HaBrainTarget`, copied exactly from the snapshot); nil sends none.
    /// Refusals the brain explains are a reply; no brain to ask (403/404/503/5xx) throws.
    /// `deviceId` is this install's id (`CpPushInstallId`), so a run knows the phone that started
    /// it and pushes only to it (Phase 3b); one that is not a UUID is left out, never sent. It has
    /// no default, so no command path can leave it out by accident (nil is a deliberate "none").
    public func brainCommand(_ command: String, requestId: String, minutes: Int?,
                             target: HaBrainTarget? = nil, stopTarget: HaBrainStopTarget? = nil,
                             deviceId: String?) async throws -> HaBrainCommandReply {
        guard UUID(uuidString: requestId) != nil else { throw HaError(HaBrainText.badRequestId) }
        let id = requestId.lowercased()
        var payload: [String: Any] = ["command": command, "source": HaBrainPath.source, "requestId": id]
        if let minutes { payload["minutes"] = minutes }
        if let target { payload["target"] = target.jsonObject }
        // Stop names its session, never an offer (`HaBrainStopTarget`).
        if let stopTarget { payload["target"] = stopTarget.jsonObject }
        if let deviceId, UUID(uuidString: deviceId) != nil { payload["deviceId"] = deviceId.lowercased() }
        let body = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let (data, code) = try await send("POST", HaBrainPath.command, body)
        return try Self.commandReply(code: code, data: data, requestId: id)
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
        case 400, 409, 413: return .refused(reason ?? HaBrainText.commandRefused)
        default: throw brainFailure(code)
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

    private static func brainField(_ data: Data, _ key: String) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return object?[key] as? String
    }
}
