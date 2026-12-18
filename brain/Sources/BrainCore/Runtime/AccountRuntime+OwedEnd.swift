import Foundation
import HearthCore

// Paying an owed Live Activity end (QA-49, ruling F-69). A registration carries only a flat list of
// activity tokens, no activity ids, so a token that arrives later may be a newer, wanted activity:
// the end goes only when nothing newer can be the one it would end. Each step looks; nothing here
// calls ChargePoint.
extension AccountRuntime {
    /// Pays each owed end whose install now has its token, when ALL of these hold: no run is
    /// active; the brain's latest reading shows nothing live (not in line, not charging, or done);
    /// the install holds exactly one activity token; and the phone's newest activity began before
    /// the end became owed (`activityStartedAt`, when it says). With a token and any of them false,
    /// the token is a newer activity's: the debt is dropped ("a newer activity"). With no token yet,
    /// or no reading yet, it waits (and lapses after 8 h).
    func payOwedEndsIfDue() async {
        let owed = await pushes.owedEnds()
        guard !owed.isEmpty else { return }
        let now = clock.now()
        for debt in owed {
            guard let device = await pushes.device(debt.deviceId), !device.activityTokens.isEmpty,
                  await !pushes.owedEndInFlight(debt.deviceId),
                  await pushes.owedEndMayAttempt(debt.deviceId, tokens: device.activityTokens, at: now) else { continue }
            let live: Bool
            if let view = phoneView(at: now) {
                let content = cpLiveContent(view.state, checkedAt: view.observedAt, updatedAt: view.updatedAt,
                                            offerExcluded: view.offerExcluded, portNote: view.display.portNote)
                live = content.map { $0.phase != .done } ?? false
            } else {
                continue // no reading yet: nothing proves the token is the old activity's
            }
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
            await pushes.sendOwedEnd(to: debt.deviceId, tokens: device.activityTokens)
            await log.info("Owed Live Activity end sent to \(device.label)")
        }
    }

    /// A phone registered: the loop looks at once (an owed end may be payable now).
    func noteRegistration() { wakeEarly() }
}
