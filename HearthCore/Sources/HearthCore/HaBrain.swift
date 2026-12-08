import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What `GET /api/hearth_brain/snapshot` says about the Hearth Brain integration (spec §5.4).
public enum HaBrainProbe: Sendable, Equatable {
    /// 200: the integration is installed, this user is allowlisted and the brain answered.
    case present
    /// 404: Home Assistant has no Hearth Brain integration.
    case notInstalled
    /// 403: installed, but this Home Assistant user is not on its allowlist.
    case notAllowed
    /// 503, 502, any other status, or no answer (network, sign-in): installed or not, nobody to ask.
    case unreachable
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
}

enum HaBrainPath {
    static let snapshot = "/api/hearth_brain/snapshot"
    static let command = "/api/hearth_brain/command"
    /// Every command Hearth on iPhone sends says it came from the iPhone.
    static let source = "iphone"
    /// The longest brain reason passed on in `.refused` (the brain's are one short sentence).
    static let maxReasonLength = 200
}

extension HaClient {
    /// Whether this Home Assistant has a Hearth Brain this user may use. Never throws: anything
    /// that is not a clear 200, 403 or 404 is `.unreachable`.
    public func brainProbe() async -> HaBrainProbe {
        // A network failure, a cancelled call or a refused sign-in all mean "nobody to ask right
        // now". The verdict stays fail-safe (no on-device fallback); `brainSnapshotJson` surfaces
        // the actual reason, including the Home Assistant sign-in prompt.
        guard let reply = try? await send("GET", HaBrainPath.snapshot, nil) else { return .unreachable }
        switch reply.1 {
        case 200..<300:
            HaContactStore.recordContact(Date())
            return .present
        case 403: return .notAllowed
        case 404: return .notInstalled
        default: return .unreachable
        }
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
    /// `requestId` must be a UUID; it goes out lowercase and the 202 must echo it.
    /// Refusals the brain explains are a reply; no brain to ask (403/404/503/5xx) throws.
    public func brainCommand(_ command: String, requestId: String, minutes: Int?) async throws -> HaBrainCommandReply {
        guard UUID(uuidString: requestId) != nil else { throw HaError(HaBrainText.badRequestId) }
        let id = requestId.lowercased()
        var payload: [String: Any] = ["command": command, "source": HaBrainPath.source, "requestId": id]
        if let minutes { payload["minutes"] = minutes }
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
    private static func brainReason(_ data: Data) -> String? {
        guard let raw = brainField(data, "error")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return String(raw.prefix(HaBrainPath.maxReasonLength))
    }

    private static func brainField(_ data: Data, _ key: String) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return object?[key] as? String
    }
}
