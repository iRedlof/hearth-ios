import AppIntents
import Foundation
import HearthKit

/// A Live Activity key sent without asking (Keep charging, F-105 Q6), from its tap: the row says it is
/// running, then how it ended, as every asked key's does (QA-182). The command path, its request id
/// and its send deadline are the confirm step's own. False: nothing was handled (no activity shows
/// that target, or its record could not be kept), so the caller sends it as before.
@MainActor func cpLiveSendAtOnce(_ command: String, origin: String) async -> Bool {
    let tapAt = Date()
    guard let content = CpLiveActivityController.shownContent, content.origin == origin else { return false }
    let token = UUID().uuidString, runId = UUID().uuidString
    let requestIds = [CpBrainCommandRequest.newRequestId()]
    switch CpPendingConfirmStore.sendAtOnce(command, on: content, token: token, runId: runId, requestIds: requestIds, now: tapAt) {
    case .unkept: return false
    case .busy: return true
    case .sent: break
    }
    let step = CpConfirmStep.perform(command)
    await CpLiveActivityController.drawRun(token: token)
    guard CpBrainModeCache.runsChargePoint else {
        await cpLiveRunOnPhone(step, origin: origin, token: token, runId: runId, deadline: CpSendDeadline(tap: tapAt), tapAt: tapAt)
        return true
    }
    await CpBrainDispatch.$tapped.withValue(CpBrainDispatch(clock: WidgetDispatchClock(tap: tapAt))) {
        await CpConfirmHandoff.send(step, origin: origin, via: .liveActivity, requestIds: requestIds,
                                    stillCurrent: { true },
                                    ended: { result in
                                        await cpConfirmSettle(.liveActivity, token: token, runId: runId,
                                                              end: cpConfirmSendEnd(result: result), step: step, tapAt: tapAt)
                                    })
    }
    return true
}

/// The Live Activity's Check again without the brain, after a command with no reply: ChargePoint is
/// read once (never Auto, nothing sent) and the activity drawn from it. A failed read leaves "No answer".
struct CpLivePhoneCheckIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Check ChargePoint" }
    static var isDiscoverable: Bool { false }

    init() {}

    @MainActor func perform() async throws -> some IntentResult {
        defer { CpLiveWake.start(.intent) }
        do { _ = try await CpSessionStore.runtime().refresh(runAuto: false) } catch {
            CpPhoneLog.error("phoneCheck", code: "readFailed", message: "ChargePoint not read")
        }
        await CpLiveActivityController.syncFromStore()
        CpWidgetOperation.reload(.ownWait)
        return .result()
    }
}
