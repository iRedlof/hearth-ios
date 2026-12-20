import Foundation
import os
import HearthKit

/// The phone's diagnostics (brain 0.3.26), the app's and the widget extension's side: what the app,
/// its widgets and its Live Activity did, kept in the App Group ring (`CpPhoneDiagnosticsStore`,
/// beside the other CPBrain records) and uploaded to Hearth Brain (`CpPhoneDiagnosticsUploader`)
/// on a foreground, a background refresh and after the widget's own brain read.
///
/// Recording is cheap and never fails its caller: one small locked append, made at once (a process
/// suspended right after an intent never loses it); intents make it after their redraw. A write
/// that fails is dropped. Every entry is fixed
/// words (`CpPhoneDiagnosticWords`): never an email, a token, a host, a site, a charger or a name.
enum CpPhoneLog {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpPhoneDiagnostics")
    private static let folder = "Library/Application Support/CPBrain"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: HaConfigStore.appGroup) }

    typealias Surface = CpPhoneDiagnosticWords.Surface

    static var store: CpPhoneDiagnosticsStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpPhoneDiagnosticsStore(directory: container.appendingPathComponent(folder))
    }

    /// Who last asked for a ChargePoint reload (`CpWidgetReloadHint`), the last timeline's own
    /// reload time and the last confirm run a draw closed, under their own lock (F-96).
    static var drawStore: CpWidgetDrawStore? {
        guard let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: HaConfigStore.appGroup) else { return nil }
        return CpWidgetDrawStore(directory: container.appendingPathComponent(folder))
    }

    /// The account an entry belongs to (`CpPhoneDiagnosticWords.scope`); nil when not signed in.
    static var scope: String? {
        CpPhoneDiagnosticWords.scope(
            haScope: CpBrainCommands.scope,
            linkedAccount: HearthAppGroup.linkedAccount(defaults?.string(forKey: HearthAppGroup.linkedAccountKey),
                                                        instance: .bundled))
    }

    /// The widget extension's, else the app's (Live Activity intents run in the app).
    static var here: Surface { CpLiveActivityController.inExtension ? .widget : .app }

    /// This build's `1.4.2 (123)`.
    static var version: String? { CpPhoneDiagnosticWords.version(info: Bundle.main.infoDictionary) }

    // MARK: - Recording

    /// Keeps `entry` for the signed-in account: one small append to the ring's pending file
    /// (`CpPhoneDiagnosticsStore.record`), done at once so a suspended process never loses it.
    /// Intents call it after their redraw (`CpPhoneDiagnosticsIntentEnd`).
    static func record(_ entry: CpPhoneDiagnostic) {
        write(entry)
    }

    private static func write(_ entry: CpPhoneDiagnostic) {
        guard let store else { return }
        if !store.record(entry, scope: scope) {
            logger.debug("diagnostic \(entry.kind.rawValue, privacy: .public) \(entry.name, privacy: .public) not kept")
        }
    }

    /// An intent run that ended with a command result (`CpWidgetOperation`).
    static func intent(_ name: String, surface: Surface, tapAt: Date, ringAt: Date?, result: CpBrainCommandResult?,
                       cancelled: Bool = Task.isCancelled) {
        record(CpPhoneDiagnosticWords.intent(name, surface: surface, tapAt: tapAt, ringAt: ringAt, now: Date(),
                                             result: result, cancelled: cancelled))
    }

    /// An intent with no command result of its own (a refresh, a confirm step, a thermostat key):
    /// `outcome` done unless `code` says why it did not run.
    static func intent(_ name: String, surface: Surface, tapAt: Date, outcome: String = "done", code: String? = nil) {
        record(CpPhoneDiagnostic(t: Date(), kind: .intent, name: name, surface: surface.rawValue, outcome: outcome,
                                 code: code, ms: CpPhoneDiagnosticWords.ms(from: tapAt, to: Date()), tapAt: tapAt))
    }

    /// Runs `body` and records it as an intent run: done, failed (the error's type) or cancelled.
    static func timed<T>(_ name: String, surface: Surface, isolation: isolated (any Actor)? = #isolation,
                         _ body: () async throws -> T) async throws -> T {
        let tapAt = Date()
        do {
            let value = try await body()
            intent(name, surface: surface, tapAt: tapAt, outcome: Task.isCancelled ? "cancelled" : "done")
            return value
        } catch {
            let words = CpPhoneDiagnosticWords.error(error)
            intent(name, surface: surface, tapAt: tapAt, outcome: words.cancelled ? "cancelled" : "failed", code: words.code)
            throw error
        }
    }

    /// A Live Activity lifecycle step (`start`, `end`, `replace`, `stale`, `tokenRegistered`,
    /// `tokenChanged`). `hasToken`: that a token exists, never the token.
    static func liveActivity(_ name: String, state: String? = nil, reason: String? = nil, outcome: String? = nil,
                             code: String? = nil, hasToken: Bool? = nil) {
        record(CpPhoneDiagnostic(t: Date(), kind: .liveActivity, name: name, surface: Surface.liveActivity.rawValue,
                                 outcome: outcome, code: code, reason: reason, state: state, hasToken: hasToken))
    }

    /// App lifecycle: `launch`, `foreground`, `backgroundRefresh`.
    static func app(_ name: String) {
        record(CpPhoneDiagnostic(t: Date(), kind: .app, name: name, surface: Surface.app.rawValue, version: version))
    }

    /// A brain read that answered (`http` 2xx) after `ms`.
    static func read(_ name: String, startedAt: Date) {
        record(CpPhoneDiagnostic(t: Date(), kind: .read, name: name, surface: here.rawValue, outcome: "done",
                                 ms: CpPhoneDiagnosticWords.ms(from: startedAt, to: Date()), http: 200))
    }

    /// A brain read that threw: the read's entry, then the error's (`where`: `snapshot`).
    static func readFailed(_ name: String, startedAt: Date, error: any Error) {
        let words = CpPhoneDiagnosticWords.error(error)
        record(CpPhoneDiagnostic(t: Date(), kind: .read, name: name, surface: here.rawValue,
                                 outcome: words.cancelled ? "cancelled" : "failed", code: words.code,
                                 message: words.message, ms: CpPhoneDiagnosticWords.ms(from: startedAt, to: Date()),
                                 http: words.http))
        if !words.cancelled { self.error(name, error, message: "brain read failed") }
    }

    /// A caught error: `where` it was (`snapshot`, `command`, `pushRegister`), its type, and a short
    /// fixed `message` (the error's own only when it is one of the app's fixed lines).
    static func error(_ where: String, _ error: any Error, message: String? = nil) {
        let words = CpPhoneDiagnosticWords.error(error)
        record(CpPhoneDiagnostic(t: Date(), kind: .error, name: `where`, surface: here.rawValue, code: words.code,
                                 message: words.message ?? message, http: words.http))
    }

    /// A caught failure with no error value (a refused registration): `code` is its fixed word.
    static func error(_ where: String, code: String, message: String? = nil) {
        record(CpPhoneDiagnostic(t: Date(), kind: .error, name: `where`, surface: here.rawValue, code: code,
                                 message: message))
    }

    // MARK: - Widget reloads

    /// Left beside each ChargePoint `reloadTimelines` (and the reload WidgetKit makes after an
    /// intent returns): the widget's next draw names it as its reason.
    static func noteReload(_ reason: CpWidgetReloadHint.Reason) {
        if drawStore?.leave(CpWidgetReloadHint(reason, at: Date())) != true {
            logger.debug("reload hint \(reason.rawValue, privacy: .public) not kept")
        }
    }

    /// The ChargePoint timeline was drawn: its reason (the hints, spent here; else push or the
    /// timeline's own), the card's state kind, and the reload it asked for next (kept for the
    /// next draw's reason), in one locked step (`CpWidgetDrawStore`). `askedAt`: when WidgetKit
    /// asked for this draw (`getTimeline` entered). Hints are spent by that time, not by this
    /// call's, which comes after the brain reads: a hint left while they ran asked for the next
    /// draw. `closing`: the confirm run this draw no longer shows loading; the draw that closes it
    /// is marked `confirmDone`, once.
    static func drawn(askedAt: Date, state: String, nextReload: Date, closing: CpConfirmClosing? = nil) {
        let now = Date()
        let draw = drawStore?.draw(now: askedAt, nextReload: nextReload, closing: closing?.tapAt)
            ?? CpWidgetDraw(reason: "timeline", closes: closing != nil)
        if let closing, draw.closes {
            record(CpPhoneDiagnosticWords.confirmClosed(reason: draw.reason, outcome: closing.outcome,
                                                        tapAt: closing.tapAt, now: now))
        } else {
            record(CpPhoneDiagnostic(t: now, kind: .reload, name: "chargePoint", surface: Surface.widget.rawValue,
                                     reason: draw.reason, state: state))
        }
    }

    // MARK: - Confirm runs (F-96)

    /// A confirm run's own end in this process: its command word and outcome, keyed by its tap.
    static func confirmEnded(_ step: CpConfirmStep, end: CpConfirmSendEnd, surface: Surface, tapAt: Date) {
        record(CpPhoneDiagnosticWords.confirmEnded(step, end: end, surface: surface, tapAt: tapAt, now: Date()))
    }

    /// The recent confirm runs as Settings › ChargePoint › ? › Diagnostics shows them.
    static func confirmRunsText() -> String {
        CpPhoneDiagnosticWords.confirmRunsText(store?.kept().map(\.entry) ?? [], timeZone: .current)
    }

    // MARK: - Upload

    /// Uploads this account's entries (`CpPhoneDiagnosticsUploader`: batched, a day's cap, one try
    /// per run, at most every 15 minutes from the widget). Only in brain mode, signed in, with an
    /// install id; otherwise nothing, silently.
    static func upload(_ trigger: CpPhoneDiagnosticsTrigger) async {
        guard CpBrainModeCache.runsChargePoint, let store, let scope,
              let config = HaConfigStore.context()?.config, let install = CpPushIdentity.installId else { return }
        let client = HaClient(config)
        let result = await CpPhoneDiagnosticsUploader(store: store).run(trigger: trigger, scope: scope) { body in
            try await client.brainUploadDiagnostics(body, instance: .bundled, install: install)
        }
        logger.info("diagnostics upload (\(trigger.rawValue, privacy: .public)): \(String(describing: result), privacy: .public)")
    }
}
