import Foundation

/// Whether Hearth Brain runs ChargePoint for this home (Phase 3a, spec §5.5). In any mode but
/// `.off` Hearth on iPhone never signs in to ChargePoint and never runs on-device Auto.
public enum CpBrainMode: String, Codable, Sendable, Equatable {
    /// No Hearth Brain: today's on-device ChargePoint path.
    case off
    /// Hearth Brain is installed, answers and lets this Home Assistant user in.
    case on
    /// Hearth Brain is installed but this Home Assistant user is not on its allowlist.
    case notAllowed
    /// Hearth Brain is installed but not answering.
    case unreachable
}

/// The cached verdict, scoped to one Home Assistant account (`HaConfigStore.requestScope`), with
/// the time of the probe that produced it.
public struct CpBrainVerdict: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public let version: Int
    public let scope: String
    public let mode: CpBrainMode
    public let checkedAt: Date
    /// Home Assistant refused the sign-in on the last probe: show its sign-in prompt, never a
    /// ChargePoint one. The mode is the one known before.
    public let haSignInNeeded: Bool
    /// When Hearth last moved into brain mode (device time); nil outside it. A brain answer asked
    /// for before this belongs to an earlier stint and is never shown.
    public let enteredAt: Date?

    public init(scope: String, mode: CpBrainMode, checkedAt: Date, haSignInNeeded: Bool = false,
                enteredAt: Date? = nil) {
        version = Self.currentVersion
        self.scope = scope; self.mode = mode; self.checkedAt = checkedAt; self.haSignInNeeded = haSignInNeeded
        self.enteredAt = mode == .off ? nil : enteredAt
    }

    /// True while Hearth Brain, not this phone, owns ChargePoint.
    public var runsChargePoint: Bool { mode != .off }

    /// The owner line for a blocked or silent brain; nil otherwise.
    public var note: String? {
        switch mode {
        case .off, .on: return nil
        case .notAllowed: return HaBrainText.notAllowed
        case .unreachable: return HaBrainText.unreachable
        }
    }
}

/// Pure probe → verdict rules (rulings S1 and S3).
public enum CpBrainModeRule {
    static let component = "hearth_brain"

    /// `/api/config`'s components decide two answers: a 503 (an integration removed or disabled
    /// answers it until Home Assistant restarts) and, inside brain mode, a 404 (ruling S5: Home
    /// Assistant answers 404 before custom integrations register while it restarts, and leaving on
    /// that would put the phone back on ChargePoint beside the brain).
    public static func needsComponents(_ probe: HaBrainProbe, cached: CpBrainVerdict?) -> Bool {
        probe == .unreachable || (probe == .notInstalled && cached?.runsChargePoint == true)
    }

    /// The next verdict, or `cached` (possibly nil) when the probe says nothing new.
    /// A verdict from another account is no verdict; one newer than `now` (another process probed
    /// later) is never overwritten.
    public static func verdict(probe: HaBrainProbe, configJson: String?, cached: CpBrainVerdict?,
                               scope: String, now: Date) -> CpBrainVerdict? {
        let known = cached?.scope == scope ? cached : nil
        if let known, known.checkedAt > now { return known }
        func fresh(_ mode: CpBrainMode) -> CpBrainVerdict {
            let since = known?.runsChargePoint == true ? (known?.enteredAt ?? known?.checkedAt) : now
            return CpBrainVerdict(scope: scope, mode: mode, checkedAt: now, enteredAt: since)
        }
        switch probe {
        case .present: return fresh(.on)
        case .notInstalled:
            guard let known, known.runsChargePoint else { return fresh(.off) }
            // Ruling S5: inside brain mode a 404 leaves only once the components agree.
            switch configJson.flatMap(hasBrainComponent(configJson:)) {
            case true?: return fresh(.unreachable)
            case false?: return fresh(.off)
            case nil: return known
            }
        case .notAllowed: return fresh(.notAllowed)
        case .unreachable:
            switch configJson.flatMap(hasBrainComponent(configJson:)) {
            case true?: return fresh(.unreachable)
            case false?: return fresh(.off)
            case nil:
                // Unknown components never enter brain mode; inside it, the 503 still says unreachable.
                guard let known, known.runsChargePoint else { return known }
                return fresh(.unreachable)
            }
        case .signedOut:
            guard let known else { return nil }
            return CpBrainVerdict(scope: scope, mode: known.mode, checkedAt: now, haSignInNeeded: true,
                                  enteredAt: known.enteredAt)
        case .noAnswer:
            return known
        }
    }

