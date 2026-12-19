import Foundation

// The account's line in `GET /v1/accounts` (`AccountSummary`): read from this runtime and its own
// store only, never another account's.
extension AccountRuntime {
    /// Its status now, and its request and sign-in counts today and over the last 7 days. A
    /// store that cannot be read counts as zero (logged), so the list still answers.
    func summaryParts() async -> (status: AccountStatus, counts: AccountCounts) {
        let lease = await publishedAutoLease(at: clock.now())
        let status = AccountStatus(health: signInState?.machine.health, inLine: spot != nil,
                                   charging: auto.lastIdentity.map(Self.charging) ?? false,
                                   autoOn: runRecord?.run.armed ?? false, watchOnly: !actsAllowed,
                                   dormant: isDormant(at: clock.now()), autoOwner: lease.owner,
                                   autoLeaseUntil: lease.until,
                                   cpAccountKey: AutoLeasePolicy.accountKey(userId: session.userId))
        do {
            return (status, try await counts(at: clock.now()))
        } catch {
            await log.error("The account's counts could not be read: \(error)")
            let zero = AccountCountTotals(requests: 0, failed: 0, dropped: 0, signIns: 0)
            return (status, AccountCounts(today: zero, week: zero))
        }
    }

    private func counts(at now: Date) async throws -> AccountCounts {
        var week = AccountCountTotals(requests: 0, failed: 0, dropped: 0, signIns: 0)
        var today = week
        var day = now
        for index in 0..<7 {
            let totals = try await store.totals(day: day)
            let signIns = try await store.signInStats(day: day).loginsToday
            let figures = AccountCountTotals(requests: totals.requests, failed: totals.failed, dropped: totals.dropped,
                                             signIns: signIns)
            if index == 0 { today = figures }
            week = AccountCountTotals(requests: week.requests + figures.requests, failed: week.failed + figures.failed,
                                      dropped: week.dropped + figures.dropped, signIns: week.signIns + figures.signIns)
            day = days.bounds(for: day).start - 1
        }
        return AccountCounts(today: today, week: week)
    }
}

/// Spec §4: an account whose phone has not called for `after` and that has no run makes no
/// ChargePoint call of its own accord (reads, timer sign-ins) until a phone calls again. Only the
/// phone routes count as a call (`AccountHost.lease(.install)`); the admin's do not. An explicit
/// owner command still runs: it is the owner's own call.
public enum DormancyPolicy {
    public static let after: TimeInterval = 7 * 86_400
}

extension AccountRuntime {
    /// Whether the account is dormant at `now`.
    func isDormant(at now: Date) -> Bool {
        runRecord == nil && now.timeIntervalSince(lastPhoneCallAt) >= DormancyPolicy.after
    }

    /// A phone route reached this account at `at`: it is awake again (the loop re-plans at once).
    public func notePhoneCall(at: Date) {
        let wasDormant = isDormant(at: at)
        lastPhoneCallAt = max(lastPhoneCallAt, at)
        if wasDormant { wakeEarly() }
    }
}
