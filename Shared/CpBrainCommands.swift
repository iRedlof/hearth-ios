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

    /// The brain calls for this build's instance (`HaBrainInstance.bundled`: production in Release,
    /// the sandbox in Debug and on the Simulator) and this install's account (`X-Hearth-Install`).
    /// `via` names where on the phone the command was sent from, for the brain's request row.
    static func calls(_ config: HaConfig, via: HaBrainCommandVia) -> CpBrainCommandCalls {
        CpBrainCommandCalls(HaClient(config), instance: .bundled, install: CpPushIdentity.installId, via: via)
    }

    /// The command's feedback for this account's card; nil when none is showing.
    static func feedback() -> CpBrainCommandFeedback? { scope.flatMap { feedbackStore?.current(scope: $0) } }

    /// This account's last command, done or not: what a confirm step's acknowledgement is read from.
    static func latestFeedback() -> CpBrainCommandFeedback? { scope.flatMap { feedbackStore?.latest(scope: $0) } }

    /// Sends `request` to Hearth Brain and waits for its outcome. The card shows it running, then
    /// its failure; afterwards the brain's card is read again and every surface reloads. `via`:
    /// the surface the owner used (Settings, the widget, the Live Activity, …). `onSent`: once the
    /// brain answered the POST (`CpBrainCommandRun.run`), after the card's "running" is recorded.
    /// `requestId`: the id it goes out as (a confirm step makes it first, and keeps it for Try
    /// again: the brain runs one id at most once); nil makes a new one.
    @discardableResult
    static func send(_ request: CpBrainCommandRequest, target: HaBrainTarget?,
                     via: HaBrainCommandVia, requestId: String? = nil,
                     dispatch: CpBrainDispatch? = nil,
                     onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult {
        // From the tap (a confirm step's own), or this call's start.
        let dispatch = dispatch ?? CpBrainDispatch.tapped ?? CpBrainDispatch()
        guard let context = HaConfigStore.context(), let config = context.config else {
            logger.error("brain command \(request.word, privacy: .public) not sent: no Home Assistant")
            await onSent()
            return .failed(CpBrainText.unreachable)
        }
        let requestId = requestId ?? CpBrainCommandRequest.newRequestId()
        record("begin") { try $0.begin(scope: context.scope, command: request.feedbackName, requestId: requestId, at: Date()) }
        // The card shows it running: the intent's (or the app's) own reload.
        await CpWidgetOperation.reload(.intent)
        let result = await CpBrainCommandRun.run(
            request, target: target, requestId: requestId, calls: calls(config, via: via), dispatch: dispatch,
            leaveNamesTarget: leaveTargetFlag?.names(target, scope: context.scope) == true,
            leaveTargetRefused: {
                logger.notice("brain takes no target with leave: nothing sent")
                keep(.refusing(target, scope: context.scope))
            }, onSent: onSent)
        record("finish") { try $0.finish(requestId: requestId, result: result, at: Date()) }
        logger.notice("brain command \(request.word, privacy: .public): \(result.logWord, privacy: .public)")
        await refreshAfterCommand()
        return result
    }

    /// Steps in order (Join + Auto on a brain before `joinAuto`), each with the card's feedback;
    /// the first that does not finish ends it. `requestIds`: one per step (else new ones).
    /// `stillCurrent` is asked before every step after the first: a step whose run was replaced,
    /// cancelled (its process time ran out) or closed sends nothing more, and the run reads as not
    /// known (`stillRunning`), never done.
    @discardableResult
    static func send(steps: [CpBrainCommandRequest], via: HaBrainCommandVia, requestIds: [String]? = nil,
                     stillCurrent: @escaping @Sendable () async -> Bool = { true },
                     onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult {
        var result = CpBrainCommandResult.failed(CpBrainCommandText.cardChanged)
        for (index, step) in steps.enumerated() {
            let current = index == 0 ? true : await stillCurrent()
            if index > 0, Task.isCancelled || !current {
                logger.notice("brain command \(step.word, privacy: .public) not sent: its run is no longer current")
                return .stillRunning
            }
            let id = requestIds.flatMap { index < $0.count ? $0[index] : nil }
            // A later step waited for the one before it: it has its own deadline (F-61, per step).
            result = await send(step, target: nil, via: via, requestId: id,
                                dispatch: index == 0 ? nil : CpBrainDispatch(), onSent: onSent)
            if result != .done { return result }
        }
        return result
    }

    /// The brain's row of `requestId` now: nil outcome when it has none (or `read` false: the
    /// snapshot could not be read). What Try again after no answer checks before sending.
    static func requestRow(_ requestId: String) async -> (read: Bool, outcome: CpBrainRequestRow.Outcome?) {
        guard let config = HaConfigStore.context()?.config else { return (false, nil) }
        let startedAt = Date()
        do {
            let data = try await calls(config, via: .widget).snapshotJson()
            CpPhoneLog.read("requestRow", startedAt: startedAt)
            settle(with: data)
            return (true, CpBrainRequestRow.outcome(of: requestId, in: data))
        } catch {
            logger.notice("brain row not read: \(error.localizedDescription, privacy: .private)")
            CpPhoneLog.readFailed("requestRow", startedAt: startedAt, error: error)
            return (false, nil)
        }
    }

    /// Whether this account's brain takes Join + Auto as one `joinAuto` (its last snapshot's
    /// `capabilities.joinAuto`, kept by every read: `noteCapabilities`).
    static var takesJoinAuto: Bool { defaults.bool(forKey: joinAutoKey) }

    /// Keeps what a snapshot says this brain takes.
    static func noteCapabilities(_ data: Data) {
        defaults.set(CpBrainViewDecoder.takesJoinAuto(data), forKey: joinAutoKey)
        guard let scope else { return }
        keep(.noting(leaveTargetFlag, scope: scope, takes: CpBrainViewDecoder.takesLeaveTarget(data)))
    }

    /// Whether Leave names its target to this account's brain (QA-183).
    private static var leaveTargetFlag: CpLeaveTargetFlag? {
        defaults.data(forKey: leaveTargetKey).flatMap { try? JSONDecoder().decode(CpLeaveTargetFlag.self, from: $0) }
    }

    /// Unwritten, no flag is kept: Leave reads first.
    private static func keep(_ flag: CpLeaveTargetFlag) {
        defaults.set(try? JSONEncoder().encode(flag), forKey: leaveTargetKey)
    }

    private static let leaveTargetKey = "cp.brain.leaveTarget"

    private static let joinAutoKey = "cp.brain.takesJoinAuto"
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    /// Morning commute's arm from a fetch (a widget timeline, the app's refresh): no card feedback
    /// and no reload, so it can never start another timeline. Each step still waits for its outcome.
    static func sendQuietly(steps: [CpBrainCommandRequest]) async -> CpBrainCommandResult {
        guard let config = HaConfigStore.context()?.config else { return .failed(CpBrainText.unreachable) }
        let result = await CpBrainCommandRun.runSteps(steps, calls: calls(config, via: .commute))
        logger.notice("commute arm \(steps.map(\.word).joined(separator: "+"), privacy: .public): \(result.logWord, privacy: .public)")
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
        let before = latestFeedback()
        record("settle") { try $0.reconcile(with: data, at: Date()) }
        let after = latestFeedback()
        if let before, before != after {
            logger.notice("brain read settled the last command: \(after?.done == true ? "done" : after?.failure != nil ? "failed" : "running", privacy: .public)")
        }
    }

    /// After the command's end: the brain's card read again, then every surface redrawn. Its reload
    /// is the phone's own wait's (`ownWait`): the draw it asks for may close a confirm step, and must
    /// never be taken for the brain's push (F-96, #197's bug).
    private static func refreshAfterCommand() async {
        _ = await CpBrainViewCache.read()
        await CpLiveActivityController.syncFromStore()
        await CpWidgetOperation.reload(.ownWait)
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
