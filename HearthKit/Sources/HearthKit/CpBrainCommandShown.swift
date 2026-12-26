import Foundation

// QA-416: a ChargePoint command nobody knows the end of ("No answer yet · may still go through") is known
// after all once a reading made after it shows what was asked. The card then drops the line at once.

/// ChargePoint's own snooze after an offer nobody answered (`CP_TIMEOUT_PASS_S` in the brain's RunTrack), which starts
/// when the offer ends. One that starts this much sooner was asked for (`CP_PASS_EARLY_MS`).
private let cpTimeoutPassMs: Int64 = 1_800_000
private let cpPassEarlyMs: Int64 = 5_000
private let cpInLinePhases: Set<String> = ["WAITING", "PENDING", "ACCEPT_PENDING"]

extension CpBrainCommandFeedback {
    /// This record once `reading` is in hand: itself, or marked `shown`; one that already ended unknown is then done.
    func showing(_ reading: CpBrainViewRecord) -> CpBrainCommandFeedback {
        guard !done, shown != true, failure.map(CpBrainCommandText.isUnknownEnd) ?? true, isShown(by: reading) else { return self }
        var next = self
        next.shown = true
        return failure == nil ? next : next.ended(.done, at: reading.receivedAt)
    }

    /// Whether `reading` was made after this command was sent and positively shows what it asked for. An old reading, one
    /// that still shows the state from before, and one that can't tell are all no. Keep charging and I'm done are always no:
    /// ChargePoint moves on from its question by itself too, and no reading says which of the two it was.
    func isShown(by reading: CpBrainViewRecord) -> Bool {
        guard scope == reading.scope, let state = reading.state, !state.signedOut, !state.account.needsReauth else { return false }
        // Auto is the brain's own setting, as it is when it answers; ChargePoint's reading may be older.
        if command == "auto" || command == CpBrainCommandRequest.autoOffName {
            return reading.requestedAt >= startedAt && state.autoOn == (command == "auto")
        }
        guard wasRead(reading, after: startedAt) else { return false }
        var phase: String?, offer: CpOffer?
        if case let .inLine(_, value, _, assigned, _) = state.waitlist { (phase, offer) = (value, assigned) }
        switch command {
        case "join":
            guard let phase, cpInLinePhases.contains(phase) || CP_HELD.contains(phase) || phase == "CHARGING" else { return false }
            return sent?.word != "joinAuto" || state.autoOn
        case "leave": return state.waitlist == .notQueued && state.charging == nil // as the brain's own check (`landed`)
        case "accept":
            guard let phase, CP_HELD.contains(phase) || phase == "CHARGING" else { return false }
            guard case .value(let asked)? = sent?.target?.deviceId, let offer, offer.deviceId > 0 else { return true }
            return offer.deviceId == asked
        case "snooze": return phase == "PASS" && offer.map(isLaterSnooze) == true
        case "rejoin", "unsnooze": return phase.map(cpInLinePhases.contains) == true
        case "stop": return state.charging == nil && phase != "CHARGING" && phase != "UNKNOWN"
        default: return false
        }
    }

    /// Whether the brain took `reading` from ChargePoint after `date`. Its age is counted on the brain's clock alone, back from when
    /// the phone asked, so the two clocks need not agree. A second is taken off for the brain's whole-second times.
    private func wasRead(_ reading: CpBrainViewRecord, after date: Date) -> Bool {
        guard let observedAt = reading.observedAt else { return false }
        let age = max(0, reading.brainNow.timeIntervalSince(observedAt))
        return reading.requestedAt.addingTimeInterval(-age - 1) >= date
    }

    /// A snooze that ends later than the offer or hold did, and isn't ChargePoint's own after it ran out.
    private func isLaterSnooze(_ snooze: CpOffer) -> Bool {
        guard let deadlineBefore, snooze.startMs > 0 else { return false }
        let before = Int64(deadlineBefore.timeIntervalSince1970 * 1000)
        return snooze.untilMs > before
            && (snooze.startMs < before - cpPassEarlyMs || snooze.untilMs - snooze.startMs != cpTimeoutPassMs)
    }
}
