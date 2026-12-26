import Foundation
import os
import HearthKit

/// The App Group copy of Hearth Brain's last answer (`CpBrainViewRecord`), beside the brain-mode
/// verdict. The app and the widget extension both fetch and write it (newer wins by the brain's
/// `now`); the Live Activity and the widget's timeline read it.
enum CpBrainViewCache {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainView")
    private static let folder = "Library/Application Support/CPBrain"

    static var store: CpBrainViewStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpBrainViewStore(storage: CpBrainModeFileStorage(directory: container.appendingPathComponent(folder),
            name: CpBrainViewStore.recordName, maximumBytes: CpBrainViewStore.maximumBytes))
    }

    /// The signed-in Home Assistant account's last brain answer from this brain-mode stint; nil
    /// when there is none or Hearth is not in brain mode (`CpBrainSession.view`).
    static func current() -> CpBrainViewRecord? {
        guard let context = HaConfigStore.context(), context.config != nil else { return nil }
        return CpBrainModeCache.session?.view(scope: context.scope)
    }

    /// The brain's card as the app and the widget draw it in brain mode: keys that go to the
    /// brain, and the running or failed command on it (`CpBrainCard`). With the read, saying whether
    /// that card has a command nobody knows the end of (QA-416), from the same feedback.
    static func drawn(_ read: CpBrainReadResult) -> (card: CpSnapshot, read: CpBrainReadResult) {
        guard let scope = CpBrainCommands.scope else { return (read.display, read) }
        let feedback = CpBrainCommands.feedback(), now = Date()
        var read = read
        read.unanswered = CpBrainCard.unanswered(read.record, feedback: feedback, now: now)
        return (CpBrainCard.actionable(read, scope: scope, feedback: feedback, now: now), read)
    }

    /// When this process last had a good brain answer, for a wake (`CpLiveWake`): a failed read
    /// never stands in for a fresh one.
    private static let lastRead = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// When that read began.
    private static let lastBegan = OSAllocatedUnfairLock<Date?>(initialState: nil)
    static var lastReadBegan: Date? { lastBegan.withLock { $0 } }

    /// Seconds since this process last had a good brain answer; nil when it has had none.
    static func lastReadAge(now: Date = Date()) -> TimeInterval? {
        lastRead.withLock { $0 }.map { now.timeIntervalSince($0) }
    }

    /// Reads ChargePoint from Hearth Brain and brings the verdict in line with the answer
    /// (`CpBrainSession.read`). Nil when that answer took Hearth out of brain mode, so the caller
    /// runs today's path. It never touches ChargePoint itself.
    static func read() async -> CpBrainReadResult? {
        guard let context = HaConfigStore.context(), let config = context.config,
              let session = CpBrainModeCache.session else { return nil }
        let calls = CpBrainModeCache.calls(HaClient(config))
        // Each brain answer also settles a command the phone gave up on (a timeout, a lost 202).
        let settling = CpBrainCalls(probe: calls.probe, configJson: calls.configJson, snapshotJson: {
            let data = try await calls.snapshotJson()
            CpBrainCommands.settle(with: data)
            return data
        })
        let began = Date()
        let result = await session.read(scope: context.scope, calls: settling)
        if let reading = result?.record { CpBrainCommands.note(reading) }
        if let result, result.failure == nil {
            lastRead.withLock { $0 = Date() }
            lastBegan.withLock { $0 = began }
        }
        logger.info("brain read \(result.map { $0.failure ?? "ok" } ?? "left brain mode", privacy: .public)")
        return result
    }
}
