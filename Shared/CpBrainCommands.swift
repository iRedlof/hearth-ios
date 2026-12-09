import Foundation
import os
import HearthKit

/// The app side of commands through Hearth Brain (`CpBrainCommandRun`): the App Group feedback
/// the card draws, the Home Assistant client, and the refresh after the outcome. Used by
/// `CpWidgetOperation` (card, widget, Live Activity and Shortcuts keys), the Settings Auto switch
/// and Morning commute. It never reaches ChargePoint and never runs the phone's own Auto.
enum CpBrainCommands {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainCommand")
    private static let folder = "Library/Application Support/CPBrain"

    static var feedbackStore: CpBrainCommandFeedbackStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: container.appendingPathComponent(folder), name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
    }

    /// The signed-in Home Assistant account, which a brain key must have been drawn for.
    static var scope: String? {
        guard let context = HaConfigStore.context(), context.config != nil else { return nil }
        return context.scope
    }

    /// The command's feedback for this account's card; nil when none is showing.
    static func feedback() -> CpBrainCommandFeedback? { scope.flatMap { feedbackStore?.current(scope: $0) } }

    /// Sends `request` to Hearth Brain and waits for its outcome. The card shows it running, then
    /// its failure; afterwards the brain's card is read again and every surface reloads.
    @discardableResult
    static func send(_ request: CpBrainCommandRequest, target: HaBrainTarget?) async -> CpBrainCommandResult {
        guard let context = HaConfigStore.context(), let config = context.config else {
            logger.error("brain command \(request.word, privacy: .public) not sent: no Home Assistant")
            return .failed(CpBrainText.unreachable)
        }
        let requestId = CpBrainCommandRequest.newRequestId()
        record("begin") { try $0.begin(scope: context.scope, command: request.feedbackName, requestId: requestId, at: Date()) }
        await CpWidgetOperation.reload()
        let result = await CpBrainCommandRun.run(request, target: target, requestId: requestId,
                                                 calls: CpBrainCommandCalls(HaClient(config)))
        record("finish") { try $0.finish(requestId: requestId, result: result, at: Date()) }
        logger.notice("brain command \(request.word, privacy: .public): \(result == .done ? "done" : "failed", privacy: .public)")
        await refreshAfterCommand()
        return result
    }

    /// A key that cannot be sent (drawn for another card): its failure on the card, nothing sent.
    static func refuse(_ name: String, line: String) async {
        logger.notice("brain command \(name, privacy: .public) refused before sending: card changed")
        if let scope {
            let requestId = CpBrainCommandRequest.newRequestId()
            let now = Date()
            record("refuse") {
                try $0.begin(scope: scope, command: name, requestId: requestId, at: now)
                try $0.finish(requestId: requestId, result: .failed(line), at: now)
            }
        }
        await refreshAfterCommand()
    }

    /// A brain answer in hand: the showing command takes the outcome its `requests` row gives.
    static func settle(with data: Data) {
        record("settle") { try $0.reconcile(with: data, at: Date()) }
    }

    private static func refreshAfterCommand() async {
        _ = await CpBrainViewCache.read()
        await CpLiveActivityController.syncFromStore()
        await CpWidgetOperation.reload()
    }

    /// Feedback is best effort: a store that cannot be written leaves the card as the brain draws
    /// it, and says so in the log.
    private static func record(_ step: String, _ body: (CpBrainCommandFeedbackStore) throws -> Void) {
        guard let store = feedbackStore else {
            logger.error("brain command feedback \(step, privacy: .public): no App Group")
            return
        }
        do { try body(store) } catch {
            logger.error("brain command feedback \(step, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
