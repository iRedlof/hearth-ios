import Foundation
import HearthCore

/// An end the brain owes a Live Activity it started by push whose activity token had not come when
/// the run ended (QA-49, sandbox E2E 0.3.31): with no token there was nothing to end it with, so
/// the activity stayed on the Lock Screen. The end is kept (`owed-live-end.json`) and sent, gone at
/// once (F-68), the moment that same install registers an activity token. It lapses after
/// `lifetime` (ActivityKit's own 8 h cap on an activity), is never sent to another install, and a
/// new run on that phone clears it.
struct OwedLiveEnd: Codable, Sendable, Equatable {
    static let fileName = "owed-live-end.json"
    /// An activity lives at most 8 h (ActivityKit); an end owed longer has nothing left to end.
    static let lifetime: TimeInterval = 8 * 3600

    /// The install whose activity it is.
    let deviceId: String
    /// The run's final content (the Complete card when it reached it).
    let content: CpLiveContent
    let complete: Bool
    /// The run (its start), and when the end became owed.
    let run: Date
    let at: Date

    func lapsed(at now: Date) -> Bool { now.timeIntervalSince(at) >= Self.lifetime || now < at - 60 }
}

extension PushCenter {
    /// Keeps `owed`, replacing any earlier debt (one run at a time). A failed write is logged: the
    /// end is still owed in memory.
    func oweEnd(_ owed: OwedLiveEnd) async {
        await ensureLoaded()
        owedEnd = owed
        do {
            try OwnerOnlyFile.write(try Self.encoder.encode(owed), to: owedEndFile, directorySync: directorySync)
        } catch {
            await log.error("\(OwedLiveEnd.fileName) could not be saved: \(error)")
        }
    }

    /// Clears the debt (`deviceId` nil: whichever phone; else only that phone's), and says why.
    func clearOwedEnd(for deviceId: String? = nil, because why: String) async {
        await ensureLoaded()
        guard let owed = owedEnd, deviceId == nil || owed.deviceId == deviceId else { return }
        owedEnd = nil
        do {
            try OwnerOnlyFile.remove(owedEndFile, directorySync: directorySync)
        } catch {
            await log.error("\(OwedLiveEnd.fileName) could not be removed: \(error)")
        }
        journal?.log(JournalEntry(t: clock.now(), kind: .push).with {
            $0.push = "liveEnd"
            $0.outcome = "cleared"
            $0.note = "owed end cleared · \(why)"
            $0.device = PushDevice.shortId(owed.deviceId)
        })
    }

    /// A registration from the install the end is owed to, with an activity token: the end goes now,
    /// dismissed at once, and the debt is paid. A lapsed debt is dropped.
    func payOwedEnd(to device: PushDevice) async {
        guard let owed = owedEnd else { return }
        if owed.lapsed(at: clock.now()) {
            await clearOwedEnd(because: "lapsed after \(Int(OwedLiveEnd.lifetime / 3600)) h")
            return
        }
        guard owed.deviceId == device.deviceId, !device.activityTokens.isEmpty else { return }
        enqueue(.liveEnd(owed.content, complete: owed.complete), for: device.deviceId,
                why: "owed end: the activity token came")
        await clearOwedEnd(for: device.deviceId, because: "sent")
    }

    /// The debt, once lapsed, is dropped (the daily prune and every registration look).
    func dropLapsedOwedEnd() async {
        await ensureLoaded()
        guard let owed = owedEnd, owed.lapsed(at: clock.now()) else { return }
        await clearOwedEnd(because: "lapsed after \(Int(OwedLiveEnd.lifetime / 3600)) h")
    }
}
