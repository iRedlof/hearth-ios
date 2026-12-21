import WidgetKit
import os
import HearthKit

/// QA-94 review (F-104: body taps never re-read). Every Hearth widget's timeline goes through here:
/// the reload WidgetKit makes after a blank tap (its stamp, `WidgetBlankTapStore`) draws the
/// widget's kept timeline and reads nothing; any other reload reads, and is kept for the next tap.
enum WidgetTimelineServe {
    private static let kept = WidgetKeptTimelines()
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "WidgetTimeline")

    static func serve<Entry: TimelineEntry & Sendable>(
        kind: String, family: WidgetFamily, completion: @escaping (Timeline<Entry>) -> Void,
        read: @escaping @Sendable () async -> (entries: [Entry], nextReload: Date)
    ) {
        let size = "\(family)"
        let key = WidgetBlankTapKey.key(kind: kind, family: size)
        let askedAt = Date()
        nonisolated(unsafe) let completion = completion
        // A blank tap's reload: the kept timeline, and a read again within 30 s at most.
        if WidgetBlankTapStore.stamps.spend(kind: kind, family: size, now: askedAt),
           let hit = kept.kept(key, as: Entry.self) {
            WidgetReadCount.addKeptDraw(kind: kind, family: size)
            log.notice("timeline \(key, privacy: .public): after a blank tap, the kept timeline")
            completion(Timeline(entries: hit.entries,
                                policy: .after(WidgetKeptTimelines.reload(after: hit.nextReload, now: askedAt))))
            return
        }
        switch kept.admit(key, now: askedAt, as: Entry.self, waiter: { joined in
            completion(Timeline(entries: joined.entries, policy: .after(joined.nextReload)))
        }) {
        case .joined:
            log.notice("timeline \(key, privacy: .public): joins the read under way")
        case .recent:
            log.notice("timeline \(key, privacy: .public): shares the read just made")
            if let hit = kept.kept(key, as: Entry.self) {
                completion(Timeline(entries: hit.entries, policy: .after(hit.nextReload)))
            }
        case .read:
            log.notice("timeline \(key, privacy: .public): reads")
            Task {
                WidgetReadCount.addRead(kind: kind, family: size)
                let fresh = await read()
                kept.finish(fresh.entries, nextReload: fresh.nextReload, for: key, at: Date())
                completion(Timeline(entries: fresh.entries, policy: .after(fresh.nextReload)))
            }
        }
    }
}
