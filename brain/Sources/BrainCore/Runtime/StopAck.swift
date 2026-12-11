import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// The words of stop's acknowledgement step.
enum StopAckNotes {
    static let stepLabel = "Acknowledgement"
    static let callName = "stop acknowledgement"
}

/// Stop's two requests, as the iPhone's owned stop sends them (`cpOwnedRequest`: the same URLs,
/// headers and bodies), and the acknowledgement's id in the stopSession reply.
enum StopAck {
    /// The whole acknowledgement wait, wall clock, outside the gate.
    static let limit: TimeInterval = 60
    /// The pause between acknowledgement polls (the iPhone's 750 ms).
    static let pause: UInt64 = 750_000_000

    static func stopRequest(sessionId: Int64, udid: String, token: String) throws -> URLRequest {
        try request(CpClient.ACCOUNT + "v1/driver/station/stopSession",
                    json: ["sessionId": sessionId, "deviceData": CpClient.deviceData(udid)], token: token)
    }

    static func ackRequest(ackId: Int64, token: String) throws -> URLRequest {
        try request(CpClient.ACCOUNT + "v1/driver/station/session/ack",
                    json: ["ackId": ackId, "action": "stop_session"], token: token)
    }

    /// `ackId` in a stopSession reply: a positive whole number, else nil.
    static func id(in body: Data) -> Int64? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object["error"] == nil, object["error_message"] == nil,
              let raw = object["ackId"], let id = APIInput.wholeNumber(raw), id > 0 else { return nil }
        return id
    }

    private static func request(_ path: String, json: [String: Any], token: String) throws -> URLRequest {
        guard let url = URL(string: path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.httpMethod = "POST"
        // The tap replaces this Cookie with the whole jar's (`CpReplyTap.wrapping`).
        request.setValue("coulomb_sess=\(token)", forHTTPHeaderField: "Cookie")
        request.setValue(token, forHTTPHeaderField: "cp-session-token")
        request.setValue("CP_SESSION_TOKEN", forHTTPHeaderField: "cp-session-type")
        request.setValue("NA-US", forHTTPHeaderField: "cp-region")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: json)
        return request
    }
}

extension AccountRuntime {
    /// Test seam: the bound on stop's acknowledgement wait.
    func setStopAckLimit(_ seconds: TimeInterval) { stopAckLimit = seconds }

    /// Polls stop's acknowledgement OUTSIDE the gate, for at most `stopAckLimit` (wall clock):
    /// confirmed once ChargePoint answers it with a 2xx; uncertain when it refuses (401 / 403) or the
    /// time runs out (a hanging call is cancelled). Each poll is a call event; the request gets one
    /// summarised step. Never sends the stop again.
    func awaitStopAck(_ ackId: Int64, requestId: UUID) async -> RequestOutcome {
        let started = ContinuousClock.now
        let limit = stopAckLimit
        let confirmed = await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await self.pollStopAck(ackId) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, limit) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? false
        }
        let seconds = Double(cpElapsedMs(since: started)) / 1000
        let detail = "account host · \(StopAckNotes.callName) · "
            + (confirmed ? "confirmed" : "not confirmed") + " · \(String(format: "%.1f", seconds)) s"
        await record(.requestStep(id: requestId, label: StopAckNotes.stepLabel, detail: detail,
                                  tone: confirmed ? "ok" : "warn"), at: clock.now())
        await log.info("stop \(requestId.uuidString.lowercased()): \(detail)")
        return confirmed ? .finished(ActionNotes.done(.stop, minutes: nil)) : .failed(ActionNotes.uncertain)
    }

    /// Polls until a 2xx (true) or a refusal (false), pausing between tries; cancelled from outside.
    private func pollStopAck(_ ackId: Int64) async -> Bool {
        while !Task.isCancelled {
            guard let token = session.token else { return false }
            let tap = CpReplyTap()
            let started = ContinuousClock.now
            do {
                _ = try await tap.wrapping(transport, cookie: session.jar.header)(
                    StopAck.ackRequest(ackId: ackId, token: token))
            } catch is GateRefusal {
                // The gate holds the poll (its act is spent, its window over): never poll again, so
                // a hold cannot spin into a stream of call events. The stop is unconfirmed.
                return false
            } catch {
                if Task.isCancelled { return false }
            }
            let ms = cpElapsedMs(since: started)
            let code = tap.reply?.response.statusCode
            if let reply = tap.reply { await absorbCookies(from: reply.response) }
            await record(.call(host: .account, name: StopAckNotes.callName, code: code, ms: ms), at: clock.now())
            if let code, (200..<300).contains(code) { return true }
            if code == 401 || code == 403 { return false }
            do { try await Task.sleep(nanoseconds: StopAck.pause) } catch { return false }
        }
        return false
    }
}
