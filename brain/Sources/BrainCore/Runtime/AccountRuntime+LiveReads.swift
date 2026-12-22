import Foundation
import HearthCore

// An owner's refresh during a run (0.3.15): it only pulls the run's next map read forward to now,
// and the session's numbers with it while charging. The read itself is the loop's own, through the
// normal gate and the normal 401 handling, so a refresh never starts a sign-in, never reads on a
// path of its own, and never holds anything back. Before, a refresh during a run read only the
// plug counts (and none while the run read them), so a car just plugged in showed nothing new.
extension AccountRuntime {
    /// Pulls the run's next map read forward to now (and the session's numbers, when charging, at
    /// most every `LiveReadPolicy.refreshDetailGap`), unless there is no run, the map was read within
    /// `LiveReadPolicy.refreshGap`, or the hour's budget is spent (`LiveReadPolicy.refreshCallsPerHour`).
    /// The loop is woken by the caller and makes the read. A phone's refresh is pushed at that step
    /// (`refreshPushOwed`). Returns whether anything was pulled forward.
    func pullRunReadForward(for command: BrainCommand) -> Bool {
        guard runRecord != nil, command.source != .auto, let schedule else { return false }
        let now = clock.now()
        if let last = lastMapReadAt, now >= last, now.timeIntervalSince(last) < LiveReadPolicy.refreshGap {
            return false
        }
        guard refreshCallAllowed(at: now) else { return false }
        // Only ever earlier: whatever a command planned meanwhile is never pushed later.
        if !schedule.mapDue(at: now) {
            self.schedule = schedule.withNextMap(now)
            refreshCalls.append(now)
        }
        if let session = auto.lastIdentity?.sessionID, refreshCallAllowed(at: now),
           let pulled = phone.charging.pulledForward(session, at: now, gap: LiveReadPolicy.refreshDetailGap) {
            phone.charging = pulled
            refreshCalls.append(now)
        }
        if command.source == .iphone { refreshPushOwed = true }
        return true
    }

    /// QA-29: the answer to a refresh that pulled nothing because the run has just read: that reading,
    /// when it was a good one (`lastMapReadAt` is stamped as a read starts, so a failed one sets it too).
    func answerFromLastReading(_ command: BrainCommand) -> RefreshAnswer? {
        let now = clock.now()
        guard runRecord != nil, command.source != .auto, let started = lastMapReadAt, now >= started,
              now.timeIntervalSince(started) < LiveReadPolicy.refreshGap,
              let evidence = phone.evidence, !evidence.stale, evidence.reading.observedAt >= started else { return nil }
        return RefreshAnswer(requestId: command.requestId, readAt: evidence.reading.observedAt, note: RefreshAnswer.justNow)
    }

    /// Whether an owner's refresh may pull one more read forward at `now` (`refreshCalls`, pruned here).
    func refreshCallAllowed(at now: Date) -> Bool {
        refreshCalls = refreshCalls.filter { now >= $0 && now.timeIntervalSince($0) < 3600 }
        return refreshCalls.count < LiveReadPolicy.refreshCallsPerHour
    }
}