    /// Home Assistant's `/api/config` `state` once it has started; until then its components are
    /// still loading (custom integrations register late), so they say nothing about the brain.
    static let runningState = "RUNNING"

    /// Whether `/api/config`'s `components` lists the integration (or one of its platforms, which
    /// Home Assistant lists as `hearth_brain.sensor` or `sensor.hearth_brain`). Nil when unreadable
    /// or while Home Assistant is not yet `RUNNING` (a restart: the cached verdict stands).
    public static func hasBrainComponent(configJson: String) -> Bool? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(configJson.utf8))) as? [String: Any],
              object["state"] as? String == runningState,
              let components = object["components"] as? [String] else { return nil }
        return components.contains { name in
            name == component || name.hasPrefix(component + ".") || name.hasSuffix("." + component)
        }
    }
}

/// Raw bytes of the shared record. Writes run under a cross-process lock and replace the record
/// atomically, so a concurrent reader (app or widget) sees the old or the new record, never a mix.
public protocol CpBrainModeStorage: Sendable {
    func read() throws -> Data?
    /// Runs `body` with the current bytes under the lock; a non-nil result replaces the record.
    func update(_ body: (Data?) throws -> Data?) throws
    func remove() throws
}

/// The verdict cache the app and its extensions share through the App Group.
public struct CpBrainModeStore: Sendable {
    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// This account's verdict; nil when there is none, it is unreadable or another account's.
    public func current(scope: String) -> CpBrainVerdict? {
        guard let verdict = Self.decode(try? storage.read()), verdict.scope == scope else { return nil }
        return verdict
    }

    /// Applies one probe outcome to the stored verdict and returns the verdict now in force.
    @discardableResult
    public func apply(probe: HaBrainProbe, configJson: String?, scope: String, now: Date) throws -> CpBrainVerdict? {
        try change(probe: probe, configJson: configJson, scope: scope, now: now).after
    }

    /// `apply`, also saying what this account's verdict was before, so its callers can act on a
    /// move into or out of brain mode (`CpBrainModeEffects`).
    public func change(probe: HaBrainProbe, configJson: String?, scope: String, now: Date) throws -> CpBrainModeChange {
        var change = CpBrainModeChange(before: nil, after: nil)
        try storage.update { data in
            let cached = Self.decode(data)
            let result = CpBrainModeRule.verdict(probe: probe, configJson: configJson, cached: cached,
                                                 scope: scope, now: now)
            change = CpBrainModeChange(before: cached?.scope == scope ? cached : nil, after: result)
            guard let result, result != cached else { return nil }
            return try JSONEncoder().encode(result)
        }
        return change
    }

    public func clear() throws { try storage.remove() }

    private static func decode(_ data: Data?) -> CpBrainVerdict? {
        guard let data, let verdict = try? JSONDecoder().decode(CpBrainVerdict.self, from: data),
              verdict.version == CpBrainVerdict.currentVersion,
              verdict.checkedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return verdict
    }
}

/// One refresh: probe, read the component list only when the answer needs it, then apply and
/// hand the change to `effects`. `now` is taken before the probe so a slow probe never overwrites
/// a later one.
public enum CpBrainModeRefresh {
    public static func run(store: CpBrainModeStore, scope: String, now: Date,
                           probe: @Sendable () async -> HaBrainProbe,
                           configJson: @Sendable () async throws -> String,
                           effects: (CpBrainModeChange) -> Void = { _ in }) async -> CpBrainVerdict? {
        let outcome = await probe()
        let needs = CpBrainModeRule.needsComponents(outcome, cached: store.current(scope: scope))
        // A failed /api/config read is "components unknown", which the rule handles; no error is lost.
        let components = needs ? try? await configJson() : nil
        return apply(store: store, probe: outcome, configJson: components, scope: scope, now: now, effects: effects)
    }

    /// Applies one probe outcome (from a probe or from a snapshot read) and runs `effects`.
    @discardableResult
    public static func apply(store: CpBrainModeStore, probe: HaBrainProbe, configJson: String?, scope: String,
                             now: Date, effects: (CpBrainModeChange) -> Void = { _ in }) -> CpBrainVerdict? {
        let change: CpBrainModeChange
        do {
            change = try store.change(probe: probe, configJson: configJson, scope: scope, now: now)
        } catch {
            // The record could not be written: the verdict still holds for this caller.
            let cached = store.current(scope: scope)
            change = CpBrainModeChange(before: cached, after: CpBrainModeRule.verdict(
                probe: probe, configJson: configJson, cached: cached, scope: scope, now: now))
        }
        effects(change)
        return change.after
    }
}

