import Foundation
import os
import HearthKit

/// Where the ChargePoint Lock Screen widgets read from: the Home Screen widget's own answer. In
/// brain mode the brain's last view (`CpBrainViewCache`, which the timeline's read just wrote); on
/// the phone's path, the stored reading. Nothing here calls ChargePoint or Hearth Brain.
enum CpLockScreenSource {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpLockScreen")
    /// App Group defaults key of the last session seen (`CpLockSession`), for "Charging done".
    static let sessionKey = "cp.lockScreen.lastSession"

    /// The widgets' input for the card the timeline drew, `unread` when its read failed. Updates
    /// the kept session from the same reading.
    static func input(display: CpSnapshot, unread: Bool, now: Date = .now) -> CpLockInput {
        if CpBrainModeCache.runsChargePoint {
            let record = CpBrainViewCache.current()
            return CpLockInput(state: record?.state, display: display, observedAt: record?.observedAt,
                               plugsCheckedAt: record?.plugsCheckedAt, charging: record?.charging,
                               readFailed: unread || record?.failedAt != nil, brainMode: true,
                               session: keepSession(state: record?.state, observedAt: record?.observedAt))
        }
        let stored: CpStoreSnapshot?
        do { stored = try CpSessionStore.context() } catch {
            logger.notice("lock screen: no stored reading")
            stored = nil
        }
        let state: CpState?
        do { state = try stored?.viewState } catch { state = nil }
        return CpLockInput(state: state, display: display, observedAt: stored?.reading?.observedAt,
                           readFailed: unread || stored?.failure != nil, brainMode: false,
                           session: keepSession(state: state, observedAt: stored?.reading?.observedAt))
    }

    /// The copy for each moment of the timeline: now, and each later moment the same reading reads
    /// differently (`cpLockEntryDates`).
    static func copies(_ input: CpLockInput, now: Date = .now) -> [(date: Date, copy: CpLockCopy)] {
        let phase = cpLockPhase(input, now: now)
        return ([now] + cpLockEntryDates(input, phase: phase, now: now)).map { date in
            (date, cpLockCopy(phase, staleAge: cpLockStaleAge(input, phase: phase, now: date), now: date))
        }
    }

    /// The kept session after this reading (`cpLockSessionMemory`), written back when it changed.
    private static func keepSession(state: CpState?, observedAt: Date?) -> CpLockSession? {
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        let kept = defaults?.data(forKey: sessionKey).flatMap { try? JSONDecoder().decode(CpLockSession.self, from: $0) }
        let next = cpLockSessionMemory(kept, state: state, observedAt: observedAt)
        guard next != kept else { return next }
        if let next {
            do { defaults?.set(try JSONEncoder().encode(next), forKey: sessionKey) } catch {
                logger.error("lock screen: session not kept: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            defaults?.removeObject(forKey: sessionKey)
        }
        return next
    }
}

/// The Lock Screen widgets' gallery and placeholder: the mock's Not in line ("3 free", "of 22").
enum CpLockScreenSample {
    static func copy(now: Date = .now) -> CpLockCopy {
        cpLockCopy(.notInLine(free: 3, total: 22, checkedAt: now.addingTimeInterval(-60)), now: now)
    }
}
