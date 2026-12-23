import APNSCore
import Foundation

// Sending one queued push (Phase 3b plan, "APNs client"):
// - the environment is the phone's own (its tokens' APNs), one client per environment;
// - at most `PushPolicy.tokenLimit` sends per token in any `tokenWindow`, and nothing to a token
//   for `holdAfterTooMany` after APNs answered 429;
// - a 4xx is never retried except 429; a 429, a 5xx, a timeout or a transport error is tried
//   `maxAttempts` times in all;
// - a 410, or a 400 BadDeviceToken, drops the token at once;
// - each push ends as one `push` event: `pushes_sent` or `pushes_failed`.
extension PushCenter {
    /// What one attempt came to.
    enum Attempt: Equatable {
        case sent
        /// The token is no longer valid for the app: drop it.
        case invalidToken(String)
        /// A refusal no retry can change.
        case refused(String)
        case retry(String, tooMany: Bool)
    }

    /// Sends `job` to each of its tokens; true when at least one took it.
    func process(_ job: PushJob) async -> Bool {
        guard let device = book.device(job.deviceId) else {
            await skip("\(PushDevice.label(job.deviceId)) is not registered; nothing sent", job)
            return false
        }
        let tokens = job.message.tokens(of: device)
        guard !tokens.isEmpty else {
            await skip("\(device.label) has no token for \(job.message.kind); nothing sent", job)
            return false
        }
        guard key != nil else {
            await skip("No APNs key is set; pushes are off (see DOCS.md)", job)
            return false
        }
        var sent = false
        for token in tokens where await deliver(job.message, to: token, of: device, why: job.why) { sent = true }
        return sent
    }

    private func deliver(_ message: PushMessage, to token: String, of device: PushDevice, why: String?) async -> Bool {
        for attempt in 1...PushPolicy.maxAttempts {
            // Fetched on every attempt: a key saved during a retry is used at once.
            guard let key else { return await finish(message, device, why: why, ok: false, note: "the APNs key was removed") }
            let client: any APNSClientProtocol
            do {
                client = try self.client(device.environment, key: key)
            } catch {
                return await finish(message, device, why: why, ok: false, note: "the APNs key could not be used")
            }
            // The phone may have moved to another account while a retry waited (QA-48).
            guard !released.contains(token) else {
                return await finish(message, device, why: why, ok: false, note: JournalEntry.releasedNote(whole: true))
            }
            let now = clock.now()
            if let limit = limited(token, at: now) { return await finish(message, device, why: why, ok: false, note: limit) }
            sends[token, default: []].append(now)
            switch Self.classify(await attemptSend(message, client: client, token: token, at: now)) {
            case .sent:
                // An ended activity takes no more updates: its token is done with.
                if case .liveEnd = message { await forget(token) }
                return await finish(message, device, why: why, ok: true, note: "sent")
            case .invalidToken(let apnsWhy):
                await dropToken(token, of: device)
                return await finish(message, device, why: why, ok: false, note: "\(apnsWhy); token dropped")
            case .refused(let apnsWhy):
                return await finish(message, device, why: why, ok: false, note: apnsWhy)
            case let .retry(apnsWhy, tooMany):
                if tooMany { heldUntil[token] = now + PushPolicy.holdAfterTooMany }
                guard attempt < PushPolicy.maxAttempts else {
                    return await finish(message, device, why: why, ok: false, note: "\(apnsWhy) after \(attempt) tries")
                }
                await log.info("Push to \(device.label): \(apnsWhy); trying again")
                // After a 429 the retry waits out the whole hold.
                let wait = tooMany ? Duration.seconds(PushPolicy.holdAfterTooMany)
                    : PushPolicy.retryPauses[min(attempt - 1, PushPolicy.retryPauses.count - 1)]
                do {
                    try await pause(wait)
                } catch {
                    return await finish(message, device, why: why, ok: false, note: "stopped before a retry")
                }
                if tooMany { heldUntil[token] = nil }
            }
        }
        return false
    }

    /// Why `token` may not be sent to now, or nil.
    private func limited(_ token: String, at now: Date) -> String? {
        pruneLimits(at: now)
        if let held = heldUntil[token], now < held { return "APNs asked to slow down (429); held for a minute" }
        let recent = sends[token] ?? []
        return recent.count >= PushPolicy.tokenLimit ? "rate-limited (\(PushPolicy.tokenLimit) a minute per token)" : nil
    }

