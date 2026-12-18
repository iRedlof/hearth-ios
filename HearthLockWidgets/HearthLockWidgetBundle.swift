import WidgetKit
import SwiftUI
import os
import HearthKit

/// Hearth's Lock Screen widgets, in their own small extension (ruling F-74, QA-50): the main
/// widget extension already peaks near iOS's memory cap when every Home Screen widget reloads,
/// so the Lock Screen ChargePoint widgets do not add to it. This extension compiles only these
/// files and the Lock Screen views, and links only HearthKit.
@main
struct HearthLockWidgetBundle: WidgetBundle {
    var body: some Widget {
        CpLockScreenWidget()
    }
}

private let lockLog = Logger(subsystem: "com.rohit.hearth", category: "CpLockScreen")

/// The ChargePoint Lock Screen widgets: rectangle, circle and inline (owner pick A + D).
struct CpLockScreenWidget: Widget {
    static let families: [WidgetFamily] = [.accessoryRectangular, .accessoryCircular, .accessoryInline]

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: HearthAppGroup.cpLockWidgetKind, provider: CpLockProvider()) { entry in
            CpLockScreenView(copy: entry.copy, family: entry.family)
                .containerBackground(for: .widget) { Color.clear }
                // Read-only: a tap opens Hearth's ChargePoint page, as the Home Screen card's does.
                .widgetURL(cpDetailsLink)
        }
        .configurationDisplayName("ChargePoint")
        .description("Your ChargePoint site, waitlist, and charging at a glance.")
        .supportedFamilies(Self.families)
        .contentMarginsDisabled()
    }
}

struct CpLockEntry: TimelineEntry {
    let date: Date
    let copy: CpLockCopy
    let family: WidgetFamily
}

/// Draws the App Group's answer (`CpLockScreenStore`). It makes the Home Screen widget's brain
/// read itself only when no Home Screen ChargePoint widget is placed (nothing else keeps the
/// answer fresh) and the kept one is over a minute old; otherwise whoever reads reloads this
/// kind (`CpLockScreenReload`). It never calls ChargePoint.
struct CpLockProvider: TimelineProvider {
    func placeholder(in context: Context) -> CpLockEntry {
        CpLockEntry(date: .now, copy: cpLockSampleCopy(), family: context.family)
    }

    func getSnapshot(in context: Context, completion: @escaping (CpLockEntry) -> Void) {
        if context.isPreview { completion(placeholder(in: context)); return }
        let family = context.family
        nonisolated(unsafe) let completion = completion
        Task { completion(await Self.timeline(family: family).entries[0]) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CpLockEntry>) -> Void) {
        let family = context.family
        nonisolated(unsafe) let completion = completion
        Task { completion(await Self.timeline(family: family)) }
    }

    static func timeline(family: WidgetFamily, now: Date = .now) async -> Timeline<CpLockEntry> {
        guard let store = CpLockScreenStore.shared else {
            let copy = cpLockCopy(.unavailable(answer: "Unavailable", detail: nil), now: now)
            return Timeline(entries: [CpLockEntry(date: now, copy: copy, family: family)],
                            policy: .after(now.addingTimeInterval(CP_RELOAD_IDLE_SECONDS)))
        }
        var read = store.read(now: now)
        var ownRead = false
        if read.needsOwnRead(now: now), await !homeWidgetPlaced() {
            await store.readBrain(read, install: store.installId)
            read = store.read(now: Date())
            ownRead = true
        }
        let phase = cpLockPhase(read.input, now: now)
        let entries = ([now] + cpLockEntryDates(read.input, phase: phase, now: now)).map { date in
            CpLockEntry(date: date, copy: cpLockCopy(phase, staleAge: cpLockStaleAge(read.input, phase: phase, now: date), now: date),
                        family: family)
        }
        let reload = read.nextReload(now: now)
        lockLog.notice("lock timeline \(String(describing: family), privacy: .public): \(entries.count, privacy: .public) entries, own read \(ownRead, privacy: .public), reload in \(reload.timeIntervalSince(now), format: .fixed(precision: 0), privacy: .public) s")
        return Timeline(entries: entries, policy: .after(reload))
    }

    /// A Home Screen ChargePoint widget reads the brain at its own pace and reloads this kind.
    private static func homeWidgetPlaced() async -> Bool {
        await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                switch result {
                case .success(let widgets):
                    continuation.resume(returning: widgets.contains { $0.kind == HearthAppGroup.chargePointWidgetKind })
                case .failure(let error):
                    lockLog.error("lock: widget configurations unread: \(error.localizedDescription, privacy: .public)")
                    continuation.resume(returning: false)
                }
            }
        }
    }
}
