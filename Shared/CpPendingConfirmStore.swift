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

    /// The step to draw on `surface` now; nil when none is open, it has run out, or the card's keys
    /// now carry another target (`shownOrigin`), which closes it.
    static func shown(_ surface: CpConfirmSurface, now: Date = .now, offered: Set<String>? = nil,
                      shownOrigin: String? = nil) -> CpPendingConfirm? {
        book.shown(surface, now: now, offered: offered, shownOrigin: shownOrigin)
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
        let record = cpOpenPendingConfirm(request, surface: surface, context: context,
                                          token: UUID().uuidString, now: now)
        do {
            try save(record)
            logger.notice("\(surface.rawValue, privacy: .public) confirm opened: \(request.kind.rawValue, privacy: .public)")
            return record
        } catch {
            logger.error("\(surface.rawValue, privacy: .public) confirm not opened: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// A tap on `surface`'s step. The record is spent before anything is sent, so a repeated tap
    /// cannot repeat the command; a tap on a replaced step leaves the newer one open.
    static func answer(_ surface: CpConfirmSurface, token: String, answer: CpConfirmAnswer,
                       now: Date = .now, shownOrigin: String? = nil) -> CpPendingConfirmOutcome {
        let outcome = book.answer(surface, token: token, answer: answer, now: now, shownOrigin: shownOrigin)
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
        }
    }

    static func reloadWidget() { WidgetCenter.shared.reloadTimelines(ofKind: widgetKind) }
}
