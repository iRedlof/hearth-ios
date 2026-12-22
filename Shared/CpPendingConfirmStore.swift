import Foundation
import WidgetKit
import os
import HearthKit

/// The open ChargePoint confirm step of each surface (`CpPendingConfirm`): one App Group record per
/// surface, so the widget's step never shows on the Live Activity and the app's process (which
/// answers it) and the widget extension (which opens and draws it) agree on it. Decisions about a
/// record (its lifetime, its answers) live in HearthKit.
enum CpPendingConfirmStore {
    static let widgetKind = "com.rohit.hearth.chargepoint"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPendingConfirm")
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    private static func key(_ surface: CpConfirmSurface) -> String { "cp.pendingConfirm.\(surface.rawValue)" }

    /// The record's read, check and clear (HearthKit `CpPendingConfirmBook`) over the App Group defaults.
    private static var book: CpPendingConfirmBook {
        CpPendingConfirmBook(load: { load($0) }, save: { try save($0) }, clear: { clear($0) })
    }

    static func load(_ surface: CpConfirmSurface) -> CpPendingConfirm? {
        guard let data = defaults.data(forKey: key(surface)) else { return nil }
        do { return try JSONDecoder().decode(CpPendingConfirm.self, from: data) } catch {
            // An unreadable record can only mean a closed step; it is never repaired or guessed.
            logger.error("Discarding unreadable \(surface.rawValue, privacy: .public) confirm: \(error.localizedDescription, privacy: .public)")
            clear(surface)
            return nil
        }
    }

    static func save(_ record: CpPendingConfirm) throws {
        defaults.set(try JSONEncoder().encode(record), forKey: key(record.surface))
    }

    static func clear(_ surface: CpConfirmSurface) { defaults.removeObject(forKey: key(surface)) }

    /// The step to draw on `surface` now; nil when none is open, it has run out, the card's keys
    /// now carry another target (`shownOrigin`), or Hearth Brain confirmed its choice, which close it.
    static func shown(_ surface: CpConfirmSurface, now: Date = .now, offered: Set<String>? = nil,
                      shownOrigin: String? = nil) -> CpPendingConfirm? {
        book.shown(surface, now: now, offered: offered, shownOrigin: shownOrigin, feedback: CpBrainCommands.latestFeedback(),
                   readingAfter: CpBrainViewCache.current()?.readingAfter, corrected: CpBrainViewCache.current()?.corrected)
    }

    /// What a sending step draws now (`cpConfirmSendPhase`); nil while it asks.
    static func phase(_ record: CpPendingConfirm, now: Date = .now) -> CpConfirmSendPhase? {
        cpPendingConfirmPhase(record, feedback: CpBrainCommands.latestFeedback(), now: now,
                              readingAfter: CpBrainViewCache.current()?.readingAfter,
                              corrected: CpBrainViewCache.current()?.corrected)
    }

    /// Run `runId`'s own end (`cpConfirmSendEnd(result:)`): done closes the step, a failure stays on
    /// it, not known leaves it loading (`CpPendingConfirmBook.finish`). Nil when the step is no
    /// longer that run's.
    @discardableResult
    static func finish(_ surface: CpConfirmSurface, token: String, runId: String, end: CpConfirmSendEnd,
                       now: Date = .now) -> CpConfirmSendEnd? {
        guard let sending = load(surface)?.sending, sending.runId == runId else { return nil }
        book.finish(surface, token: token, runId: runId, end: end, now: now)
        logger.notice("\(surface.rawValue, privacy: .public) confirm run ended: \(logWord(end), privacy: .public)")
        return end
    }

    /// A Live Activity key sent without asking: its record, running (`CpPendingConfirmBook.sendAtOnce`).
    static func sendAtOnce(_ command: String, on content: CpLiveContent, token: String, runId: String,
                           requestIds: [String], now: Date) -> CpLiveSentAtOnce {
        let sent = book.sendAtOnce(command, on: content, token: token, runId: runId, requestIds: requestIds, now: now)
        logger.notice("liveActivity \(command, privacy: .public) sent at once: \(String(describing: sent), privacy: .public)")
        return sent
    }

