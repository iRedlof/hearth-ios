import Foundation
import os
import HearthKit

/// The one alert of an Arm that didn't arm (F-106x, QA-213). `ArmSafetyCheck` in the store says whose it is
/// and when it is due; here it is only shown or taken away.
enum ArmSafety {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "ArmSafety")

    /// "Couldn't confirm" is with the system before the retry starts: if iOS stops Hearth, it still comes.
    /// false: no retry.
    static func begin(_ operation: AlarmOperation, scope: String, store: HaStateStore) -> Bool {
        do {
            guard try store.beginArmCheck(expectedScope: scope, operationID: operation.id) else { return false }
        } catch {
            // Nothing could take the alert away again, but a silent failed Arm is worse.
            log(error)
            schedule(at: .now.addingTimeInterval(ArmSafetyText.cantConfirmAfter))
            return false
        }
        schedule(at: .now.addingTimeInterval(ArmSafetyText.cantConfirmAfter))
        return true
    }

    /// The retry is about to send again.
    static func sends(_ operation: AlarmOperation, scope: String, store: HaStateStore) {
        do {
            if let due = try store.armCheckSends(expectedScope: scope, operationID: operation.id) { postpone(to: due, store: store) }
        } catch { log(error) }
    }

    /// The retry's ending. Without an answer the alert stays due, for a later reading to settle.
    static func ended(_ ending: ArmRetryEnding, _ operation: AlarmOperation, scope: String, store: HaStateStore) {
        do {
            switch ending {
            case .unknown, .stillArming: try store.armCheckRetryOver(expectedScope: scope, operationID: operation.id)
            case .armed, .otherMode, .notArmed, .triggered:
                if try store.endArmCheck(expectedScope: scope, operationID: operation.id, armed: ending == .armed) {
                    tell(ending, action: operation.action)
                }
            }
        } catch { log(error) }   // the scheduled alert still comes
    }

    /// Any good reading of the alarm decides it, also after the alert showed.
    static func settle(store: HaStateStore, context: HaStoreSnapshot) {
        guard let check = context.armCheck, let reading = context.readings[check.entityID] else { return }
        settle(store: store, scope: context.scope, action: check.action, reading: reading)
    }

    static func settle(store: HaStateStore, scope: String, action: String, reading: HaStateReading) {
        do {
            switch try store.settleArmCheck(expectedScope: scope, reading: reading) {
            case .waiting: break
            case .postponed(let due): postpone(to: due, store: store)
            case .ended(let ending): tell(ending, action: action)
            }
        } catch { log(error) }
    }

    /// Goodnight sends its own Arm: from here on its own notice speaks for the alarm.
    static func superseded(store: HaStateStore, scope: String) {
        do { try store.dropArmCheck(expectedScope: scope) } catch { log(error) }
        removeNotice()
    }

    static func removeNotice() { HouseNotify.remove(id: ArmSafetyText.alertID) }

    private static func tell(_ ending: ArmRetryEnding, action: String) {
        removeNotice()
        guard HouseFeaturesStore.safetyEnabled, let alert = ArmSafetyText.alert(ending, action: action) else { return }
        HouseNotify.postImmediate(id: ArmSafetyText.alertID, title: alert.title, body: alert.body)
    }

    private static func schedule(at due: Date) {
        let alert = ArmSafetyText.cantConfirm
        HouseNotify.schedule(id: ArmSafetyText.alertID, title: alert.title, body: alert.body, after: due.timeIntervalSinceNow)
    }

    private static func postpone(to due: Date, store: HaStateStore) {
        schedule(at: due)
        // A newer command may have taken it away in between.
        do { if try store.snapshot().armCheck == nil { removeNotice() } } catch { log(error) }
    }

    private static func log(_ error: Error) {
        logger.error("arm check store failed: \(error.localizedDescription, privacy: .public)")
    }
}