    /// Forgets send times outside the window and holds that have ended, for every token.
    private func pruneLimits(at now: Date) {
        sends = sends.compactMapValues { times in
            let recent = times.filter { now.timeIntervalSince($0) < PushPolicy.tokenWindow && $0 <= now }
            return recent.isEmpty ? nil : recent
        }
        heldUntil = heldUntil.filter { now < $0.value }
    }

    /// The client for `environment`, made once per key.
    private func client(_ environment: PushEnvironment, key: ApnsKey) throws -> any APNSClientProtocol {
        if let made = live[environment] { return made }
        let made = try clients.make(key, environment)
        live[environment] = made
        return made
    }

    /// One send, given up after `sendTimeout` (the send is then cancelled).
    private func attemptSend(_ message: PushMessage, client: any APNSClientProtocol, token: String,
                             at now: Date) async -> Result<Void, any Error> {
        await withTaskGroup(of: Result<Void, any Error>?.self) { group in
            group.addTask {
                do {
                    try await message.send(with: client, token: token, at: now)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: PushPolicy.sendTimeout)
                    return .failure(PushTimedOut())
                } catch {
                    return nil // cancelled: the send answered first
                }
            }
            defer { group.cancelAll() }
            for await result in group {
                if let result { return result }
            }
            return .failure(PushTimedOut())
        }
    }

    /// APNs' answer as the rules above read it. Only APNs' own reason words are kept, never the
    /// text of a transport error.
    /// 400 reasons that mean the token itself is no good for this app.
    static let invalidTokenReasons: Set<String> = [APNSError.ErrorReason.badDeviceToken.reason,
                                                   APNSError.ErrorReason.deviceTokenNotForTopic.reason]

    static func classify(_ result: Result<Void, any Error>) -> Attempt {
        guard case .failure(let error) = result else { return .sent }
        guard let apns = error as? APNSError else {
            return .retry(error is PushTimedOut ? "APNs did not answer in time" : "APNs could not be reached",
                          tooMany: false)
        }
        let status = apns.responseStatus
        let reason = apns.reason?.reason
        let why = "APNs \(status)" + (reason.map { " \($0)" } ?? "")
        if status == 410 || Self.invalidTokenReasons.contains(reason ?? "") { return .invalidToken(why) }
        if status == 429 { return .retry(why, tooMany: true) }
        if (400..<500).contains(status) { return .refused(why) }
        return .retry(why, tooMany: false)
    }

    private func dropToken(_ token: String, of device: PushDevice) async {
        await forget(token)
        await log.warning("Dropped a token of \(device.label): APNs says it is no longer valid")
    }

    /// Removes `token` from the book and the file.
    func forget(_ token: String) async {
        let next = book.dropping(token).book
        do {
            try writeBook(next)
        } catch {
            await log.error("push-tokens.json could not be saved after dropping a token: \(error)")
        }
        await adopt(next)
    }

    @discardableResult
    private func finish(_ message: PushMessage, _ device: PushDevice, why: String? = nil, ok: Bool,
                        note: String) async -> Bool {
        lastSkip = nil
        // Every push is an info line, a Live Activity one with its phase: the add-on's log shows
        // each update the phone was sent (2026-12-11: updates at debug looked like none was sent).
        let line = "Push \(message.logName) to \(device.label): \(note)"
        journal?.log(.push(message, deviceId: device.deviceId, outcome: ok ? "sent" : "failed", note: note,
                           why: why, at: clock.now()))
        if ok {
            await log.info(line)
        } else {
            await log.warning(line)
        }
        do {
            try await store.append(.push(kind: message.kind, ok: ok, note: "\(device.label) · \(note)"), at: clock.now())
        } catch {
            await log.error("Could not record a push event: \(error)")
        }
        return ok
    }

    /// Nothing was sent: journaled each time, logged once until the reason changes.
    private func skip(_ why: String, _ job: PushJob) async {
        journal?.log(.push(job.message, deviceId: job.deviceId, outcome: "skipped", note: why, why: job.why,
                           at: clock.now()))
        guard why != lastSkip else { return }
        lastSkip = why
        await log.info(why)
    }
}

/// A send that did not answer within `PushPolicy.sendTimeout`.
struct PushTimedOut: Error {}