    /// The step's run aimed at the target's origin as it is now (`CpPendingConfirm.retargeted`).
    static func retarget(_ surface: CpConfirmSurface, token: String, to origin: String) {
        guard let record = load(surface), record.token == token else { return }
        do { try save(record.retargeted(to: origin)) } catch {
            logger.error("\(surface.rawValue, privacy: .public) confirm not retargeted: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func logWord(_ end: CpConfirmSendEnd) -> String {
        switch end {
        case .done: "done"
        case .failed: "failed"
        case .noAnswer: "no answer"
        case .unsettled: "unsettled (still running at the brain)"
        }
    }

    /// The target `surface`'s keys carry now: the widget's kept card, or the activity's content.
    @MainActor static func shownOrigin(_ surface: CpConfirmSurface) -> String? {
        switch surface {
        case .widget: CpCardSource.keptCard().map(CpCardSource.keyOrigin)
        case .liveActivity: CpLiveActivityController.shownOrigin
        }
    }

    /// Opens `request`'s step on `surface`, in the sheet's words for the card as it stands (read from
    /// the App Group, never the network). Nothing is sent. Nil when it could not be kept.
    @MainActor
    static func open(_ request: CpConfirmRequest, on surface: CpConfirmSurface, now: Date = .now) -> CpPendingConfirm? {
        let context = CpCardSource.confirmContext(CpCardSource.current(now: now))
        var record = cpOpenPendingConfirm(request, surface: surface, context: context,
                                          token: UUID().uuidString, now: now)
        // The offer it was tapped on, so its result never covers a newer one (QA-182).
        if surface == .liveActivity { record.deadline = CpLiveActivityController.shownContent?.deadline }
        do {
            try save(record)
            logger.notice("\(surface.rawValue, privacy: .public) confirm opened: \(request.kind.rawValue, privacy: .public)")
            return record
        } catch {
            logger.error("\(surface.rawValue, privacy: .public) confirm not opened: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A tap on `surface`'s step. A send turns the step into its loading look (run `runId`) before
    /// anything is sent, so a repeated tap finds it busy; a tap on a replaced step leaves the newer
    /// one open.
    static func answer(_ surface: CpConfirmSurface, token: String, answer: CpConfirmAnswer,
                       now: Date = .now, shownOrigin: String? = nil, runId: String = UUID().uuidString,
                       requestIds: [String] = [CpBrainCommandRequest.newRequestId()],
                       keepsStep: Bool = true) -> CpPendingConfirmOutcome {
        let outcome = book.answer(surface, token: token, answer: answer, now: now, shownOrigin: shownOrigin,
                                  feedback: CpBrainCommands.latestFeedback(), runId: runId, requestIds: requestIds,
                                  keepsStep: keepsStep)
        logger.notice("\(surface.rawValue, privacy: .public) confirm answer \(answer.wire, privacy: .public): \(logWord(outcome), privacy: .public)")
        return outcome
    }

    /// The outcome without its origin (which names the account), for the log.
    private static func logWord(_ outcome: CpPendingConfirmOutcome) -> String {
        switch outcome {
        case .send: "send"
        case .cancelled: "cancelled"
        case .expired: "expired"
        case .notCurrent: "not current"
        case .tooSoon: "too soon (double tap)"
        case .cardChanged: "card changed"
        case .busy: "busy (its choice is running)"
        case .retry: "try again (the same request, checked first)"
        }
    }

    /// `reason`: who asked (`CpPhoneLog.noteReload`); always given (F-96).
    static func reloadWidget(_ reason: CpWidgetReloadHint.Reason) {
        CpPhoneLog.noteReload(reason)
        WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
    }
}
