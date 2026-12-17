import Foundation
import os
import HearthKit

/// The confirm trace (`CpConfirmTraceEvent`) on the App Group, written by the app and the widget
/// extension alike, read by Settings › ChargePoint › ? › Diagnostics. Privacy-safe: a command kind,
/// a surface, timings, a short random run id and the build; never a token, origin, account or site.
/// A lost write (two processes at once) only loses a diagnostic line.
enum CpConfirmTraceStore {
    private static let eventsKey = "cp.confirm.trace"
    private static let stampKey = "cp.confirm.reloadStamp"
    private static let expectedKey = "cp.confirm.expectedReload"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpConfirmTrace")
    private static var defaults: UserDefaults { UserDefaults(suiteName: HaConfigStore.appGroup) ?? .standard }

    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—" }

    static func load() -> [CpConfirmTraceEvent] { decode(forKey: eventsKey) ?? [] }

    /// The trace as Diagnostics shows it.
    static func text() -> String { cpConfirmTraceText(load(), timeZone: .current) }

    /// Records one event of the run `runId` (whose tap was at `tapAt`).
    static func record(_ kind: CpConfirmTraceEvent.Kind, runId: String, surface: CpConfirmSurface, step: CpConfirmStep,
                       tapAt: Date, closer: CpConfirmTraceEvent.Closer? = nil, outcome: String? = nil, now: Date = .now) {
        let event = CpConfirmTraceEvent(kind: kind, at: now, run: runId, surface: surface.rawValue,
                                        command: cpConfirmTraceCommand(step),
                                        sinceTap: kind == .tap ? nil : now.timeIntervalSince(tapAt),
                                        closer: closer, outcome: outcome, build: build)
        save(cpConfirmTrace(adding: event, to: load()), forKey: eventsKey)
    }

    /// Stamped just before the phone itself asks WidgetKit for a reload, so the draw it leads to can
    /// name its cause (`cpConfirmCloser`).
    static func stampReload(_ cause: CpConfirmTraceEvent.Closer, now: Date = .now) {
        save(CpConfirmReloadStamp(cause: cause, at: now), forKey: stampKey)
    }

    /// The reload the widget's last confirm timeline asked for.
    static func expectReload(at date: Date) { defaults.set(date.timeIntervalSince1970, forKey: expectedKey) }

    /// A widget draw of a step that was loading: once its look is no longer loading, the run's close
    /// is recorded with what drew it. `step` nil: the step closed onto the card.
    static func noteWidgetDraw(loading sending: CpConfirmSending, kept: CpPendingConfirm?, shown step: CpPendingConfirm?,
                               phase: CpConfirmSendPhase?, now: Date = .now) {
        let events = load()
        guard !cpConfirmTraceClosed(events, run: sending.runId) else { return }
        let outcome: CpConfirmTraceOutcome
        switch step == nil ? .done : phase {
        case .loading?, nil: return
        case .done?: outcome = .done
        case .finding?: outcome = .finding
        case .noAnswer?: outcome = .noAnswer
        case .failed?, .joinedWithoutAuto?: outcome = .failed
        }
        let expected = defaults.object(forKey: expectedKey) as? Double
        let closer = cpConfirmCloser(outcome: outcome, stamp: decode(forKey: stampKey),
                                     expectedReloadAt: expected.map { Date(timeIntervalSince1970: $0) }, now: now)
        let chosen = (kept ?? step)?.sentStep ?? .perform("unknown")
        record(.closed, runId: sending.runId, surface: .widget, step: chosen, tapAt: sending.startedAt,
               closer: closer, outcome: outcome.rawValue, now: now)
        logger.notice("confirm closed after \(now.timeIntervalSince(sending.startedAt), format: .fixed(precision: 1), privacy: .public) s by \(closer.rawValue, privacy: .public)")
    }

    private static func save<T: Encodable>(_ value: T, forKey key: String) {
        do { defaults.set(try JSONEncoder().encode(value), forKey: key) } catch {
            logger.error("confirm trace \(key, privacy: .public) not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func decode<T: Decodable>(forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        do { return try JSONDecoder().decode(T.self, from: data) } catch {
            logger.error("confirm trace \(key, privacy: .public) unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
