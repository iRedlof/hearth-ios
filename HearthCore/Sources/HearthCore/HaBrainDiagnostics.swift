import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The brain's answer to a diagnostics upload (`POST …/phone/diagnostics`, brain 0.3.26), as the
/// phone acts on it. Only `.accepted` lets the phone delete what it sent.
public enum HaBrainDiagnosticsReply: Sendable, Equatable {
    /// 2xx: the entries are in the journal (`dropped` of them were not valid).
    case accepted(dropped: Int)
    /// No such route (Home Assistant's own 404, or the integration's 501 `brain-too-old`): keep the
    /// entries and ask again the next day.
    case tooOld
    /// 429, 503 or another outage: keep the entries and try again later.
    case later
    /// 400, 413 or another refusal of the body: keep the entries; asking again the same day would
    /// be refused the same way.
    case refused
}

extension HaClient {
    /// Uploads one encoded batch (`CpPhoneDiagnosticBatch.encode`) to this install's account. The
    /// phone route alone: there is no legacy route, so no other account can receive it. Throws only
    /// what `send` throws (no network, Home Assistant's sign-in).
    public func brainUploadDiagnostics(_ body: Data, instance: HaBrainInstance,
                                       install: String) async throws -> HaBrainDiagnosticsReply {
        let (data, code) = try await accountSend("POST", .diagnostics, body: body, instance: instance, install: install)
        return Self.diagnosticsReply(code: code, data: data)
    }

    static func diagnosticsReply(code: Int, data: Data) -> HaBrainDiagnosticsReply {
        if isPhoneRouteMissing(code, data) { return .tooOld }
        switch code {
        case 200..<300:
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return .accepted(dropped: object?["dropped"] as? Int ?? 0)
        case 400, 413:
            return .refused
        default:
            return .later
        }
    }
}
