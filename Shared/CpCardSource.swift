import Foundation
import os
import HearthKit

/// The ChargePoint card as it stands when a confirm opens (Hearth's sheet, or a widget or Live
/// Activity key's in-place step): the brain's in brain mode, else the phone's own store. Read once,
/// from the App Group, with no network call.
@MainActor enum CpCardSource {
    struct Card {
        let display: CpSnapshot
        let state: CpState?
        let location: CpLocation?
        let autoArmed: Bool
        let acceptMode: CpAcceptMode?
        /// The chargers a join leaves out (Hearth Brain 0.3.6); nil: none, or the phone's own run.
        var excludedChargers: [Int64]? = nil
        /// The Auto run as the details sheet's run plan reads it (F-107): the phone's own run in
        /// full; Hearth Brain's answer says only whether Auto is on.
        var run: CpDetailsRun? = nil
    }

    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpCardSource")

    static func current(now: Date = .now) -> Card? {
        if CpBrainModeCache.runsChargePoint {
            guard let record = CpBrainViewCache.current() else { return nil }
            let armed = record.state?.autoOn ?? record.display.autoOn
            return Card(display: record.display, state: record.state, location: record.state?.location,
                        autoArmed: armed, acceptMode: record.acceptMode,
                        excludedChargers: record.excludedChargers, run: CpDetailsRun(armed: armed))
        }
        do {
            let stored = try CpSessionStore.context()
            return Card(display: try stored.displaySnapshot(now: now), state: try stored.viewState,
                        location: stored.location, autoArmed: stored.run.armed, acceptMode: nil,
                        run: CpDetailsRun(stored.run))
        } catch {
            logger.error("ChargePoint card not read for a sheet: \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

    /// The sheet's words about the site and the run; a card that can't be read says "ChargePoint".
    /// The charger count is the ones a join includes: the excluded ones are left out.
    static func confirmContext(_ card: Card?) -> CpConfirmContext {
        var context = CpConfirmContext(site: card?.location?.title ?? card?.display.site ?? "ChargePoint",
                         address: card?.location?.fullAddress ?? "",
                         chargers: cpIncludedChargerCount(deviceIds: card?.location?.deviceIds ?? [],
                                                          excluded: card?.excludedChargers),
                         snoozesLeft: card?.state?.snoozesLeft, autoArmed: card?.autoArmed ?? false,
                         charger: card?.display.goTo, acceptMode: card?.acceptMode,
                         siteChargers: card?.location.map { cpSiteChargerCount(deviceIds: $0.deviceIds) })
        // Brain 0.3.9: Join and Auto-run then offer Excluded chargers, never a join of none.
        context.zeroIncluded = card?.display.zeroIncluded == true
        return context
    }

    /// Sends the answer with the origin the key was drawn with (captured at the first tap); the
    /// runtime (or the brain) refuses it when the card has changed since. `via`: where the key was
    /// (the widget's step, the Live Activity's, or the app's sheet a widget link opened: `widget`).
    /// `requestIds`: the ids a confirm step made (nil: new ones). `stillCurrent`: asked before each
    /// later step of Join + Auto on an older brain. `onSent`: once Hearth Brain has the command
    /// (`CpCommandHandoff`). Returns the brain's result; nil on the phone's own path.
    @discardableResult
    static func send(_ step: CpConfirmStep, origin: String, via: HaBrainCommandVia, requestIds: [String]? = nil,
                     stillCurrent: @escaping @Sendable () async -> Bool = { true },
                     onSent: @escaping @Sendable () async -> Void = {}) async -> CpBrainCommandResult? {
        switch step {
        case .perform(let name, let minutes):
            // The Live Activity's Stop: its origin names no session; the kept answer's (QA-109).
            let origin = name == "stop" && via == .liveActivity ? await liveStopOrigin(origin) : origin
            return await CpWidgetOperation.perform(name, origin: origin, snoozeMinutes: minutes, via: via,
                                                   requestIds: requestIds, onSent: onSent)
        case .setAuto(let mode):
            // Join + Auto's plan was decided at the tap (one id: joinAuto); never re-read here.
            let joinAuto = requestIds.map { cpConfirmJoinAuto(step, requestIds: $0) }
            return await CpWidgetOperation.setAuto(mode.rawValue, origin: origin, via: via, requestIds: requestIds,
                                                   joinAuto: joinAuto, stillCurrent: stillCurrent, onSent: onSent)
        // Nothing to send: the step's key links to Excluded chargers (`cpExcludedChargersLink`).
        case .openExcludedChargers: return nil
        }
    }

    /// The Live Activity's Stop origin with the session the kept answer names, the brain read once
    /// first when it has none (`CpBrainCard.liveStopOrigin`). The read is the brain cache's own
    /// (read-only: never Auto, never the Morning commute arming a full fetch can start).
    private static func liveStopOrigin(_ origin: String) async -> String {
        await CpBrainCard.liveStopOrigin(origin, kept: { CpBrainViewCache.current() },
                                         read: { _ = await CpBrainViewCache.read() })
    }

    /// The card as last read, from the App Group (no network): Hearth Brain's kept answer in brain
    /// mode, else the phone's stored reading. What a widget entry draws without a read, and what a
    /// step's captured target is checked against. Nil when there is none.
    nonisolated static func keptCard(now: Date = .now) -> CpSnapshot? {
        if CpBrainModeCache.runsChargePoint {
            return CpBrainViewCache.current().map { CpBrainCard.actionable($0, feedback: CpBrainCommands.feedback(), now: now) }
        }
        return try? CpSessionStore.repository().store.snapshot(now: now).displaySnapshot(now: now)   // none: nothing kept
    }

    /// The command running on the card as last read at `now` (`cpRunningCommand`, QA-73): Hearth
    /// Brain's command feedback in brain mode, else the phone's own operation; never the words drawn.
    nonisolated static func runningCommand(now: Date = .now) -> String? {
        if CpBrainModeCache.runsChargePoint { return CpBrainCommands.feedback()?.runningCommand(now: now) }
        return cpRunningCommand(try? CpSessionStore.context().operation)   // none: nothing runs
    }

    /// The kept card and its stage from ONE read of the App Group (QA-73 PR 5): the snapshot and
    /// the state the card draws come from the same answer or stored reading. Nil when none is kept.
    nonisolated static func keptEntry(now: Date = .now) -> (snap: CpSnapshot, stage: CpWidgetCardStage?)? {
        if CpBrainModeCache.runsChargePoint {
            guard let record = CpBrainViewCache.current() else { return nil }
            let feedback = CpBrainCommands.feedback()
            let snap = CpBrainCard.actionable(record, feedback: feedback, now: now)
            return (snap, widgetStage(snap, record: record)
                .saying(unanswered: CpBrainCard.unanswered(record, feedback: feedback, now: now)))
        }
        do {
            let stored = try CpSessionStore.repository().store.snapshot(now: now)
            let snap = try stored.displaySnapshot(now: now)
            return (snap, widgetStage(snap, stored: stored))
        } catch {
            return nil   // nothing kept: the step's card is read afresh
        }
    }

    /// QA-73 PR 5 (#278 review): a fetched widget entry's snapshot and stage from ONE read
    /// (`CpWidgetEntryRead`): brain mode the fetch's own read; phone mode the store read once for
    /// both. Never a second read that a write landing after the fetch could have changed.
    nonisolated static func widgetEntry(_ fetched: (snapshot: CpSnapshot, storeFailed: Bool, brain: CpBrainReadResult?),
                                        now: Date = .now) -> (snap: CpSnapshot, stage: CpWidgetCardStage?, fellBack: Bool) {
        CpWidgetEntryRead.entry(snapshot: fetched.snapshot, storeFailed: fetched.storeFailed, brain: fetched.brain,
                                now: now, unavailable: CpSessionStore.unavailableSnapshot,
                                readStore: { try CpSessionStore.repository().store.snapshot(now: now) },
                                keyOrigin: keyOrigin)
    }

    /// The stage from a kept brain answer (its state and its own facts, F-98b).
    nonisolated static func widgetStage(_ snap: CpSnapshot, record: CpBrainViewRecord) -> CpWidgetCardStage {
        .brain(record, keyOrigin: keyOrigin(snap))
    }

    /// The stage from the phone's stored reading (its state, and Auto's failed snooze, F-99a).
    nonisolated static func widgetStage(_ snap: CpSnapshot, stored: CpStoreSnapshot) -> CpWidgetCardStage {
        .phone(stored, keyOrigin: keyOrigin(snap))
    }

    /// The target a card's keys send (`CpBeaconView.keyOrigin`): the phone's encoded rendered
    /// origin, else the brain origin; empty: none.
    nonisolated static func keyOrigin(_ snap: CpSnapshot) -> String {
        snap.origin != nil ? CpSessionStore.encodedActionOrigin(snap.origin) : snap.brainOrigin ?? ""
    }
}
