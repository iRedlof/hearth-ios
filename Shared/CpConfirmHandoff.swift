import Foundation
import os
import HearthKit

/// A confirm step's chosen command, handed off (`CpCommandHandoff`): the answer intent returns as
/// soon as Hearth Brain has the request, so WidgetKit draws the step loading ("Joining…") instead of
/// the step it kept on screen until the intent returned (11 s for a sandbox join, 2026-12-15). The
/// command runs on to its outcome in this process, kept awake by an expiring activity; `ended` then
/// settles the step (done: the card; a failure: shown on the step). If iOS ends that time first,
/// the command is cancelled, and the brain's pushes, the widget's next read and the step's own
/// deadline settle what it shows (never "Joined" before the brain says so).
@MainActor enum CpConfirmHandoff {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpConfirmHandoff")

    /// `requestIds`: the ids the step made (kept for Try again). `stillCurrent`: whether the run is
    /// still the step's (asked before each later step). `ended`: after the command path returned,
    /// with its result (nil: none, the phone's own path), still awake.
    static func send(_ step: CpConfirmStep, origin: String, via: HaBrainCommandVia, requestIds: [String],
                     stillCurrent: @escaping @Sendable () async -> Bool,
                     ended: @escaping @MainActor @Sendable (CpBrainCommandResult?) async -> Void) async {
        let started = Date()
        let awake = CpProcessAwake(reason: "ChargePoint command")
        // A fast command keeps the intent until it is done (owner bug, TestFlight 86): the reload
        // after an intent is free, while a phone neither keeps this process's own wait running
        // nor reloads for every push. A slow one (a join) still returns at the hand-off.
        let waits = cpConfirmWaitsForResult(step)
        let task = await CpCommandHandoff.start(bound: waits ? cpConfirmWaitBound : CpCommandHandoff.bound,
                                                waitsForEnd: waits) { onSent in
            // The follow-up read is fast for every confirm (0.3 s, and waits out the brain's re-read),
            // so a process iOS lets run closes the step soon after the brain.
            // A join reports done at its row, so "Joined · Finding your place…" shows at once (live6:
            // waiting out its re-read kept "Joining…" until the push); the rest wait out the re-read.
            let settles: Bool = switch step {
            case .perform("join", _), .setAuto(.join): false
            default: true
            }
            let result = await CpBrainCommandRun.$fastWait.withValue(settles) {
                await CpCardSource.send(step, origin: origin, via: via, requestIds: requestIds,
                                        stillCurrent: stillCurrent, onSent: onSent)
            }
            await ended(result)
            awake.end()
        }
        awake.onExpiry { task.cancel() }
        logger.notice("confirm command \(waits ? "waited for" : "handed off", privacy: .public) after \(Date().timeIntervalSince(started), format: .fixed(precision: 2), privacy: .public) s")
    }
}

/// The widget's step still loading after the phone's own wait ended (QA-699): the brain's row of its
/// request is read on (`cpConfirmFollow`), kept awake by an expiring activity, and its kept final result
/// asks for the one reload that draws it (`cpConfirmFollowDraws`). The timeline never waits for it, and
/// it never sends.
@MainActor enum CpConfirmFollowUp {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpConfirmFollowUp")
    private static let turn = CpConfirmFollowTurn()

    static func start(_ step: CpPendingConfirm, phase: CpConfirmSendPhase?) {
        guard let sending = step.sending,
              cpConfirmFollows(sending, phase: phase, feedback: CpBrainCommands.latestFeedback()) else { return }
        let requestId = sending.requestId
        guard turn.begin(requestId) else { return }
        logger.notice("confirm follow-up started")
        let awake = CpProcessAwake(reason: "ChargePoint result")
        let task = Task {
            await cpConfirmFollow(requestId, isCurrent: {
                // Read afresh each time: a closed step, a new question or a new command ends it.
                guard let now = CpPendingConfirmStore.load(.widget)?.sending, now.requestId == requestId else { return false }
                return cpConfirmWaitEnded(now, feedback: CpBrainCommands.latestFeedback())
            }, read: { await CpBrainCommands.snapshotForFollowUp() }, settle: { CpBrainCommands.settle(with: $0) })
            turn.end(requestId)
            let draws = cpConfirmFollowDraws(requestId, sending: CpPendingConfirmStore.load(.widget)?.sending,
                                             feedback: CpBrainCommands.latestFeedback())
            logger.notice("confirm follow-up ended: \(draws ? "a final result, drawn" : "nothing to draw", privacy: .public)")
            if draws { CpPendingConfirmStore.reloadWidget(.ownWait) }
            awake.end()
        }
        awake.onExpiry { task.cancel() }
    }
}

/// Keeps the process running while a handed-off command finishes
/// (`ProcessInfo.performExpiringActivity`, which the app and the widget extension both have).
/// `end()` lets it go; `onExpiry` runs if iOS takes the time back first.
final class CpProcessAwake: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var ended = false
    private var expired = false
    private var expiry: (@Sendable () -> Void)?

    init(reason: String) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { [self] expiring in
            if expiring {
                let run: (@Sendable () -> Void)? = lock.withLock {
                    expired = true
                    return expiry
                }
                run?()
                done.signal()
            } else {
                // The process stays up while this block waits: until `end()` or the expiry.
                done.wait()
            }
        }
    }

    func end() {
        let first = lock.withLock {
            defer { ended = true }
            return !ended
        }
        if first { done.signal() }
    }

    /// `body` runs at the expiry; at once if it has already come.
    func onExpiry(_ body: @escaping @Sendable () -> Void) {
        let now = lock.withLock {
            expiry = body
            return expired
        }
        if now { body() }
    }
}
