import Foundation
import HearthCore

// Paying an owed Live Activity end (QA-49, ruling F-69). A registration carries only a flat list of
// activity tokens, no activity ids, so a token that arrives later may be a newer, wanted activity:
// the end goes only when nothing newer can be the one it would end. Each step looks; nothing here
// calls ChargePoint.
extension AccountRuntime {
    /// Pays each owed end whose install now has its token, when ALL of these hold: no run is
    /// active; the brain's latest reading shows nothing live (not in line, not charging, or done);
    /// the install holds exactly one activity token; and the token is provably the old activity's
    /// (ruling F-73): the phone says its newest activity began before the end became owed
    /// (`activityStartedAt`), or, when it does not say, the brain has read ChargePoint since that
    /// registration. With a token and any of the first three false, or a start after the debt, the
    /// token is a newer activity's: the debt is dropped ("a newer activity"). With no token yet, no
    /// reading yet, or no start and no reading since the token, it waits (and lapses after 8 h).
    /// While the sign-in is lapsed (F-98b), what is live is unknown: neither live nor ended, so the
    /// debt waits for the sign-in or the next good reading, and is never dropped for it.
    func payOwedEndsIfDue() async {
        let owed = await pushes.owedEnds()
        guard !owed.isEmpty else { return }
        let now = clock.now()
        for debt in owed {
            guard let device = await pushes.device(debt.deviceId), !device.activityTokens.isEmpty,
                  await !pushes.owedEndInFlight(debt.deviceId),
                  await pushes.owedEndMayAttempt(debt.deviceId, tokens: device.activityTokens, at: now) else { continue }
            guard let view = phoneView(at: now) else {
                continue // no reading yet: nothing proves the token is the old activity's
            }
            if view.signInLapsed { continue } // F-98b: unknown while lapsed; the debt is kept
            let live = cpLiveContent(view.state, checkedAt: view.observedAt, updatedAt: view.updatedAt,
                                     offerExcluded: view.offerExcluded, portNote: view.display.portNote,
                                     sessionKw: view.sessionKw)
                .map { $0.phase != .done } ?? false
            let newerStart = device.activityStartedAt.map { $0 >= debt.at } ?? false
            if let record = runRecord, record.deviceId != debt.deviceId {
                // Its token may be for this other run's activity, which the run's phone pushes to.
                await pushes.clearOwedEnd(for: debt.deviceId, because: "a run on another phone")
                continue
            }
            guard runRecord == nil, !live, device.activityTokens.count == 1, !newerStart else {
                await pushes.clearOwedEnd(for: debt.deviceId, because: "a newer activity")
                continue
            }
            guard Self.tokenIsTheOldActivitys(device, readAt: view.observedAt) else {
                continue // F-73: a stale reading cannot tell a ChargePoint-app join; wait for the next
            }
            await pushes.sendOwedEnd(to: debt.deviceId, tokens: device.activityTokens)
            await log.info("Owed Live Activity end sent to \(device.label)")
        }
    }

    /// Whether the install's one token is the owed activity's (F-73), given no newer start: its
    /// `activityStartedAt` is known (and so, checked by the caller, before the debt), or the brain's
    /// latest reading was taken after the registration that brought the token. A registration
    /// without a start carries nothing to tell an old activity from one the owner just started in
    /// ChargePoint's app, and a reading from before it cannot show that join.
    static func tokenIsTheOldActivitys(_ device: PushDevice, readAt observedAt: Date) -> Bool {
        if device.activityStartedAt != nil { return true }
        return observedAt > (device.lastRegisteredAt ?? device.registeredAt)
    }

    /// A phone registered: the loop looks at once (an owed end may be payable now).
    func noteRegistration() { wakeEarly() }
}
