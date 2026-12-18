import Foundation
import HearthCore

/// An end the brain owes a Live Activity it started by push whose activity token had not come when
/// the run ended (QA-49, sandbox E2E 0.3.31): with no token there was nothing to end it with, so
/// the activity stayed on the Lock Screen. The end is kept per install (`owed-live-end.json`) and
/// paid by the runtime's loop (`AccountRuntime.payOwedEndsIfDue`, ruling F-69) once that install
/// has an activity token and nothing newer can be the one it would end. It is cleared only once
/// delivered (a restart, an APNs failure or a 410 before delivery keeps it), lapses after
/// `lifetime` (ActivityKit's own 8 h cap), is never sent to another install, and a new run on that
/// phone clears it.
struct OwedLiveEnd: Codable, Sendable, Equatable {
    static let fileName = "owed-live-end.json"
    /// An activity lives at most 8 h (ActivityKit); an end owed longer has nothing left to end.
    static let lifetime: TimeInterval = 8 * 3600
    /// The ticket generation that marks an owed end's push (a run's are 1 and up).
    static let ticketGeneration = -1

    /// The install whose activity it is.
    let deviceId: String
    /// The run's final content (the Complete card when it reached it), stamped when the end became
    /// owed: the end keeps that brain time, so it can never overtake a newer update the phone
    /// showed meanwhile (ActivityKit keeps the newer).
    let content: CpLiveContent
    let complete: Bool
    /// When the end became owed.
    let at: Date

    func lapsed(at now: Date) -> Bool { now.timeIntervalSince(at) >= Self.lifetime || now < at - 60 }

    /// At most this many sends per debt; then it is given up.
    static let maxAttempts = 3
    /// The wait after the first and the second failed send (a new token is also needed).
    static let retryAfter: [TimeInterval] = [60, 300]
}

/// An owed end's sends so far (memory: a restart gives the debt its tries again).
struct OwedEndAttempts: Sendable, Equatable {
    var count = 0
    /// The activity tokens the last send went to: another send goes only to a different list.
    var tokens: [String] = []
    var nextAt: Date = .distantPast
}

extension PushCenter {
    /// The ends owed, after dropping the lapsed ones.
    func owedEnds() async -> [OwedLiveEnd] {
        await ensureLoaded()
        let now = clock.now()
        for owed in owedEnd.values where owed.lapsed(at: now) {
            await clearOwedEnd(for: owed.deviceId, because: "lapsed after \(Int(OwedLiveEnd.lifetime / 3600)) h")
        }
        return owedEnd.values.sorted { $0.at < $1.at }
    }

    /// Whether `deviceId`'s owed end is queued or being sent (not to be queued again).
    func owedEndInFlight(_ deviceId: String) -> Bool { owedEndSending.contains(deviceId) }

    /// Whether a send of `deviceId`'s owed end may go to `tokens` now: the first one may; after a
    /// failed one, only to a different token list (a new registration) and after the backoff.
    func owedEndMayAttempt(_ deviceId: String, tokens: [String], at now: Date) -> Bool {
        guard let tried = owedEndAttempts[deviceId] else { return true }
        return tried.count < OwedLiveEnd.maxAttempts && tried.tokens != tokens && now >= tried.nextAt
    }

    /// Keeps `owed` for its install, replacing that install's earlier debt.
    func oweEnd(_ owed: OwedLiveEnd) async {
        await ensureLoaded()
        owedEnd[owed.deviceId] = owed
        owedEndSending.remove(owed.deviceId)
        await saveOwedEnds()
    }

    /// Clears `deviceId`'s debt and says why. The debt is gone at once, before anything suspends,
    /// so two calls close together never both act on it.
    func clearOwedEnd(for deviceId: String, because why: String, givenUp: Bool = false) async {
        guard owedEnd.removeValue(forKey: deviceId) != nil else { return }
        owedEndSending.remove(deviceId)
        owedEndAttempts[deviceId] = nil
        journal?.log(JournalEntry(t: clock.now(), kind: .push).with {
            $0.push = "liveEnd"
            $0.outcome = givenUp ? "given up" : "cleared"
            $0.note = givenUp ? "owed end given up · \(why)" : "owed end cleared · \(why)"
            $0.device = PushDevice.shortId(deviceId)
        })
        await saveOwedEnds()
    }

    /// Queues the owed end for `deviceId` (its install only), dismissed at once (F-68). The debt
    /// stays until the send is delivered (`settleOwedEnd`).
    func sendOwedEnd(to deviceId: String, tokens: [String]) {
        guard let owed = owedEnd[deviceId], !owedEndSending.contains(deviceId),
              owedEndMayAttempt(deviceId, tokens: tokens, at: clock.now()) else { return }
        owedEndSending.insert(deviceId)
        var tried = owedEndAttempts[deviceId] ?? OwedEndAttempts()
        tried.count += 1
        tried.tokens = tokens
        tried.nextAt = clock.now() + OwedLiveEnd.retryAfter[min(tried.count - 1, OwedLiveEnd.retryAfter.count - 1)]
        owedEndAttempts[deviceId] = tried
        enqueue(.liveEnd(owed.content, complete: owed.complete), for: deviceId,
                ticket: PushTicket(run: owed.at, generation: OwedLiveEnd.ticketGeneration),
                why: "owed end: the activity token came")
    }

    /// The owed end's send finished: delivered clears the debt; a failure keeps it for a different
    /// token list (a 410 has already dropped the token it went to), until `maxAttempts` sends have
    /// failed: then it is given up, said once.
    func settleOwedEnd(_ deviceId: String, ticket: PushTicket, delivered: Bool) async {
        guard let owed = owedEnd[deviceId], owed.at == ticket.run else { return }
        owedEndSending.remove(deviceId)
        if delivered { return await clearOwedEnd(for: deviceId, because: "delivered") }
        let tries = owedEndAttempts[deviceId]?.count ?? 0
        if tries >= OwedLiveEnd.maxAttempts {
            await clearOwedEnd(for: deviceId, because: "\(tries) sends were not delivered", givenUp: true)
        }
    }

    private func saveOwedEnds() async {
        do {
            if owedEnd.isEmpty {
                try OwnerOnlyFile.remove(owedEndFile, directorySync: directorySync)
            } else {
                let list = owedEnd.values.sorted { $0.at < $1.at }
                try OwnerOnlyFile.write(try Self.encoder.encode(list), to: owedEndFile, directorySync: directorySync)
            }
        } catch {
            await log.error("\(OwedLiveEnd.fileName) could not be saved: \(error)")
        }
    }
}
