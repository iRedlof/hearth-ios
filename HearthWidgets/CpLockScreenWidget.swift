import WidgetKit
import SwiftUI
import os
import HearthKit

private let cpLockLog = Logger(subsystem: "com.rohit.hearth", category: "CpTimeline")

/// One ChargePoint read at a time in the widget extension. A widget push (or the app's reload)
/// asks every placed ChargePoint widget for its timeline at once: the Home Screen card and each
/// Lock Screen slot. They share the read already running instead of each making their own, so
/// adding Lock Screen widgets adds no Hearth Brain or ChargePoint calls.
actor CpWidgetReadGate {
    static let shared = CpWidgetReadGate()

    typealias Read = (snap: CpSnapshot, unread: Bool)
    private var running: Task<Read, Never>?

    func read(_ body: @escaping @Sendable () async -> Read) async -> Read {
        if let running { return await running.value }
        let task = Task { await body() }
        running = task
        let value = await task.value
        running = nil
        return value
    }
}

extension CpProvider {
    /// A brain answer this recent is drawn as it is: another ChargePoint widget's read (or the
    /// app's) has just written it, so the Lock Screen slot reads no more.
    static let lockFreshSeconds: TimeInterval = 60

    /// The Lock Screen widgets' timeline: the Home Screen widget's read (shared, or a fresh enough
    /// brain answer), drawn now and at each later moment it reads differently, reloaded at the
    /// same pace as the Home Screen card.
    static func lockTimeline(now: Date = .now) async -> Timeline<CpEntry> {
        let (snap, unread) = await lockRead(now: now)
        let input = CpLockScreenSource.input(display: snap, unread: unread, now: now)
        let entries = CpLockScreenSource.copies(input, now: now).map { CpEntry(date: $0.date, snap: snap, lock: $0.copy) }
        let reload = unread
            ? CpBrainModeResolve.reloadAfterFailure(now: now, scope: CpBrainModeCache.signedInScope,
                                                    backoff: CpBrainModeCache.currentProbeBackoff,
                                                    nextReload: nextReload(now: now))
            : nextReload(now: now)
        cpLockLog.notice("lock timeline: \(entries.count, privacy: .public) entries, unread \(unread, privacy: .public), reload in \(reload.timeIntervalSince(now), format: .fixed(precision: 0), privacy: .public) s")
        return Timeline(entries: entries, policy: .after(reload))
    }

    private static func lockRead(now: Date) async -> CpWidgetReadGate.Read {
        #if DEBUG
        if ParityCatalog.activeWidgetID(prefix: "chargepoint") != nil { return (.sample, false) }
        #endif
        if CpBrainModeCache.runsChargePoint, let record = CpBrainViewCache.current(), record.failedAt == nil,
           now.timeIntervalSince(record.receivedAt) < lockFreshSeconds, now >= record.receivedAt {
            return (record.display, false)
        }
        return await CpWidgetReadGate.shared.read { await fetchReporting() }
    }
}

/// The ChargePoint widget in each slot: the Beacon card (or a key's confirm step) on the Home
/// Screen, the read-only Lock Screen views there. Every tap opens Hearth's ChargePoint page.
struct ChargePointEntryView: View {
    let entry: CpEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        content.widgetURL(cpDetailsLink)
    }

    @ViewBuilder private var content: some View {
        if family.isCpLockScreen {
            // Every Lock Screen entry carries its words; none would be a read that never happened.
            CpLockScreenView(copy: entry.lock ?? cpLockCopy(.unavailable(answer: "Unavailable", detail: nil), now: entry.date),
                             family: family)
                .containerBackground(for: .widget) { Color.clear }
        } else {
            CardStyledContent(beacon: .chargePoint) {
                ParityWidgetContent(prefix: "chargepoint") {
                    if let step = entry.confirm { CpConfirmStepView(step: step, phase: entry.confirmPhase, now: entry.date) }
                    else { CpBeaconView(entry.snap, drawnFor: entry.date) }
                }
            }
        }
    }
}
