import Foundation
import os
import HearthKit

/// The app's own copy of `CpLiveGoneLedger` (QA-58): in the app's standard defaults, so it is
/// local to this phone and never uploaded, logged or shared with the widget extension. One change
/// at a time, so the observer and a sweep never both claim one card's change.
enum CpLiveGoneStore {
    private static let key = "cp.liveActivity.goneLedger"
    private static let lock = NSLock()
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "cp-live-activity")

    /// Reads the ledger, changes it, and keeps the result, under one lock.
    static func update<Value>(_ change: (CpLiveGoneLedger) -> (CpLiveGoneLedger, Value)) -> Value {
        lock.withLock {
            let (next, value) = change(load())
            save(next)
            return value
        }
    }

    /// One card's ActivityKit change, claimed for its one record.
    static func claim(_ id: String, _ state: CpLiveObservedState) -> Bool {
        update { ledger in ledger.claiming(CpLiveGoneLedger.key(id, state)) }
    }

    static func forget(_ id: String) {
        update { ledger in (ledger.forgetting(id), ()) }
    }

    private static func load() -> CpLiveGoneLedger {
        guard let data = UserDefaults.standard.data(forKey: key) else { return CpLiveGoneLedger() }
        do { return try JSONDecoder().decode(CpLiveGoneLedger.self, from: data) } catch {
            // An unreadable ledger starts again: at worst one card's "gone" is said once more.
            logger.error("Live Activity ledger unreadable, starting again: \(error.localizedDescription, privacy: .public)")
            return CpLiveGoneLedger()
        }
    }

    private static func save(_ ledger: CpLiveGoneLedger) {
        do { UserDefaults.standard.set(try JSONEncoder().encode(ledger), forKey: key) } catch {
            logger.error("Live Activity ledger not kept: \(error.localizedDescription, privacy: .public)")
        }
    }
}
