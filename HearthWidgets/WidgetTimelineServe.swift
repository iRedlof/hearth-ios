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
        let key = WidgetBlankTapKey.key(kind: kind, family: "\(family)")
        let askedAt = Date()
        nonisolated(unsafe) let completion = completion
        if WidgetBlankTapStore.stamps.spend(key, now: askedAt), let hit = kept.kept(key, as: Entry.self) {
            log.notice("timeline \(key, privacy: .public): after a blank tap, the kept timeline")
            completion(Timeline(entries: hit.entries,
                                policy: .after(WidgetKeptTimelines.reload(after: hit.nextReload, now: askedAt))))
            return
        }
        Task {
            WidgetReadCount.add(kind: kind)
            let fresh = await read()
            kept.keep(fresh.entries, nextReload: fresh.nextReload, for: key)
            completion(Timeline(entries: fresh.entries, policy: .after(fresh.nextReload)))
        }
    }
}