/// One verdict update: what it was for this account, and what it is now.
public struct CpBrainModeChange: Sendable, Equatable {
    public let before: CpBrainVerdict?
    public let after: CpBrainVerdict?

    public init(before: CpBrainVerdict?, after: CpBrainVerdict?) { self.before = before; self.after = after }

    public var entered: Bool { after?.runsChargePoint == true && before?.runsChargePoint != true }
    public var left: Bool { before?.runsChargePoint == true && after?.runsChargePoint != true }
}

/// What a verdict change does beyond the verdict itself.
public enum CpBrainModeEffects {
    /// Outside brain mode no brain answer is kept (it would show stale data on the next entry).
    /// Entering brain mode disarms the phone's own Auto (ruling S6), and so does leaving it, so an
    /// arm from before brain mode never resumes. The two run independently: a failure of one is
    /// logged and never skips the other.
    ///
    /// A move into or out of brain mode also redraws what is already on screen, so a widget or
    /// Live Activity drawn from the other source is replaced at once, not at WidgetKit's next
    /// refresh. Entering syncs the activity from the brain (`syncLiveActivity`). Leaving only marks
    /// it stale (`markLiveActivityStale`, never a start): the phone read nothing while the brain
    /// ran, and its next read brings the activity in line. Each runs after the stand-down, on its own.
    /// The app's Home reads again too (`refreshApp`, Simulator QA M1): a card it drew from the
    /// other path would otherwise stay until the next launch.
    public static func run(_ change: CpBrainModeChange, views: CpBrainViewStore?, disarm: () throws -> Bool,
                           log: (String) -> Void, reloadWidgets: () -> Void, refreshApp: () -> Void,
                           syncLiveActivity: () -> Void, markLiveActivityStale: () -> Void) {
        if change.after?.runsChargePoint != true {
            do { try views?.clear() } catch { log("brain view not cleared: \(error.localizedDescription)") }
        }
        guard change.entered || change.left else { return }
        do {
            if try disarm() { log("phone Auto turned off: Hearth Brain runs ChargePoint") }
        } catch {
            log("phone Auto not turned off: \(error.localizedDescription)")
        }
        reloadWidgets()
        refreshApp()
        if change.entered { syncLiveActivity() } else { markLiveActivityStale() }
    }
}

/// Ruling S6: the phone's on-device Auto stands down while Hearth Brain runs ChargePoint.
public enum CpBrainAutoStandDown {
    /// Turns Auto off in the phone's own ChargePoint store, without a ChargePoint call. Returns
    /// whether an arm was turned off.
    @discardableResult
    public static func disarm(_ store: CpStateStore, now: Date = .now, log: (String) -> Void = { _ in }) throws -> Bool {
        try disarm(read: { try store.snapshot(now: now) },
                   pause: { try store.edit(expected: $0, edit: .pause, now: now) }, log: log)
    }

    /// The store refuses a pause whose Settings origin changed meanwhile (nil): read again and
    /// retry once, logging both.
    static func disarm(read: () throws -> CpStoreSnapshot, pause: (CpSettingsOrigin) throws -> CpStoreSnapshot?,
                       log: (String) -> Void) throws -> Bool {
        for attempt in 1...2 {
            let before = try read()
            guard before.run.armed else { return false }
            if let after = try pause(before.settingsOrigin) { return !after.run.armed }
            log("phone Auto pause refused: the ChargePoint store changed meanwhile (attempt \(attempt))")
        }
        return false
    }
}

/// Whether the phone itself may reach ChargePoint (its own sign-in, session renewal and reads).
/// A build that talks to the sandbox brain (Debug and every Simulator build) never does: when its
/// probe falls to phone mode (an integration without the sandbox), a phone sign-in or a session
/// left from before brain mode must not touch a real ChargePoint account. Release, which talks to
/// production, keeps today's phone path.
public enum CpPhoneChargePointRule {
    public static let refusal = "This test build uses Hearth Brain’s sandbox, never ChargePoint directly"

    public static func allowsLiveChargePoint(instance: HaBrainInstance) -> Bool { instance == .production }
}
