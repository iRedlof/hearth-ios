import Foundation

/// A failed Lock or Arm whose alert was shown. Should the device be as asked after all, that alert is wrong and
/// goes. A newer command to the device ends it.
public struct ToldFailure: Codable, Equatable, Sendable {
    let operationID: String
    /// The state that was asked for.
    let target: String
    let at: Date
    /// Where a Lock's is with iOS. nil: an Arm's, or a record from before QA-492.
    var noticeID: String?
    var lockNoticeID: String { noticeID ?? LockSafetyText.alertID }
}

extension HaCommandState {
    mutating func told(_ operationID: String, _ entityID: String, target: String?, now: Date, noticeID: String? = nil) {
        guard let target else { return }
        toldFailures = (toldFailures ?? [:]).merging([entityID: ToldFailure(operationID: operationID, target: target, at: now, noticeID: noticeID)]) { $1 }
    }
}

extension HaStateStore {
    /// The device reads as asked after its failure was told: true once, and the alert is the caller's to take away.
    func correctToldFailure(expectedScope: String, reading: HaStateReading, now: Date) throws -> Bool {
        try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, let told = state.toldFailures?[reading.entityID], reading.checkedAt > told.at,
                  // A newer Lock is just putting its own alert up: the next reading decides.
                  state.newerLock(than: told.operationID)?.entityID != reading.entityID,
                  reading.checkedAt <= now.addingTimeInterval(widgetDispatchSkewTolerance),
                  alarmObservation(reading, entityID: reading.entityID)?.state == told.target else { return (false, false) }
            state.toldFailures?[reading.entityID] = nil
            // The card's failure for it goes too.
            if let operation = state.alarmOperation, operation.id == told.operationID, !operation.pending {
                state.alarmOperation = nil
                state.alarmRevision = UUID().uuidString
            }
            return (true, true)
        }.value
    }
}
