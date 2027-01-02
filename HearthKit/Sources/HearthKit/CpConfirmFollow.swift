import Foundation

// A confirm step whose command outlasts the phone's own wait (QA-699): iOS ends the widget
// process's time while Hearth Brain still runs the request. The step then goes on reading the brain's
// row of that request while it is drawn loading, for as long as iOS lets the process run. It only
// reads: nothing here can send, and only the brain's own final row ends it with a result.

/// How often the row is read on: less often than the own wait (`CpBrainCommandRun.pollInterval`), for
/// Hearth Brain's sake and the widget's time.
public let cpConfirmFollowInterval: TimeInterval = 2

/// One reading per request at a time, however many timelines iOS asks for at once: `begin` is true for
/// the first only, until its `end`. Another request takes the place of the one before, whose reading
/// then ends by itself (`cpConfirmFollow`'s `isCurrent`).
@MainActor public final class CpConfirmFollowTurn {
    private var requestId: String?

    public init() {}

    public func begin(_ requestId: String) -> Bool {
        guard self.requestId != requestId else { return false }
        self.requestId = requestId
        return true
    }

    public func end(_ requestId: String) {
        if self.requestId == requestId { self.requestId = nil }
    }
}

/// Whether the phone's own wait for `sending` ended without a result, so nothing reads its row now.
/// Only its own request counts: a newer command's feedback, or the same request sent again
/// (`CpBrainCommandFeedbackStore.begin`), is not a wait that ended.
public func cpConfirmWaitEnded(_ sending: CpConfirmSending, feedback: CpBrainCommandFeedback?) -> Bool {
    guard sending.doneAt == nil, sending.failure == nil, let feedback, !feedback.done,
          feedback.requestId.lowercased() == sending.requestId.lowercased() else { return false }
    return feedback.stillWorkingSince != nil || feedback.failure == CpBrainCommandText.timeout
}

/// Whether a widget drawing `phase` goes on reading the row of `sending`. Once the result is known
/// the step is no longer loading, so the reload it asked for never starts another.
public func cpConfirmFollows(_ sending: CpConfirmSending, phase: CpConfirmSendPhase?,
                             feedback: CpBrainCommandFeedback?) -> Bool {
    phase == .loading && cpConfirmWaitEnded(sending, feedback: feedback)
}

/// Whether the widget is asked to draw once a reading of `requestId` ended, however it ended: only while
/// its step (`sending`, read afresh) is still open, and only on a final result that is kept (`feedback`,
/// read afresh). Another reader may have kept it, and that one need not have asked for a draw; a result
/// that could not be kept would be drawn as still loading.
public func cpConfirmFollowDraws(_ requestId: String, sending: CpConfirmSending?,
                                 feedback: CpBrainCommandFeedback?) -> Bool {
    let id = requestId.lowercased()
    guard let sending, sending.requestId.lowercased() == id,
          let feedback, feedback.requestId.lowercased() == id, feedback.endedAt != nil else { return false }
    return feedback.done || (feedback.failure != nil && feedback.failure != CpBrainCommandText.timeout)
}

/// Reads the brain's snapshot (`read`) every `cpConfirmFollowInterval`, at most `window`, until its row
/// of `requestId` is final: that answer goes to `settle`, once. True only then. False, claiming nothing,
/// when the step or its command is no longer this one (`isCurrent`: closed, a new question, a newer
/// command, sent again), when iOS takes the time back (the task is cancelled), or at the window's end,
/// after which no new read begins. A read that fails is asked again.
@discardableResult
public func cpConfirmFollow(_ requestId: String, window: TimeInterval = CpBrainCommandRun.resultWindow,
                            isCurrent: @Sendable () async -> Bool,
                            read: @Sendable () async -> Data?, settle: @Sendable (Data) -> Void,
                            clock: CpBrainCommandRun.Clock = Date.init,
                            sleep: CpBrainCommandRun.Sleep = CpBrainCommandRun.realSleep) async -> Bool {
    let ends = clock().addingTimeInterval(window)
    while !Task.isCancelled, clock() < ends {
        await sleep(cpConfirmFollowInterval)
        // The clock last, right before the read: the process may have been suspended past the window.
        guard await isCurrent(), !Task.isCancelled, clock() <= ends else { return false }
        guard let data = await read() else { continue }
        switch CpBrainRequestRow.outcome(of: requestId, in: data) {
        case .running?, nil: continue
        case .finished?, .ended?:
            guard await isCurrent() else { return false }
            settle(data)
            return true
        }
    }
    return false
}
