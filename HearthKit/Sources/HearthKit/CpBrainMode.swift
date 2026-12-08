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

    public init(scope: String, mode: CpBrainMode, checkedAt: Date, haSignInNeeded: Bool = false) {
        version = Self.currentVersion
        self.scope = scope; self.mode = mode; self.checkedAt = checkedAt; self.haSignInNeeded = haSignInNeeded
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

    /// Only an unreachable brain needs `/api/config`: an integration removed or disabled answers
    /// 503 until Home Assistant restarts, and only its component list tells that apart.
    public static func needsComponents(_ probe: HaBrainProbe) -> Bool { probe == .unreachable }

    /// The next verdict, or `cached` (possibly nil) when the probe says nothing new.
    /// A verdict from another account is no verdict; one newer than `now` (another process probed
    /// later) is never overwritten.
    public static func verdict(probe: HaBrainProbe, configJson: String?, cached: CpBrainVerdict?,
                               scope: String, now: Date) -> CpBrainVerdict? {
        let known = cached?.scope == scope ? cached : nil
        if let known, known.checkedAt > now { return known }
        func fresh(_ mode: CpBrainMode) -> CpBrainVerdict { CpBrainVerdict(scope: scope, mode: mode, checkedAt: now) }
        switch probe {
        case .present: return fresh(.on)
        case .notInstalled: return fresh(.off)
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
            return CpBrainVerdict(scope: scope, mode: known.mode, checkedAt: now, haSignInNeeded: true)
        case .noAnswer:
            return known
        }
    }

    /// Whether `/api/config`'s `components` lists the integration (or one of its platforms, which
    /// Home Assistant lists as `hearth_brain.sensor` or `sensor.hearth_brain`). Nil when unreadable.
    public static func hasBrainComponent(configJson: String) -> Bool? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(configJson.utf8))) as? [String: Any],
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
        var result: CpBrainVerdict?
        try storage.update { data in
            let cached = Self.decode(data)
            result = CpBrainModeRule.verdict(probe: probe, configJson: configJson, cached: cached,
                                             scope: scope, now: now)
            guard let result, result != cached else { return nil }
            return try JSONEncoder().encode(result)
        }
        return result
    }

    public func clear() throws { try storage.remove() }

    private static func decode(_ data: Data?) -> CpBrainVerdict? {
        guard let data, let verdict = try? JSONDecoder().decode(CpBrainVerdict.self, from: data),
              verdict.version == CpBrainVerdict.currentVersion,
              verdict.checkedAt.timeIntervalSinceReferenceDate.isFinite else { return nil }
        return verdict
    }
}

/// One refresh: probe, read the component list only when the brain is unreachable, then apply.
/// `now` is taken before the probe so a slow probe never overwrites a later one.
public enum CpBrainModeRefresh {
    public static func run(store: CpBrainModeStore, scope: String, now: Date,
                           probe: @Sendable () async -> HaBrainProbe,
                           configJson: @Sendable () async throws -> String) async -> CpBrainVerdict? {
        let outcome = await probe()
        let components = CpBrainModeRule.needsComponents(outcome) ? try? await configJson() : nil
        do {
            return try store.apply(probe: outcome, configJson: components, scope: scope, now: now)
        } catch {
            // The record could not be written: the verdict still holds for this caller.
            return CpBrainModeRule.verdict(probe: outcome, configJson: components,
                                           cached: store.current(scope: scope), scope: scope, now: now)
        }
    }
}
