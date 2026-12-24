import WidgetKit
import os
import HearthKit

/// QA-94 review (F-104: body taps never re-read). Every Hearth widget's timeline goes through here:
/// the reload WidgetKit makes after a blank tap (its stamp, `WidgetBlankTapStore`) draws the
/// widget's kept timeline and reads nothing; any other reload reads, and is kept for the next tap.
/// A read is shared only while nothing changed since it began (`WidgetChange`).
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
        let change = WidgetChange.current(kind: kind)
        nonisolated(unsafe) let completion = completion
        #if DEBUG
        WidgetDueSeam.apply(key, to: kept)
        #endif
        // A blank tap's reload (WidgetKit makes one after every intent): the kept timeline, on its own schedule.
        if WidgetBlankTapStore.stamps.spend(kind: kind, family: size, now: askedAt),
           let hit = kept.kept(key, unchangedAt: change, as: Entry.self),
           WidgetKeptTimelines.drawsKept(scheduled: hit.nextReload, now: askedAt) {
            WidgetReadCount.addKeptDraw(kind: kind, family: size)
            log.notice("timeline \(key, privacy: .public): after a blank tap, the kept timeline")
            completion(Timeline(entries: hit.entries, policy: .after(hit.nextReload)))
            return
        }
        switch kept.admit(key, now: askedAt, stamp: change, as: Entry.self, waiter: { joined in
            completion(Timeline(entries: joined.entries, policy: .after(joined.nextReload)))
        }) {
        case .joined:
            log.notice("timeline \(key, privacy: .public): joins the read under way")
        case .queued:
            log.notice("timeline \(key, privacy: .public): changed since the read under way began, reads after it")
        case .recent:
            log.notice("timeline \(key, privacy: .public): shares the read just made")
            if let hit = kept.kept(key, as: Entry.self) {
                completion(Timeline(entries: hit.entries, policy: .after(hit.nextReload)))
            }
        case .read:
            log.notice("timeline \(key, privacy: .public): reads")
            Task {
                var first: ((Timeline<Entry>) -> Void)? = completion
                var readsAgain = true
                while readsAgain {
                    WidgetReadCount.addRead(kind: kind, family: size)
                    let fresh = await read()
                    let landed = kept.finish(fresh.entries, nextReload: fresh.nextReload, for: key, at: Date(),
                                             stamp: WidgetChange.current(kind: kind))
                    first?(Timeline(entries: fresh.entries, policy: .after(landed.nextReload)))
                    first = nil   // the later reads are the queued reloads' (their waiters)
                    readsAgain = landed.readsAgain
                }
            }
        }
    }
}
